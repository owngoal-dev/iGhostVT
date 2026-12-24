//
//  CopiedIndicator.swift
//  iGhostVT
//

import SPIndicator
import UIKit

/// Presents a copy confirmation on the command's window (which may differ from the key window on iPad).
@MainActor
enum CopiedIndicator {
    static func present(in window: UIWindow?) {
        let indicator = SPIndicatorView(
            title: String(localized: "Copied"),
            preset: .done,
        )
        indicator.presentWindow = window
        indicator.present(haptic: .success)
    }
}
