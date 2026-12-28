import SwiftUI
import UIKit

/// The lock screen in a window of its own, above everything the app shows. A view over the root would
/// leave open sheets and dialogs visible; removing the root would lose unsent text and open screens.
@MainActor
final class AppLockWindow: AppLockCovering {
    private let makeContent: @MainActor () -> AppLockView
    private var window: UIWindow?
    private weak var previousKeyWindow: UIWindow?

    init(makeContent: @escaping @MainActor () -> AppLockView) {
        self.makeContent = makeContent
    }

    func show() -> Bool {
        if window != nil { return true }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return false }
        // The keyboard and its suggestions sit above every window.
        for other in scene.windows { other.endEditing(true) }
        previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        // Opaque by itself: the app switcher's picture may be taken before SwiftUI has drawn.
        window.backgroundColor = .systemBackground
        window.rootViewController = UIHostingController(rootView: makeContent())
        window.accessibilityViewIsModal = true
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
        return true
    }

    func hide() {
        guard let window else { return }
        window.isHidden = true
        window.rootViewController = nil
        self.window = nil
        previousKeyWindow?.makeKey()
    }
}
