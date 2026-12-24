//
//  AccentBarButtonItem.swift
//  iGhostVT
//

import Combine
import UIKit

/// A bar's button in the accent colour. Since iOS 26 one without a colour of its own is black. `.tintColor` will not do
/// for it: UIKit resolves that by asking for the button's colour again, until the stack is full.
final class AccentBarButtonItem: UIBarButtonItem {
    private var observations: Set<AnyCancellable> = []

    override init() {
        super.init()
        guard #available(iOS 26.0, *) else { return }
        tintColor = InterfaceAccent.color
        AppTheme.shared.didChange
            .sink { [weak self] in self?.tintColor = InterfaceAccent.color }
            .store(in: &observations)
        UserDefaults.observeChanges({ GhosttyAppConfiguration.customConfiguration }) { [weak self] _ in
            self?.tintColor = InterfaceAccent.color
        }
        .store(in: &observations)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
