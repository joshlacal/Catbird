//
//  StarterPackCardView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/19/25.
//

import SwiftUI
import Petrel

/// Card component for displaying a starter pack preview in feeds
struct StarterPackCardView: View {
    let starterPack: AppBskyGraphDefs.StarterPackViewBasic
  @Binding var path: CatbirdNavigationPath
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.embedCornerRadius) private var embedCornerRadius
    
    var body: some View {
        Button {
            path.append(NavigationDestination.starterPack(starterPack.uri))
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                // Header with creator info and pack title
                HStack(spacing: 12) {
                    // Pack/Creator icon
                    ZStack {
                        Circle()
                            .fill(Color.elevatedBackground(appState.themeManager, elevation: .medium, currentScheme: colorScheme))
                            .frame(width: 44, height: 44)
                        
                        AsyncProfileImage(
              url: starterPack.creator.finalAvatarURL(),
              displayName: starterPack.creator.displayName,
              handle: starterPack.creator.handle.description,
              size: 44,
              did: starterPack.creator.did.didString(),
              labels: starterPack.creator.labels
            )
                    }
                    
                    VStack(alignment: .leading, spacing: 2) {
                        // Try to get display name from record, fall back to generic name
                        if let pack = starterPack.record.decoded(AppBskyGraphStarterpack.self) {
                            Text(pack.name)
                                .appFont(AppTextRole.headline)
                                .lineLimit(1)
                        } else {
                            Text("Starter Pack", comment: "Fallback title for a starter pack card")
                                .appFont(AppTextRole.headline)
                        }
                        
                        EmbeddedAuthorNameView(
                            name: String(
                                localized: "By @\(starterPack.creator.handle.description)",
                                comment: "Starter pack creator attribution — variable is the creator's handle"
                            ),
                            verification: starterPack.creator.verification,
                            isAutomated: AutomationBadge.isSelfDeclared(labels: starterPack.creator.labels, authorDID: starterPack.creator.did)
                        )
                            .appFont(AppTextRole.caption)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    Image(systemName: "chevron.forward")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                }
                
                // Stats row - dynamically show what's available
                HStack(spacing: 16) {
                    if let count = starterPack.listItemCount {
                        statView(
                            count: count,
                            label: LocalizedStringResource("Profiles", comment: "Label under member count in a starter pack card")
                        )
                    }
                    
                    if let weekCount = starterPack.joinedWeekCount {
                        statView(
                            count: weekCount,
                            label: LocalizedStringResource("Joined This Week", comment: "Label under weekly join count in a starter pack card")
                        )
                    }
                    
                    if let allTimeCount = starterPack.joinedAllTimeCount {
                        statView(
                            count: allTimeCount,
                            label: LocalizedStringResource("Total Joins", comment: "Label under all-time join count in a starter pack card")
                        )
                    }
                    
                    Spacer()
                }
                .padding(.vertical, 4)
                
                // Visual cue to indicate this is a collection
                HStack(spacing: 4) {
                    ForEach(0..<3) { i in
                        Circle()
                            .fill(Color.accentColor.opacity(0.8 - Double(i) * 0.25))
                            .frame(width: 8, height: 8)
                    }
                    
                    Text("Tap to see recommended profiles and feeds")
                        .appFont(AppTextRole.caption)
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)
                }
                .padding(.top, 4)
            }
            .padding(Space.lg)
            .frame(maxWidth: .infinity)
            .catbirdCard(.embed, radius: embedCornerRadius)
        }
        .buttonStyle(.plain)
    }
    
    private func statView(count: Int, label: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(count, format: .number)
                .appFont(AppTextRole.subheadline)
                .fontWeight(.semibold)
            
            Text(label)
                .appFont(AppTextRole.caption2)
                .foregroundColor(.secondary)
        }
    }
}
