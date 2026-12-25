//
//  NoTabsView.swift
//  iGhostVT
//

import Combine
import UIKit

/// What a window without tabs shows. In the theme's colors, which need not follow the system's light and dark.
final class NoTabsView: UIView {
    private let prompt = StyledLabel(.heroPrompt)
    private let title = StyledLabel(.title)
    private let credit = StyledLabel(.caption)
    private var cancellables: Set<AnyCancellable> = []

    var showsCredit = false {
        didSet { credit.isHidden = !showsCredit }
    }

    init() {
        super.init(frame: .zero)
        prompt.text = "❯"
        prompt.isAccessibilityElement = false
        title.textAlignment = .center
        title.numberOfLines = 0
        #if !GHOST_REMOTE
            credit.text = String(localized: "OwnGoal Studio × AI")
        #endif
        credit.textAlignment = .center
        credit.numberOfLines = 0
        credit.isHidden = true

        let stack = UIStackView(arrangedSubviews: [prompt, title])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = DS.Padding.l
        for view in [stack, credit] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let margin = DS.Padding.xl
        // A keyboard can leave a shorter window than the text; the frame comes from outside and wins.
        let bottom = credit.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -margin)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * margin),
            credit.centerXAnchor.constraint(equalTo: centerXAnchor),
            credit.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -2 * margin),
            bottom,
        ])

        applyTheme()
        AppTheme.shared.didChange
            .sink { [weak self] in self?.applyTheme() }
            .store(in: &cancellables)
        #if GHOST_REMOTE
            title.text = String(localized: "No Open Tabs")
        #else
            MacLaunchAgent.shared.$status
                .sink { [weak self] status in
                    self?.title.text = status == .rebinding
                        ? String(localized: "Updating Terminal Helper…")
                        : String(localized: "No Open Tabs")
                }
                .store(in: &cancellables)
        #endif
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyTheme() {
        let color = AppTheme.shared.foregroundColor
        prompt.textColor = color.withAlphaComponent(0.7)
        title.textColor = color
        credit.textColor = color.withAlphaComponent(0.4)
    }
}
