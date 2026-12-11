import SwiftUI

#if os(iOS)

    extension MLSOrdinaryConversationDetailView {
        struct InfoRow: View {
            let label: LocalizedStringKey
            let value: String

            var body: some View {
                HStack {
                    Text(label)
                        .appFont(AppTextRole.footnote)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(verbatim: value)
                        .appFont(AppTextRole.footnote)
                        .foregroundColor(.primary)
                }
            }
        }
    }

#endif
