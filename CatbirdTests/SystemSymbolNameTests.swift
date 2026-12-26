#if os(iOS)
  import Foundation
  import Testing
  import UIKit

  @Suite("SF Symbol names")
  struct SystemSymbolNameTests {
    /// A name that doesn't exist draws nothing and raises no error, so the gap is easy to miss.
    @Test("Every symbol the app names exists")
    func namesExist() throws {
      let app = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Catbird")
      let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
      let pattern = try NSRegularExpression(pattern: #"(?:systemName|ystemImage): "([a-z0-9.]+)""#)

      var filesByName: [String: Set<String>] = [:]
      for case let file as URL in files where file.pathExtension == "swift" {
        let source = try String(contentsOf: file, encoding: .utf8)
        for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
          guard let name = Range(match.range(at: 1), in: source) else { continue }
          filesByName[String(source[name]), default: []].insert(file.lastPathComponent)
        }
      }

      #expect(filesByName.count > 200, "The app's source files were not read")
      for (name, files) in filesByName where UIImage(systemName: name) == nil {
        Issue.record("\(name) doesn't exist, used in \(files.sorted().joined(separator: ", "))")
      }
    }
  }
#endif
