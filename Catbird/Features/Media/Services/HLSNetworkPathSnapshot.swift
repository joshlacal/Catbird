//
//  HLSNetworkPathSnapshot.swift
//  Catbird
//

import Foundation
import Network

/// Value snapshot of the active `NWPath` used to gate highest-bitrate-first HLS prioritization.
struct HLSNetworkPathSnapshot: Equatable, Sendable {
  enum Status: Equatable, Sendable {
    case satisfied
    case unsatisfied
    case requiresConnection
  }

  let status: Status
  let isConstrained: Bool
  let isExpensive: Bool
  let usesWifi: Bool
  let usesWiredEthernet: Bool
  let usesCellular: Bool

  init(
    status: Status,
    isConstrained: Bool,
    isExpensive: Bool = false,
    usesWifi: Bool = false,
    usesWiredEthernet: Bool = false,
    usesCellular: Bool = false
  ) {
    self.status = status
    self.isConstrained = isConstrained
    self.isExpensive = isExpensive
    self.usesWifi = usesWifi
    self.usesWiredEthernet = usesWiredEthernet
    self.usesCellular = usesCellular
  }

  init(path: NWPath) {
    switch path.status {
    case .satisfied:
      self.status = .satisfied
    case .requiresConnection:
      self.status = .requiresConnection
    default:
      self.status = .unsatisfied
    }
    self.isConstrained = path.isConstrained
    self.isExpensive = path.isExpensive
    self.usesWifi = path.usesInterfaceType(.wifi)
    self.usesWiredEthernet = path.usesInterfaceType(.wiredEthernet)
    self.usesCellular = path.usesInterfaceType(.cellular)
  }

  /// Prioritization activates only on satisfied Wi-Fi, wired Ethernet, or unconstrained cellular
  /// paths (`isConstrained == false`, i.e., Low Data Mode disabled).
  var shouldPrioritizeHighestBitrate: Bool {
    guard status == .satisfied, !isConstrained else { return false }
    return usesWifi || usesWiredEthernet || usesCellular
  }

  static let unconstrainedWiFi = HLSNetworkPathSnapshot(
    status: .satisfied,
    isConstrained: false,
    usesWifi: true
  )

  static let unsatisfied = HLSNetworkPathSnapshot(
    status: .unsatisfied,
    isConstrained: false
  )
}
