/// A section container for search results
import SwiftUI

/// An enhanced results section with customizable styling
struct EnhancedResultsSection<Content: View>: View {
    let title: LocalizedStringResource
    let icon: String
    let count: Int?
    let showDivider: Bool
    let alignment: HorizontalAlignment
    @ViewBuilder let content: () -> Content
    @Environment(\.catbirdTheme) private var theme
    
    init(
        title: LocalizedStringResource,
        icon: String,
        count: Int? = nil,
        showDivider: Bool = true,
        alignment: HorizontalAlignment = .leading,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.count = count
        self.showDivider = showDivider
        self.alignment = alignment
        self.content = content
    }
    
    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(theme.accentText)
                    .appFont(AppTextRole.headline)
                
                Text(title)
                    .appFont(AppTextRole.headline)
                
                if let count = count {
                    Text(verbatim: "(\(count.formatted(.number)))")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(theme.text(.secondary))
                        .padding(.leading, Space.hairline)
                }
                
                Spacer()
            }
            .padding(.vertical, Space.md)
            .padding(.horizontal, Space.screenMargin)
            .background(theme.surface(.card))
            
            if showDivider {
                CatbirdHairline(extent: .fullWidth)
            }
            
            content()
                .padding(.horizontal, Space.screenMargin)
                .padding(.vertical, Space.sm)
        }
        .background(theme.surface(.card))
        .catbirdClip(.md)
        .catbirdElevation(.raised)
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.sm)
    }
}


#Preview("EnhancedResultsSection") {
  EnhancedResultsSection(title: "Posts", icon: "text.bubble", count: 42) {
    ForEach(0..<3, id: \.self) { i in
      Text("Result \(i)")
        .padding()
    }
  }
}
