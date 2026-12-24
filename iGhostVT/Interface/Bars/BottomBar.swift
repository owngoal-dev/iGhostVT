import SwiftUI
import UIKit

/// Floating bottom bar for compact width.
struct BottomBar: View {
    @ObservedObject var tabManager: TabManager
    let onShowSettings: () -> Void
    let onShowSwitcher: () -> Void
    /// True when no accessory bar sits underneath, so the bar settles 8 pt above the Home indicator.
    var endsAboveHomeIndicator = false
    @State private var window: UIWindow?
    @StateObject private var newTabRows = NewTabMenuRows()
    @State private var gridTrailing: CGFloat = 0
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GlassBarContainer(spacing: DS.Padding.m) {
            // Materialize each cluster whole so Liquid Glass fades instead of morphing across swaps.
            HStack(spacing: DS.Padding.m) {
                if let activeIndex = tabManager.tabs.firstIndex(where: { $0.id == tabManager.activeTabID }) {
                    Group {
                        TitleCapsule(
                            tabs: tabManager.tabs,
                            activeIndex: activeIndex,
                            onSwitch: { offset in
                                tabManager.activateAdjacentTab(offset: offset)
                            },
                        )
                        overflowMenu
                        switcherButton
                    }
                    .glassMaterializes()
                    .transition(.opacity)
                } else {
                    emptyCluster
                        .glassMaterializes()
                        .transition(.opacity)
                }
            }
            // Match Ghostty's grid remainder, which always falls on the physical right regardless of layout direction.
            .padding(.leading, DS.Padding.l + (layoutDirection == .rightToLeft ? gridTrailing : 0))
            .padding(.trailing, DS.Padding.l + (layoutDirection == .rightToLeft ? 0 : gridTrailing))
            .padding(.top, DS.Padding.s)
            .bottomScreenMargin(
                DS.Padding.xs,
                minimum: DS.Padding.l,
                aboveHomeIndicator: endsAboveHomeIndicator ? DS.Padding.s : nil,
            )
        }
        .overlayPreferenceValue(SwitcherButtonBounds.self) { anchor in
            GeometryReader { proxy in countBadge(proxy, anchor) }
        }
        .buttonStyle(.borderless)
        .foregroundColor(.primary)
        .background(WindowReader(window: $window))
        .background {
            if let tab = tabManager.activeTab {
                GridTrailingReader(tab: tab, trailing: $gridTrailing)
                    .id(tab.id)
            }
        }
        .onChange(of: tabManager.activeTab == nil) { noTab in
            if noTab { gridTrailing = 0 }
        }
    }

    @ViewBuilder
    private var emptyCluster: some View {
        NewTabMenu(tabManager: tabManager) {
            BarCircleGlyph("plus").barGlass(in: Circle())
        }

        Button(action: onShowSettings) {
            BarCircleGlyph("gearshape").barGlass(in: Circle())
        }
        .accessibilityLabel("Settings")
    }

    /// Before iOS 26, `Menu` (`UIButton`) insets its label inside the safe area and grows the bar;
    /// draw the label ourselves and overlay a clear hit target.
    @ViewBuilder
    private var overflowMenu: some View {
        let label = BarCircleGlyph("ellipsis").barGlass(in: Circle())
        if #available(iOS 26.0, *) {
            overflowMenu { label }
        } else {
            label
                .accessibilityHidden(true)
                .overlay(alignment: .bottom) {
                    overflowMenu {
                        Color.clear
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                }
        }
    }

    private func overflowMenu(@ViewBuilder label: () -> some View) -> some View {
        Menu {
            TabOverflowMenuContent(tabManager: tabManager, window: window, newTabRows: newTabRows)
        } label: {
            label()
        }
        .takesNewTabRows(newTabRows, from: tabManager)
        .accessibilityLabel("Tab Menu")
    }

    private var switcherButton: some View {
        Button(action: onShowSwitcher) {
            BarCircleGlyph("square.on.square").barGlass(in: Circle())
        }
        .anchorPreference(key: SwitcherButtonBounds.self, value: .bounds) { $0 }
        .accessibilityLabel("Show All Tabs")
        .accessibilityValue(tabManager.tabCountText)
    }

    /// Drawn outside `GlassBarContainer` so iOS 26 glass doesn't render over the badge.
    private func countBadge(_ proxy: GeometryProxy, _ anchor: Anchor<CGRect>?) -> some View {
        ZStack(alignment: .topLeading) {
            if let anchor, tabManager.tabs.count > 1 {
                let frame = proxy[anchor]
                // The anchor's frame is measured from the left, the offset from the leading edge.
                let trailing = layoutDirection == .rightToLeft ? proxy.size.width - frame.minX : frame.maxX
                Text("\(tabManager.tabs.count)")
                    .font(DS.Font.captionEmphasis)
                    .padding(DS.Padding.xs)
                    .background(Color.accentColor, in: Circle())
                    .foregroundColor(.white)
                    .fixedSize()
                    .frame(width: 0, height: 0, alignment: .topTrailing)
                    .offset(x: trailing + 2, y: frame.minY + 2)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// Reads `$surfaceSize` directly rather than observing the terminal to avoid re-renders on retitle.
private struct GridTrailingReader: View {
    let tab: TerminalTab
    @Binding var trailing: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onReceive(tab.terminal.$surfaceSize) { size in
                let value = size.map {
                    PaneLayout.gridTrailing(
                        widthPixels: $0.widthPixels,
                        columns: $0.columns,
                        cellWidthPixels: $0.cellWidthPixels,
                        scale: displayScale,
                        overridesColumnPadding: GhosttyAppConfiguration.overridesColumnPadding(in: tab.customConfiguration),
                    )
                } ?? 0
                if value != trailing {
                    trailing = value
                }
            }
    }
}

private struct SwitcherButtonBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct TitleCapsule: View {
    let tabs: [TerminalTab]
    let activeIndex: Int
    let onSwitch: (Int) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isHorizontal: Bool?
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        // Hidden active label sizes the capsule height while visible labels slide in the overlay.
        TitleCapsuleLabel(tab: tabs[activeIndex])
            .hidden()
            .overlay(
                GeometryReader { proxy in
                    let pageWidth = max(proxy.size.width, 1)
                    ZStack {
                        // Keyed by tab id so a switch slides the arriving label smoothly from its drag offset.
                        ForEach(slots, id: \.tab.id) { slot in
                            TitleCapsuleLabel(tab: slot.tab)
                                .offset(x: dragOffset + CGFloat(slot.position) * pageWidth)
                                .accessibilityHidden(slot.position != 0)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .contentShape(Capsule())
                    .highPriorityGesture(swipe(pageWidth: pageWidth))
                },
            )
            .clipShape(Capsule())
            .barGlass(in: Capsule())
    }

    private struct Slot {
        let tab: TerminalTab
        let position: Int
    }

    private var slots: [Slot] {
        (-1 ... 1).compactMap { position in
            let index = activeIndex + position
            return tabs.indices.contains(index) ? Slot(tab: tabs[index], position: position) : nil
        }
    }

    private func swipe(pageWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let translation = value.translation
                if isHorizontal == nil {
                    isHorizontal = abs(translation.width) > abs(translation.height)
                }
                guard isHorizontal == true else { return }
                let travel = layoutDirection.leadingToTrailing(translation.width)
                dragOffset = hasNeighbor(toward: travel) ? travel : rubberBand(travel, pageWidth: pageWidth)
            }
            .onEnded { value in
                defer { isHorizontal = nil }
                guard isHorizontal == true else { return }
                let travel = layoutDirection.leadingToTrailing(value.translation.width)
                let predicted = layoutDirection.leadingToTrailing(value.predictedEndTranslation.width)
                let commits = hasNeighbor(toward: travel)
                    && (abs(travel) > pageWidth / 3
                        || (abs(predicted) > pageWidth / 2 && predicted.sign == travel.sign))
                guard commits else {
                    withAnimation(DS.Motion.snappy) { dragOffset = 0 }
                    return
                }
                let offset = travel < 0 ? 1 : -1
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(DS.Motion.snappy) {
                    onSwitch(offset)
                    dragOffset = 0
                }
            }
    }

    private func hasNeighbor(toward translation: CGFloat) -> Bool {
        tabs.indices.contains(activeIndex + (translation < 0 ? 1 : -1))
    }

    private func rubberBand(_ translation: CGFloat, pageWidth: CGFloat) -> CGFloat {
        let limit = pageWidth / 4
        let distance = abs(translation)
        return (limit * distance / (distance + limit)) * (translation < 0 ? -1 : 1)
    }
}

private struct TitleCapsuleLabel: View {
    let tab: TerminalTab

    var body: some View {
        HStack(spacing: DS.Padding.s) {
            ObservedTabLockBadge(attributes: tab.attributes)
            ObservedTabTitle(tab: tab)
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, DS.Padding.l)
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}
