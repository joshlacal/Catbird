import SwiftUI
import EmojiKit

extension View {
  func customEmojiPicker(
    isPresented: Binding<Bool>,
    title: LocalizedStringKey = "Emoji",
    onEmojiSelected: @escaping (String) -> Void
  ) -> some View {
    modifier(
      EmojiKitPickerSheetModifier(
        isPresented: isPresented,
        title: title,
        onEmojiSelected: onEmojiSelected
      )
    )
  }
}

private struct EmojiKitPickerSheetModifier: ViewModifier {
  @Binding var isPresented: Bool
  let title: LocalizedStringKey
  let onEmojiSelected: (String) -> Void

  func body(content: Content) -> some View {
    content.sheet(isPresented: $isPresented) {
      EmojiKitPickerSheet(title: title) { emoji in
        onEmojiSelected(emoji)
        isPresented = false
      }
      #if os(iOS)
      .presentationDragIndicator(.visible)
      .presentationDetents([.medium, .large])
      #endif
    }
  }
}

struct EmojiKitPickerSheet: View {
  let title: LocalizedStringKey
  let onEmojiSelected: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var query = ""
  @State private var selection = Emoji.GridSelection()

  init(title: LocalizedStringKey, onEmojiSelected: @escaping (String) -> Void) {
    self.title = title
    self.onEmojiSelected = onEmojiSelected
  }

  private var categories: [EmojiCategory] {
    [.recent, .frequent] + .standard
  }

  private var categoryStripItems: [EmojiCategory] {
    categories.filter { !$0.emojis.isEmpty }
  }

  var body: some View {
    NavigationStack {
      GeometryReader { geo in
        ScrollViewReader { proxy in
          VStack(spacing: 0) {
            if query.isEmpty, !categoryStripItems.isEmpty {
              categoryStrip(proxy: proxy)
              Divider()
            }

            ScrollView(.vertical) {
              EmojiGrid(
                axis: .vertical,
                categories: categories,
                query: query,
                selection: $selection,
                registerSelectionFor: [.recent, .frequent],
                geometryProxy: geo,
                action: { emoji in
                  onEmojiSelected(emoji.char)
                  dismiss()
                },
                sectionTitle: { $0.view },
                gridItem: { $0.view }
              )
            }
            .onAppear {
              Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                proxy.scrollTo(selection)
              }
            }
            .onChange(of: selection) {
              proxy.scrollTo(selection)
            }
          }
        }
      }
      .navigationTitle(title)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
      #else
      .searchable(text: $query)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
    }
    .emojiGridStyle(.standard)
  }

  private func categoryStrip(proxy: ScrollViewProxy) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.md) {
        ForEach(categoryStripItems, id: \.id) { category in
          Button {
            self.selection = Emoji.GridSelection(category: category)
            Motion.withAnimation(Motion.instant, reduceMotion: self.reduceMotion) {
              proxy.scrollTo(category)
            }
          } label: {
            self.categoryIcon(for: category)
          }
          .buttonStyle(.catbirdIcon(isCategorySelected(category) ? .muted : .quiet, size: .sm))
          .accessibilityLabel(Text(category.localizedName))
        }
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
    }
  }

  private func categoryIcon(for category: EmojiCategory) -> Image {
    switch category.id {
    case EmojiCategory.Persisted.frequent.id:
      return Image(systemName: "flame")
    default:
      return category.symbolIcon
    }
  }

  private func isCategorySelected(_ category: EmojiCategory) -> Bool {
    selection.category?.id == category.id
  }
}

#Preview("Emoji Picker") {
  @Previewable @State var showPicker = true
  Text(verbatim: "Tap to show emoji picker")
    .customEmojiPicker(isPresented: $showPicker, title: "Add Reaction") { emoji in
      print(emoji)
    }
}
