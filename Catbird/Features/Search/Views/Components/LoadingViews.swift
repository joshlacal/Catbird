import SwiftUI

/// View displaying placeholder loading rows
struct LoadingRowsView: View {
    let count: Int
    
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                loadingRow
                
                Divider()
                    .padding(.leading, 56)
            }
        }
        .redacted(reason: .placeholder)
        .catbirdShimmer()
    }
    
    private var loadingRow: some View {
        HStack(spacing: 12) {
            // Avatar placeholder
            Circle()
                .fill(Color.gray.opacity(0.2))
                .frame(width: 44, height: 44)
            
            // Content placeholder
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.gray.opacity(0.2))
                        .frame(width: 120, height: 14)
                    
                    Spacer()
                    
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.gray.opacity(0.2))
                        .frame(width: 40, height: 14)
                }
                
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.gray.opacity(0.2))
                    .frame(width: 180, height: 14)
                
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.gray.opacity(0.2))
                    .frame(height: 14)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal)
    }
}

#Preview("LoadingRowsView") {
  List {
    LoadingRowsView(count: 5)
  }
}
