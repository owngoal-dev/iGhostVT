//
//  TabListParts.swift
//  iGhostVT
//

import UIKit

/// A tab's title over its subtitle, spoken as one.
class TabNameStack: UIStackView {
    let title: TabTitleLabel
    private let subtitle = TabSubtitleLabel()

    weak var tab: TerminalTab? {
        didSet {
            title.tab = tab
            subtitle.tab = tab
        }
    }

    init(_ role: DS.TextRole, spacing: CGFloat) {
        title = TabTitleLabel(role)
        super.init(frame: .zero)
        axis = .vertical
        self.spacing = spacing
        addArrangedSubview(title)
        addArrangedSubview(subtitle)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var spokenText: String {
        [title.text, subtitle.text].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// As tall as Auto Layout makes the two labels, each a whole number of pixels.
    static func height(_ role: DS.TextRole, spacing: CGFloat) -> CGFloat {
        let scale = max(1, UITraitCollection.current.displayScale)
        let lines = [role, .caption].map { (DS.font($0).lineHeight * scale).rounded(.up) / scale }
        return lines[0] + spacing + lines[1]
    }
}

/// A button whose configuration takes its fonts from `DS`, again at every text size.
class TextSizedButton: UIButton {
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.preferredContentSizeCategory != previous?.preferredContentSizeCategory {
            setNeedsUpdateConfiguration()
        }
    }
}

/// The × of a row or a card.
final class TabListCloseButton: TextSizedButton {
    static let side: CGFloat = 24

    init(onTap: @escaping () -> Void) {
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark")
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = .secondaryLabel
        self.configuration = configuration
        configurationUpdateHandler = { button in
            button.configuration?.preferredSymbolConfigurationForImage = DS.symbolConfiguration(.captionEmphasis)
        }
        addAction(UIAction { _ in onTap() }, for: .primaryActionTriggered)
        accessibilityLabel = String(localized: "Close Tab")
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.side),
            heightAnchor.constraint(equalToConstant: Self.side),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

extension UIView {
    /// Runs a tab list's update with the spring the model asked for, or at once.
    static func updateTabList(_ motion: TabMotion?, _ changes: @escaping (_ animated: Bool) -> Void) {
        guard let motion, !UIAccessibility.isReduceMotionEnabled else {
            performWithoutAnimation { changes(false) }
            return
        }
        DS.animate(motion == .structure ? .structure : .smooth) { changes(true) }
    }

    /// `view` fills this one, `insets` in from its edges.
    func fill(with view: UIView, insets: NSDirectionalEdgeInsets = .zero) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.leading),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.trailing),
        ])
    }
}
