#if os(iOS)
  import UIKit

  /// Keeps the software keyboard available, and records where UIKit put it.
  ///
  /// A freshly started simulator can report a hardware keyboard for its first
  /// minute. UIKit then minimizes the software keyboard, so waiting cannot show it.
  @MainActor
  final class KeyboardReceipt: NSObject {
    private(set) var shownFrame: CGRect?

    override init() {
      super.init()
      setMinimizesForHardwareKeyboard(false)
      NotificationCenter.default.addObserver(
        self, selector: #selector(didShow(_:)),
        name: UIResponder.keyboardDidShowNotification, object: nil)
    }

    @objc private func didShow(_ notification: Notification) {
      shownFrame =
        (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
    }

    /// A busy Mac can take seconds to show the keyboard, and another window can
    /// take focus meanwhile. Gives up after 40 passes, so callers still check the result.
    func waitForKeyboard(
      focusing input: UIView, guide: UILayoutGuide, pass: () async -> Void
    ) async {
      for _ in 0..<40 {
        if input.isFirstResponder, shownFrame != nil, guide.layoutFrame.height > 100 { return }
        if !input.isFirstResponder { input.becomeFirstResponder() }
        await pass()
      }
    }

    func stop() {
      NotificationCenter.default.removeObserver(
        self, name: UIResponder.keyboardDidShowNotification, object: nil)
      setMinimizesForHardwareKeyboard(true)
    }

    /// UIKit has no public switch for this. If the private one goes away, the
    /// caller's own keyboard checks still fail on a simulator that needs it.
    private func setMinimizesForHardwareKeyboard(_ enabled: Bool) {
      let shared = NSSelectorFromString("sharedInstance")
      let setter = NSSelectorFromString("setAutomaticMinimizationEnabled:")
      guard let type = NSClassFromString("UIKeyboardImpl") as? NSObject.Type,
        type.responds(to: shared),
        let keyboard = type.perform(shared)?.takeUnretainedValue() as? NSObject,
        keyboard.responds(to: setter)
      else { return }
      typealias Setter = @convention(c) (NSObject, Selector, Bool) -> Void
      unsafeBitCast(keyboard.method(for: setter), to: Setter.self)(keyboard, setter, enabled)
    }
  }
#endif
