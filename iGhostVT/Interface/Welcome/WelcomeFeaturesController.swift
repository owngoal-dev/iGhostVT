//
//  WelcomeFeaturesController.swift
//  iGhostVT
//

import UIKit

/// The first page: the app's icon and name, and what it does.
final class WelcomeFeaturesController: WelcomePageController {
    private static let iconSize: CGFloat = 64
    /// What comes in one after the other as the sheet comes up.
    private var arriving: [UIView] = []

    init(onProceed: @escaping () -> Void) {
        super.init(topMargin: 2 * DS.Padding.xl, button: String(localized: "Next"), onProceed: onProceed)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let icon = UIImageView(image: UIImage(named: "AlertIcon"))
        icon.contentMode = .scaleAspectFill
        icon.clipsToBounds = true
        icon.layer.cornerRadius = 14
        icon.layer.cornerCurve = .continuous
        icon.widthAnchor.constraint(equalToConstant: Self.iconSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: Self.iconSize).isActive = true
        // Leading, where the text begins, whichever side that is.
        let iconRow = UIStackView(arrangedSubviews: [icon, UIView()])
        let title = WelcomeTitleView(EditionText.welcome)
        let subtitle = StyledLabel(.body, color: .secondaryLabel)
        subtitle.text = EditionText.welcomeSubtitle
        subtitle.numberOfLines = 0
        let rule = UIView()
        rule.backgroundColor = .separator
        rule.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        let rows = EditionText.welcomeFeatures.map(WelcomeItemView.init)

        arriving = [iconRow, title, subtitle, rule] + rows
        arriving.forEach(column.addArrangedSubview)
        column.setCustomSpacing(DS.Padding.xl, after: iconRow)
        column.setCustomSpacing(DS.Padding.s, after: title)
        column.setCustomSpacing(DS.Padding.xl, after: subtitle)
        column.setCustomSpacing(DS.Padding.xl, after: rule)
        for view in arriving {
            view.alpha = 0
            view.transform = CGAffineTransform(translationX: 0, y: DS.Padding.m)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // There is nothing on the bar here, and the icon goes where it would be.
        navigationController?.setNavigationBarHidden(true, animated: animated && arriving.isEmpty)
        for (index, view) in arriving.enumerated() {
            DS.animate(.smooth, after: 0.2 + 0.07 * Double(index)) {
                view.alpha = 1
                view.transform = .identity
            }
        }
        arriving = []
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }
}

/// The app's name in the accent color, with a terminal's cursor blinking after it.
private final class WelcomeTitleView: UIView {
    private let text: String
    private let label = StyledLabel(.heroTitle)
    /// The same text all clear but for the cursor, which so stays in its place at any size and in any language.
    private let cursor = StyledLabel(.heroTitle)

    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        for label in [label, cursor] {
            label.numberOfLines = 0
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isAccessibilityElement = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: topAnchor),
                label.leadingAnchor.constraint(equalTo: leadingAnchor),
                label.bottomAnchor.constraint(equalTo: bottomAnchor),
                label.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        isAccessibilityElement = true
        accessibilityLabel = text.replacingOccurrences(of: "\n", with: " ")
        accessibilityTraits = .header
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(blink),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        show()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            show()
            blink()
        }
    }

    private func show() {
        // The space does not break, so that the cursor is never alone on a line.
        let block = "\u{202F}█"
        let all = text + block
        let name = (all as NSString).range(of: AppEdition.displayName)
        let end = NSRange(location: (text as NSString).length, length: (block as NSString).length)
        let words = NSMutableAttributedString(string: all, attributes: [.foregroundColor: UIColor.label])
        words.addAttribute(.foregroundColor, value: tintColor ?? .label, range: name)
        words.addAttribute(.foregroundColor, value: UIColor.clear, range: end)
        label.attributedText = words
        let mark = NSMutableAttributedString(string: all, attributes: [.foregroundColor: UIColor.clear])
        mark.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: end)
        cursor.attributedText = mark
    }

    @objc private func blink() {
        cursor.layer.removeAnimation(forKey: "blink")
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 0]
        blink.keyTimes = [0, 0.5, 1]
        blink.calculationMode = .discrete
        blink.duration = 1.2
        blink.repeatCount = .infinity
        // It would be gone after a visit to another app.
        blink.isRemovedOnCompletion = false
        cursor.layer.add(blink, forKey: "blink")
    }
}
