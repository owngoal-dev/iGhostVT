//
//  PreferencesContractStubs.swift
//  iGhostVT
//

import UIKit

// The least that lets everything calling these compile. ios-settings replaces this file with the real ones.

final class SettingsController: UINavigationController {
    init(onDismiss _: @escaping () -> Void) {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
