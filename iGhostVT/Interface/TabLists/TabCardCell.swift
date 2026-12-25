//
//  TabCardCell.swift
//  iGhostVT
//

import Combine
import UIKit

/// One tab in the overview: its name and ×, over a picture of its terminal.
final class TabCardCell: UICollectionViewCell {
    private static let previewHeight: CGFloat = 156
    static let cornerRadius = DS.Radius.l

    static var height: CGFloat {
        max(TabNameStack.height(.captionEmphasis, spacing: 1), TabListCloseButton.side)
            + 2 * DS.Padding.s + previewHeight
    }

    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    private let card = UIView()
    private let header = UIStackView()
    private let names = TabCardName(.captionEmphasis, spacing: 1)
    private let lockBadge = TabLockBadgeView()
    private lazy var closeButton = TabListCloseButton { [weak self] in self?.onClose?() }
    private let preview = TabCardPreview()
    private var observations: Set<AnyCancellable> = []

    var isActive = false {
        didSet {
            names.accessibilityTraits = isActive ? [.button, .selected] : .button
            showBorder()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.15
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 4)

        card.clipsToBounds = true
        card.layer.cornerRadius = Self.cornerRadius
        card.layer.cornerCurve = .continuous
        contentView.fill(with: card)

        names.onActivate = { [weak self] in self?.onSelect?() }
        names.isAccessibilityElement = true
        [names, lockBadge, closeButton].forEach(header.addArrangedSubview)
        header.alignment = .center
        header.spacing = DS.Padding.xs
        header.setCustomSpacing(DS.Padding.m, after: names)
        header.isLayoutMarginsRelativeArrangement = true
        header.insetsLayoutMarginsFromSafeArea = false
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: DS.Padding.s,
            leading: DS.Padding.m,
            bottom: DS.Padding.s,
            trailing: DS.Padding.m,
        )
        header.backgroundColor = .label.withAlphaComponent(0.06)
        lockBadge.setContentHuggingPriority(.required, for: .horizontal)
        lockBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [header, preview] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        // Gives way: the cell's own height, set from the same numbers, rounds differently.
        let previewHeight = preview.heightAnchor.constraint(equalToConstant: Self.previewHeight)
        previewHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            preview.topAnchor.constraint(equalTo: header.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            previewHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ tab: TerminalTab, isActive: Bool) {
        names.tab = tab
        self.isActive = isActive
        showTheme()
        observations = []
        tab.attributes.$lock.sink { [weak self] in self?.lockBadge.lock = $0 }.store(in: &observations)
        // Nil once the picture is out of date: the screen's text stands in for it.
        tab.$previewImage.sink { [weak self, weak tab] image in
            if let image {
                self?.preview.show(image)
            } else {
                self?.preview.show(tab?.snapshotPreview() ?? "")
            }
        }.store(in: &observations)
    }

    func showTheme() {
        card.backgroundColor = AppTheme.shared.backgroundColor
        header.followThemeLook(traitCollection)
        preview.showTheme()
        showBorder()
    }

    private func showBorder() {
        let color = isActive ? tintColor : AppTheme.shared.hairlineColor
        card.layer.borderColor = color?.resolvedColor(with: traitCollection).cgColor
        card.layer.borderWidth = isActive ? 2 : 1
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = shape.cgPath
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        showBorder()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) {
            showTheme()
        }
    }

    func previewParameters() -> UIDragPreviewParameters {
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = AppTheme.shared.backgroundColor
        parameters.visiblePath = shape
        return parameters
    }

    private var shape: UIBezierPath {
        UIBezierPath(roundedRect: bounds, cornerRadius: Self.cornerRadius)
    }
}

/// The card's one stop for VoiceOver besides ×; the picture under it is hidden from it.
private final class TabCardName: TabNameStack {
    var onActivate: (() -> Void)?

    override var accessibilityLabel: String? {
        get { spokenText }
        set {}
    }

    override var accessibilityValue: String? {
        get { title.accessibilityValue }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return onActivate != nil
    }
}

private final class TabCardPreview: UIView {
    private let picture = UIImageView()
    private let text = UILabel()

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        accessibilityElementsHidden = true
        text.numberOfLines = 0
        addSubview(picture)
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ image: UIImage) {
        picture.image = image
        text.attributedText = nil
        setNeedsLayout()
    }

    func show(_ screen: String) {
        picture.image = nil
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 1
        // As the terminal lays it out, whichever way the interface reads.
        style.alignment = .left
        style.baseWritingDirection = .leftToRight
        text.attributedText = NSAttributedString(string: screen, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 7, weight: .regular),
            .foregroundColor: AppTheme.shared.foregroundColor,
            .paragraphStyle: style,
        ])
        setNeedsLayout()
    }

    func showTheme() {
        guard text.attributedText != nil else { return }
        text.textColor = AppTheme.shared.foregroundColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let size = picture.image?.size, size.width > 0, size.height > 0 {
            // Filled from the top left: a wider terminal loses its line ends, not its prompt.
            let scale = max(bounds.width / size.width, bounds.height / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        }
        let area = bounds.insetBy(dx: DS.Padding.s, dy: DS.Padding.s)
        let height = min(area.height, text.sizeThatFits(CGSize(width: area.width, height: .infinity)).height)
        text.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, height))
    }
}
