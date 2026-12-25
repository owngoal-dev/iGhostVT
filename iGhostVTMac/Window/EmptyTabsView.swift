//
//  EmptyTabsView.swift
//  iGhostVT
//

import AppKit
import Combine

/// Where the terminals would be, while there is none.
final class EmptyTabsView: NSView {
    private let prompt = StyledLabel(.heroPrompt)
    private let message = StyledLabel(.title)
    private let credit = StyledLabel(.caption)
    private var subscriptions: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        prompt.stringValue = "❯"
        prompt.setAccessibilityElement(false)
        message.alignment = .center
        credit.stringValue = String(localized: "OwnGoal Studio × AI")
        let center = NSStackView(views: [prompt, message])
        center.orientation = .vertical
        center.spacing = DS.Padding.l
        for view in [center, credit] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let widest = center.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * DS.Padding.xl)
        // Not while the view has no size yet.
        widest.priority = .required - 1
        NSLayoutConstraint.activate([
            center.centerXAnchor.constraint(equalTo: centerXAnchor),
            center.centerYAnchor.constraint(equalTo: centerYAnchor),
            widest,
            credit.centerXAnchor.constraint(equalTo: centerXAnchor),
            credit.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DS.Padding.xl),
        ])
        colorText()
        AppTheme.shared.didChange.sink { [weak self] in
            self?.colorText()
        }.store(in: &subscriptions)
        MacLaunchAgent.shared.$status.sink { [weak self] status in
            self?.message.stringValue = status == .rebinding
                ? String(localized: "Updating Terminal Helper…")
                : String(localized: "No Open Tabs")
        }.store(in: &subscriptions)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func colorText() {
        let color = AppTheme.shared.foregroundColor
        prompt.textColor = color.withAlphaComponent(0.7)
        message.textColor = color
        credit.textColor = color.withAlphaComponent(0.4)
    }
}
