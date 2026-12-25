//
//  WelcomeFeaturesController.swift
//  iGhostVT
//

import UIKit

/// The first page: the app's icon and name, and what it does.
final class WelcomeFeaturesController: WelcomePageController {
    private static let iconSize: CGFloat = 64
    /// At least so wide, a page that is lower than the sheet asks for has the icon beside the title: an iPhone or a small
    /// iPad on its side.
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
        let title = WelcomeTitleLabel()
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
        let isLow = view.bounds.height < WelcomeController.sheetSize.height && view.bounds.width >= Self.wideWidth
        arrangeHeading(isBeside: isLow && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
        // The navigation bar has nothing in it on this page, and its room is what the last row lacks on an iPhone Duo.
        let bar = isLow ? navigationController?.navigationBar.frame.height ?? 0 : 0
        columnTop.constant = DS.Padding.s - bar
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

/// The title of the first page, with the app's name in the accent color.
private final class WelcomeTitleLabel: StyledLabel {
    init() {
        super.init(.heroTitle)
        numberOfLines = 0
        accessibilityTraits.insert(.header)
        show()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        show()
    }

    private func show() {
        let title = NSMutableAttributedString(string: EditionText.welcome)
        let name = (title.string as NSString).range(of: AppEdition.displayName)
        title.addAttribute(.foregroundColor, value: tintColor ?? .label, range: name)
        attributedText = title
    }
}
