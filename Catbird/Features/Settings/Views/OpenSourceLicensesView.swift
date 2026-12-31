import SwiftUI

struct OpenSourceLicensesView: View {
  var body: some View {
    ResponsiveContentView {
      List {
        Section {
        } footer: {
          Text("Catbird is built with these open source packages. Thank you to their maintainers and contributors.")
        }

        Section("Packages") {
          ForEach(OpenSourceLicenseCatalog.all) { package in
            NavigationLink {
              OpenSourceLicenseDetailView(package: package)
            } label: {
              LicenseRow(package: package)
            }
          }
        }
      }
    }
    .navigationTitle("Open Source Licenses")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
  }
}

private struct LicenseRow: View {
  let package: OpenSourceLicense

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack {
        Text(package.name)
          .appHeadline()

        Spacer()

        CatbirdBadge(Text(verbatim: package.license), tone: .neutral)
      }

      HStack {
        Text(package.author)
          .appSubheadline()
          .foregroundStyle(.secondary)

        Spacer()

        if let version = package.version {
          Text("Version \(version)")
            .appCaption()
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.vertical, Space.hairline)
    .accessibilityElement(children: .combine)
  }
}

private struct OpenSourceLicenseDetailView: SettingsFormContent {
  let package: OpenSourceLicense

  var body: some View {
    List {
      Section {
        LabeledContent("License", value: package.license)
        if let version = package.version {
          LabeledContent("Version", value: version)
        }
        Link("View Project Website", destination: package.url)
      }

      Section("License Text") {
        Text(package.text)
          .appFont(AppTextRole.footnote)
          .textSelection(.enabled)
      }
    }
    .navigationTitle(package.name)
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
      OpenSourceLicensesView()
    }
  }
}
#endif
