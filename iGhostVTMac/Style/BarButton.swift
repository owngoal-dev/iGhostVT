//
//  BarButton.swift
//  iGhostVT
//

import AppKit
import Combine

/// A bar's symbol button: the bare symbol, dimmed while pressed. Its glass is the bar's.
final class BarButton: NSButton {
    var symbol: String {
        didSet { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    private var textSize: AnyCancellable?

    init(symbol: String, label: String, side: CGFloat = 31) {
        self.symbol = symbol
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        symbolConfiguration = DS.symbolConfiguration(.control)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .labelColor
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityLabel(label)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
        ])
        textSize = DS.textSizeDidChange.sink { [weak self] in
            self?.symbolConfiguration = DS.symbolConfiguration(.control)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
