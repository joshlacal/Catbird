import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

/// Protocol for platform-level age regulatory checking and coarse age acquisition.
protocol AgeRegulatoryChecking: Sendable {
    /// Passively queries on-device regulatory requirements without network calls or user prompts.
    /// An unavailable lookup is distinct from an affirmative absence of requirements.
    func preflight() async -> PlatformAgeSignal

    #if canImport(UIKit)
    /// Prompts for coarse age range through platform system UI using minimum standard gates (13, 18).
    /// Discards all declaration methods, parental controls, and exact identity evidence.
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand?
    #endif
}

/// Native Apple DeclaredAgeRange platform adapter.
/// This is the only production type permitted to import `DeclaredAgeRange`.
final class AppleAgeRangeAdapter: AgeRegulatoryChecking, Sendable {
    static let shared = AppleAgeRangeAdapter()

    private let initialPreflightTask: Task<PlatformAgeSignal, Never>
    private let initialPreflightConsumed = OSAllocatedUnfairLock(initialState: false)

    init() {
        self.initialPreflightTask = Task {
            await Self.performPreflight()
        }
    }

    func preflight() async -> PlatformAgeSignal {
        let shouldConsumeInitial = initialPreflightConsumed.withLock { consumed -> Bool in
            if !consumed {
                consumed = true
                return true
            }
            return false
        }
        if shouldConsumeInitial {
            return await initialPreflightTask.value
        }
        return await Self.performPreflight()
    }

    /// Simulator builds never ship, and the simulator cannot complete an age-range declaration,
    /// so a reported requirement would wall off the app during testing. Report no requirement
    /// there unless `CATBIRD_SIM_AGE_GATE=1` is set in the scheme to exercise the real gate.
    private static var bypassesOnSimulator: Bool {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["CATBIRD_SIM_AGE_GATE"] != "1"
        #else
        return false
        #endif
    }

    private static func performPreflight() async -> PlatformAgeSignal {
        if bypassesOnSimulator {
            return PlatformAgeSignal(
                requirement: .none,
                ageBand: nil,
                significantChangeConsentRequired: false
            )
        }
        #if canImport(DeclaredAgeRange)
        if #available(iOS 26.4, macOS 26.4, *) {
            do {
                let service = AgeRangeService.shared
                let features = try await service.requiredRegulatoryFeatures
                let ageRequired = features.contains(.declaredAgeRangeRequired)
                let consentRequired = features.contains(.significantAppChangeRequiresParentalConsent)
                return PlatformAgeSignal(
                    requirement: ageRequired ? .ageCheckRequired : .none,
                    ageBand: nil,
                    significantChangeConsentRequired: consentRequired
                )
            } catch {
                // The lifecycle owner must not mistake an error for a cleared requirement.
                return PlatformAgeSignal(
                    requirement: .unavailable,
                    ageBand: nil,
                    significantChangeConsentRequired: false
                )
            }
        } else if #available(iOS 26.2, macOS 26.2, *) {
            do {
                let service = AgeRangeService.shared
                let eligible = try await service.isEligibleForAgeFeatures
                return PlatformAgeSignal(
                    requirement: eligible ? .ageCheckRequired : .none,
                    ageBand: nil,
                    significantChangeConsentRequired: false
                )
            } catch {
                return PlatformAgeSignal(
                    requirement: .unavailable,
                    ageBand: nil,
                    significantChangeConsentRequired: false
                )
            }
        } else {
            return PlatformAgeSignal(
                requirement: .none,
                ageBand: nil,
                significantChangeConsentRequired: false
            )
        }
        #else
        return PlatformAgeSignal(
            requirement: .none,
            ageBand: nil,
            significantChangeConsentRequired: false
        )
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? {
        #if canImport(DeclaredAgeRange)
        if #available(iOS 26.0, macOS 26.0, *) {
            let service = AgeRangeService.shared
            let response = try await service.requestAgeRange(ageGates: 13, 18, in: viewController)
            switch response {
            case .declinedSharing:
                return nil
            case .sharing(let range):
                // Copies only lowerBound / upperBound; discards ageRangeDeclaration and activeParentalControls
                return AgeBand(lowerBound: range.lowerBound, upperBound: range.upperBound)
            @unknown default:
                return nil
            }
        } else {
            return nil
        }
        #else
        return nil
        #endif
    }
    #endif
}
