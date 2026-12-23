//
//  TabLabels.swift
//  iGhostVT
//

import SwiftUI

// Leaf views observing live tab state so parent views hosting `.contextMenu` hold `TerminalTab`
// without observing it (retitles would otherwise rebuild an open UIKit menu).

struct ObservedTabTitle: View {
    @ObservedObject var tab: TerminalTab
    var font: DS.Font = .labelEmphasis

    var body: some View {
        Text(TitleGlyphs.asText(tab.displayTitle))
            .font(font)
            .lineLimit(1)
            .truncationMode(.tail)
            .retitleTransition()
            .animation(tab.animatesRetitle ? DS.Motion.smooth : nil, value: tab.displayTitle)
            .accessibilityValue(tab.isRemote ? (tab.remoteHostName ?? String(localized: "Remote")) : "")
    }
}

struct ObservedTabSubtitle: View {
    @ObservedObject var tab: TerminalTab
    var showsDevice = true

    private var text: String {
        showsDevice ? tab.secondaryTitle : tab.directoryName
    }

    var body: some View {
        Text(text)
            .font(DS.Font.caption)
            .foregroundColor(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .retitleTransition()
            .animation(tab.animatesRetitle ? DS.Motion.smooth : nil, value: text)
    }
}

struct TabLockBadge: View {
    let lock: TabLock
    var font: DS.Font = .captionEmphasis

    var body: some View {
        Image(systemName: "lock.fill")
            .font(font)
            .foregroundColor(.secondary)
            .accessibilityLabel(lock.badgeTitle)
    }
}

struct ObservedTabLockBadge: View {
    @ObservedObject var attributes: TabAttributes

    var body: some View {
        if let lock = attributes.lock {
            TabLockBadge(lock: lock)
        }
    }
}

private extension View {
    @ViewBuilder
    func retitleTransition() -> some View {
        if #available(iOS 16.0, *) {
            contentTransition(.opacity)
        } else {
            self
        }
    }
}
