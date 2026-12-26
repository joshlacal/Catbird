import SwiftData

/// In-memory settings stores used by this test process. `AppState` schedules work against its
/// store (the preferences load in `PreferencesManager.configure`, debounced `AppSettings` saves)
/// that can run after a test returns, and SwiftData stops the process when that work reads a
/// model of a released store. So the stores are never released mid-process.
@MainActor
enum TestSettingsStores {
  private static var containers: [ModelContainer] = []

  static func retain(_ container: ModelContainer) {
    containers.append(container)
  }
}
