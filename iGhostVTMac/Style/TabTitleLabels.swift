//
//  TabTitleLabels.swift
//  iGhostVT
//

import AppKit
import Combine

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
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func update(fading: Bool) {
        let title = tab.map { TitleGlyphs.asText($0.displayTitle) } ?? ""
        show(title, fading: fading)
        // VoiceOver reads nothing of a label but its value.
        let device = tab.flatMap { tab in
            tab.isRemote ? tab.remoteHostName ?? String(localized: "Remote") : nil
        }
        setAccessibilityValue([title, device].compactMap(\.self).joined(separator: ", "))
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
        super.init(.caption, color: .secondaryLabelColor)
        lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func update(fading: Bool) {
        show(tab.map { showsDevice ? $0.secondaryTitle : $0.directoryName } ?? "", fading: fading)
    }
}

private extension NSTextField {
    func show(_ text: String, fading: Bool) {
        guard text != stringValue else { return }
        if fading, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            wantsLayer = true
            let fade = CATransition()
            fade.duration = 0.3
            layer?.add(fade, forKey: "retitle")
        }
        stringValue = text
    }
}

/// The padlock of a locked tab; not there at all for one that is not.
final class TabLockBadgeView: NSImageView {
    var lock: TabLock? {
        didSet {
            isHidden = lock == nil
            setAccessibilityElement(lock != nil)
            setAccessibilityLabel(lock?.badgeTitle)
        }
    }

    private var textSize: AnyCancellable?

    init(_ role: DS.TextRole = .captionEmphasis) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
        symbolConfiguration = DS.symbolConfiguration(role)
        contentTintColor = .secondaryLabelColor
        isHidden = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        textSize = DS.textSizeDidChange.sink { [weak self] in
            self?.symbolConfiguration = DS.symbolConfiguration(role)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
