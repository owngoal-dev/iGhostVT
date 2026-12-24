//
//  ShareSheet.swift
//  iGhostVT
//

import UIKit

@MainActor
enum ShareSheet {
    /// Waits out the menu it was picked from: UIKit does not present into one that is closing.
    static func present(_ url: URL, in window: UIWindow?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            presentNow(url, in: window)
        }
    }

    private static func presentNow(_ url: URL, in window: UIWindow?) {
        guard let window, var top = window.rootViewController else { return }
        while let presented = top.presentedViewController {
            top = presented
        }
        let controller = UIActivityViewController(
            activityItems: [url],
            applicationActivities: nil,
        )
        // iPad and Catalyst crash without a popover anchor.
        if let popover = controller.popoverPresentationController {
            popover.sourceView = window
            popover.sourceRect = CGRect(
                x: window.bounds.midX,
                y: window.bounds.midY,
                width: 1,
                height: 1,
            )
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}
