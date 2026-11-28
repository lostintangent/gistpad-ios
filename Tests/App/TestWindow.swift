import Testing
import UIKit

/// A window in the app's scene for a test to show its views in. It's the size of the scene unless
/// the test gives it one, and closing it hands key back to the window that had it.
final class TestWindow: UIWindow {
    private weak var previous: UIWindow?

    init(size: CGSize? = nil) throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        super.init(windowScene: scene)
        if let size { frame.size = size }
    }

    required init?(coder: NSCoder) { nil }

    /// Shows `root`, laid out, as the key window.
    func show(_ root: UIViewController) {
        rootViewController = root
        makeKeyAndVisible()
        layoutIfNeeded()
    }

    func close() {
        rootViewController?.dismiss(animated: false)
        endEditing(true)
        isHidden = true
        rootViewController = nil
        previous?.makeKey()
    }
}

extension UIView {
    /// This view and every view under it that's a `View`.
    func descendants<View: UIView>(of type: View.Type = UIView.self) -> [View] {
        [self as? View].compactMap(\.self) + subviews.flatMap { $0.descendants(of: type) }
    }
}
