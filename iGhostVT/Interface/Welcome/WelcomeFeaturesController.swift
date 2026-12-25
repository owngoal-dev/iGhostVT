//
//  WelcomeFeaturesController.swift
//  iGhostVT
//

import UIKit

/// The first page: the app's icon and name, and what it does.
final class WelcomeFeaturesController: WelcomePageController {
    private static let iconSize: CGFloat = 64
    /// A page lower than this, but at least so wide, has the icon beside the title: an iPhone or a small iPad on its side.
    private static let lowHeight: CGFloat = 660
    private static let wideWidth: CGFloat = 500
    /// The icon and the title.
    private let heading = UIStackView()
    /// What comes in one after the other as the sheet comes up.
    private var arriving: [UIView] = []

    init(onProceed: @escaping () -> Void) {
        super.init(button: String(localized: "Next"), onProceed: onProceed)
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
        let title = WelcomeTitleView(EditionText.welcome)
        let subtitle = StyledLabel(.body, color: .secondaryLabel)
        subtitle.text = EditionText.welcomeSubtitle
        subtitle.numberOfLines = 0
        let rule = UIView()
        rule.backgroundColor = .separator
        rule.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        let rows = EditionText.welcomeFeatures.map(WelcomeItemView.init)

        heading.addArrangedSubview(icon)
        heading.addArrangedSubview(title)
        arrangeHeading(isBeside: false)
        ([heading, subtitle, rule] + rows).forEach(column.addArrangedSubview)
        column.setCustomSpacing(DS.Padding.s, after: heading)
        column.setCustomSpacing(DS.Padding.xl, after: subtitle)
        column.setCustomSpacing(DS.Padding.xl, after: rule)
        arriving = [icon, title, subtitle, rule] + rows
        for view in arriving {
            view.alpha = 0
            view.transform = CGAffineTransform(translationX: 0, y: DS.Padding.m)
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isLow = view.bounds.height < Self.lowHeight && view.bounds.width >= Self.wideWidth
        arrangeHeading(isBeside: isLow && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
    }

    private func arrangeHeading(isBeside: Bool) {
        heading.axis = isBeside ? .horizontal : .vertical
        heading.alignment = isBeside ? .center : .leading
        heading.spacing = isBeside ? DS.Padding.l : DS.Padding.xl
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        for (index, view) in arriving.enumerated() {
            DS.animate(.smooth, after: 0.2 + 0.07 * Double(index)) {
                view.alpha = 1
                view.transform = .identity
            }
        }
        arriving = []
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

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            show()
        }
    }

    private func show() {
        let words = NSMutableAttributedString(string: text, attributes: [.foregroundColor: UIColor.label])
        let name = (text as NSString).range(of: AppEdition.displayName)
        words.addAttribute(.foregroundColor, value: tintColor ?? .label, range: name)
        words.append(block(isShown: false))
        let mark = NSMutableAttributedString(string: text, attributes: [.foregroundColor: UIColor.clear])
        mark.append(block(isShown: true))
        // The name is in Latin letters in Arabic too, and has a line of its own there.
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        for text in [words, mark] {
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        }
        label.attributedText = words
        cursor.attributedText = mark
    }

    /// The cursor, or its place: as high as a capital and a little below the line, half as wide as the text is large.
    private func block(isShown: Bool) -> NSAttributedString {
        let font = DS.font(.heroTitle)
        let block = NSTextAttachment()
        block.image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
            guard isShown else { return }
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }.withRenderingMode(isShown ? .alwaysTemplate : .alwaysOriginal)
        let below = -font.descender / 2
        block.bounds = CGRect(x: 0, y: -below, width: font.pointSize / 2, height: font.capHeight + 2 * below)
        // The space does not break, so that the cursor is never alone on a line.
        let end = NSMutableAttributedString(string: "\u{202F}")
        end.append(NSAttributedString(attachment: block))
        let attributes: [NSAttributedString.Key: Any] = [.foregroundColor: UIColor.secondaryLabel, .font: font]
        end.addAttributes(attributes, range: NSRange(location: 0, length: end.length))
        return end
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
