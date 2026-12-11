//
//  BarControls.swift
//  iGhostVT
//

import SwiftUI

struct BarCircleGlyph: View {
    let systemName: String
    var size: CGFloat = 44

    init(_ systemName: String, size: CGFloat = 44) {
        self.systemName = systemName
        self.size = size
    }

    var body: some View {
        Image(systemName: systemName)
            .font(DS.Font.control)
            .frame(width: size, height: size)
            .contentShape(Circle())
    }
}

struct TabCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(DS.Font.captionEmphasis)
                .foregroundColor(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Tab")
    }
}

struct SidebarToggleButton: View {
    @Binding var showsSidebar: Bool

    var body: some View {
        Button(action: { showsSidebar.toggle() }) {
            Image(systemName: "sidebar.leading")
                .font(DS.Font.control)
                .frame(width: TabStripBar.controlSize, height: TabStripBar.controlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Toggle Sidebar")
    }
}

extension TabManager {
    var tabCountText: String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld Tabs", comment: "Count of open tabs, as a heading"),
            tabs.count,
        )
    }
}

extension Optional where Wrapped == UserInterfaceSizeClass {
    /// Mac Catalyst always uses the regular sidebar layout, even in narrow windows.
    var usesRegularChrome: Bool {
        #if targetEnvironment(macCatalyst)
            true
        #else
            self == .regular
        #endif
    }
}
