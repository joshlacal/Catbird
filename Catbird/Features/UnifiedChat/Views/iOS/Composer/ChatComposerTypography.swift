#if os(iOS)
  import Observation
  import UIKit

  /// A mounted UIKit composer needs to follow Catbird's text settings as
  /// well as Dynamic Type. Reuse the editor so its selection stays intact.
  @MainActor
  enum ChatComposerTypography {
    static func install<Control: UIView>(
      on control: Control, using fonts: FontManager,
      refresh: @escaping @MainActor (Control) -> Void
    ) {
      refresh(control)
      control.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Control, _) in
        refresh(view)
      }
      observe(control, using: fonts, refresh: refresh)
    }

    private static func observe<Control: UIView>(
      _ control: Control, using fonts: FontManager,
      refresh: @escaping @MainActor (Control) -> Void
    ) {
      withObservationTracking {
        _ = fonts.generation
      } onChange: { [weak control, weak fonts] in
        // Observation fires before the property is written. Read the latest
        // snapshot once the settings update has completed on the main actor.
        Task { @MainActor [weak control, weak fonts] in
          guard let control, let fonts else { return }
          observe(control, using: fonts, refresh: refresh)
          refresh(control)
        }
      }
    }
  }
#endif
