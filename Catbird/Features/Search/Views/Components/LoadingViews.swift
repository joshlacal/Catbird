import SwiftUI

/// View displaying placeholder loading rows
struct LoadingRowsView: View {
    let count: Int
    @Environment(\.catbirdTheme) private var theme
    
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                loadingRow
                
                CatbirdHairline(extent: .leadingInset(Space.screenMargin + AvatarSize.md + Space.md))
            }
        }
        .redacted(reason: .placeholder)
        .catbirdShimmer()
    }
    
    private var loadingRow: some View {
        HStack(spacing: Space.md) {
            // Avatar placeholder
            Circle()
                .fill(theme.surface(.elevated))
                .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
            
            // Content placeholder
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack {
                    Radius.xs.shape
                        .fill(theme.surface(.elevated))
                        .frame(width: 120, height: 14)
                    
                    Spacer()
                    
                    Radius.xs.shape
                        .fill(theme.surface(.elevated))
                        .frame(width: 40, height: 14)
                }
                
                Radius.xs.shape
                    .fill(theme.surface(.elevated))
                    .frame(width: 180, height: 14)
                
                Radius.xs.shape
                    .fill(theme.surface(.elevated))
                    .frame(height: 14)
            }
        }
        .padding(.vertical, Space.md)
        .padding(.horizontal, Space.screenMargin)
    }
}

#Preview("LoadingRowsView") {
  List {
    LoadingRowsView(count: 5)
  }
}
