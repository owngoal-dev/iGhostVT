//
//  TabTitleLabels.swift
//  iGhostVT
//

import Combine
import UIKit

/// A tab's name, kept up to date wherever it is shown.
final class TabTitleLabel: StyledLabel {
    weak var tab: TerminalTab? {
        didSet {
            retitles = tab?.retitles.sink { [weak self] canFade in self?.update(fading: canFade) }
            update(fading: false)
        }
    }

    private var retitles: AnyCancellable?

    init(_ role: DS.TextRole = .labelEmphasis) {
        super.init(role)
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func update(fading: Bool) {
        show(tab.map { TitleGlyphs.asText($0.displayTitle) }, fading: fading)
        accessibilityValue = tab.flatMap { tab in
            tab.isRemote ? tab.remoteHostName ?? String(localized: "Remote") : nil
        }
    }
}

/// Where a tab is: its folder, with the device before it unless `showsDevice` is off.
final class TabSubtitleLabel: StyledLabel {
    var showsDevice: Bool {
        didSet { update(fading: false) }
    }

    weak var tab: TerminalTab? {
        didSet {
            retitles = tab?.retitles.sink { [weak self] canFade in self?.update(fading: canFade) }
            update(fading: false)
        }
    }

    private var retitles: AnyCancellable?

    init(showsDevice: Bool = true) {
        self.showsDevice = showsDevice
        super.init(.caption, color: .secondaryLabel)
        lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func update(fading: Bool) {
        show(tab.map { showsDevice ? $0.secondaryTitle : $0.directoryName }, fading: fading)
    }
}

private extension UILabel {
    func show(_ text: String?, fading: Bool) {
        guard text != self.text else { return }
        if fading, window != nil, !UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.duration = 0.3
            layer.add(fade, forKey: "retitle")
        }
        self.text = text
    }
}

/// The padlock of a locked tab; not there at all for one that is not.
final class TabLockBadgeView: UIImageView {
    var lock: TabLock? {
        didSet {
            isHidden = lock == nil
            isAccessibilityElement = lock != nil
            accessibilityLabel = lock?.badgeTitle
        }
    }

    private let role: DS.TextRole

    init(_ role: DS.TextRole = .captionEmphasis) {
        self.role = role
        super.init(image: UIImage(systemName: "lock.fill"))
        tintColor = .secondaryLabel
        isHidden = true
        preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: DS.font(role))
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: DS.font(role))
        }
    }
}
