import SwiftUI
import UIKit

/// Safari-style floating bottom cluster for compact width. Empty: `+`
/// and settings. With a tab: the title capsule, the same ⋯ menu as the
/// iPad strip, and the tab switcher.
struct BottomBar: View {
    @ObservedObject var tabManager: TabManager
    let onShowSettings: () -> Void
    let onShowSwitcher: () -> Void
    /// Nothing is under the bar — no accessory bar — so it ends 8 pt
    /// above an iPhone's Home indicator, down in the bottom safe area
    /// (`HomeIndicator`), rather than 4 pt above the safe area.
    var endsAboveHomeIndicator = false
    @State private var window: UIWindow?
    @StateObject private var newTabRows = NewTabMenuRows()
    /// How far short of the terminal's right edge the active tab's grid
    /// ends (`BottomEdgeInset.gridTrailing`); zero without a tab.
    @State private var gridTrailing: CGFloat = 0
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GlassBarContainer(spacing: DS.Padding.m) {
            // The two clusters swap as the last tab closes or the first one
            // opens, inside the tab list's animation. Each fades as a whole
            // (`glassMaterializes`): left to the container, the title capsule
            // melted into the `+` and the buttons split into blobs between.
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
            // 16 pt off the screen's left edge, and 16 short of where the
            // grid ends on the right, the end of a rule drawn across the
            // terminal: from the terminal's bare edge the bar stood 4 pt
            // nearer the grid's end on the right than the screen's edge on
            // the left. Ghostty leaves the grid's remainder on the right,
            // whichever way the interface reads.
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

    /// No tab: a new one, and settings.
    @ViewBuilder
    private var emptyCluster: some View {
        NewTabMenu(tabManager: tabManager) {
            Image(systemName: "plus")
                .font(DS.Font.control)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .barGlass(in: Circle())
        }

        Button(action: onShowSettings) {
            Image(systemName: "gearshape")
                .font(DS.Font.control)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .barGlass(in: Circle())
        }
        .accessibilityLabel("Settings")
    }

    /// Before iOS 26 a `Menu` is a `UIButton` that lays its label out
    /// inside the window's safe area and takes the inset on top of the
    /// label's height. The bar ends 13 pt inside the bottom safe area
    /// (`HomeIndicator`): on iOS 17.3 the ⋯ stayed at the safe area's
    /// edge in a menu 57 pt tall, and the title and the switcher, centred
    /// on that height, stood 6.5 pt lower than it. `ignoresSafeArea` on
    /// the label or the menu, a fixed size and other button and menu
    /// styles changed none of it. There the bar lays out the label, and
    /// the menu is only the touch target over it (as `NewTabMenu`'s `+`
    /// is), its size out of the bar's layout — which is also what keeps
    /// iOS 15's menu, that can come back from a re-render taking all the
    /// height it is offered, from growing the bar. iOS 26 lays a menu's
    /// label out with the views around it.
    @ViewBuilder
    private var overflowMenu: some View {
        if #available(iOS 26.0, *) {
            overflowMenu { overflowLabel }
        } else {
            overflowLabel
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

    private var overflowLabel: some View {
        Image(systemName: "ellipsis")
            .font(DS.Font.control)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .barGlass(in: Circle())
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
            Image(systemName: "square.on.square")
                .font(DS.Font.control)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .barGlass(in: Circle())
        }
        .anchorPreference(key: SwitcherButtonBounds.self, value: .bounds) { $0 }
        .accessibilityLabel("Show All Tabs")
        .accessibilityValue(tabCountValue)
    }

    /// The tab count, pinned to the switcher button's corner from outside
    /// the glass container. Anywhere inside it — in the button's label, or
    /// over the button — iOS 26 drew the container's glass on top, and the
    /// badge showed as a blue sliver behind the lens.
    private func countBadge(_ proxy: GeometryProxy, _ anchor: Anchor<CGRect>?) -> some View {
        ZStack(alignment: .topLeading) {
            if let anchor, tabManager.tabs.count > 1 {
                let frame = proxy[anchor]
                Text("\(tabManager.tabs.count)")
                    .font(DS.Font.captionEmphasis)
                    .padding(DS.Padding.xs)
                    .background(Color.accentColor, in: Circle())
                    .foregroundColor(.white)
                    .fixedSize()
                    .frame(width: 0, height: 0, alignment: .topTrailing)
                    .offset(x: frame.maxX + 2, y: frame.minY + 2)
                    // The badge is the button's value, spelled out
                    // below; read as art it is a bare number.
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// What the count badge says, as words — and said whether or not the
    /// badge is showing, since one tab is worth announcing too.
    private var tabCountValue: String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld Tabs", comment: "Count of open tabs, as a heading"),
            tabManager.tabs.count,
        )
    }
}

/// Reports where the tab's grid ends short of its terminal's right edge,
/// as its surface reports its size. Read off the report rather than by
/// observing the terminal, which republishes on every retitle.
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
                    BottomEdgeInset.gridTrailing(
                        widthPixels: $0.widthPixels,
                        columns: $0.columns,
                        cellWidthPixels: $0.cellWidthPixels,
                        scale: displayScale,
                        customConfiguration: tab.customConfiguration,
                    )
                } ?? 0
                if value != trailing {
                    trailing = value
                }
            }
    }
}

/// Where the switcher button is, for the badge drawn outside the glass.
private struct SwitcherButtonBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// The active tab's title, and the way to its neighbours: dragged sideways
/// the label follows the finger inside the capsule with the neighbour's
/// coming in behind it, as Safari's address bar does, and let go past a
/// third of the way (or flicked) it lands on that tab. Dragging left goes
/// to the next tab. It does not wrap — at either end the label only
/// stretches and settles back.
private struct TitleCapsule: View {
    let tabs: [TerminalTab]
    let activeIndex: Int
    let onSwitch: (Int) -> Void

    @State private var dragOffset: CGFloat = 0
    /// Decided by the drag's first movement: a vertical start is not a
    /// swipe and is left alone until the finger lifts.
    @State private var isHorizontal: Bool?

    var body: some View {
        // The active label, unseen, gives the capsule its height; the
        // labels that are drawn ride over it.
        TitleCapsuleLabel(tab: tabs[activeIndex])
            .hidden()
            .overlay(
                GeometryReader { proxy in
                    // A neighbour's label sits one capsule-width away.
                    let pageWidth = max(proxy.size.width, 1)
                    ZStack {
                        // Keyed by tab, not by slot, so a switch moves the
                        // same label from where it is rather than swapping
                        // one in.
                        ForEach(slots, id: \.tab.id) { slot in
                            TitleCapsuleLabel(tab: slot.tab)
                                .offset(x: dragOffset + CGFloat(slot.position) * pageWidth)
                                // The neighbours are scenery until they arrive.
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

    /// The active tab and whichever neighbours it has.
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
                dragOffset = hasNeighbor(toward: translation.width)
                    ? translation.width
                    : rubberBand(translation.width, pageWidth: pageWidth)
            }
            .onEnded { value in
                defer { isHorizontal = nil }
                guard isHorizontal == true else { return }
                let travel = value.translation.width
                let predicted = value.predictedEndTranslation.width
                let commits = hasNeighbor(toward: travel)
                    && (abs(travel) > pageWidth / 3
                        || (abs(predicted) > pageWidth / 2 && predicted.sign == travel.sign))
                guard commits else {
                    withAnimation(DS.Motion.snappy) { dragOffset = 0 }
                    return
                }
                let offset = travel < 0 ? 1 : -1
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                // The arriving label is drawn where the finger left it: the
                // active index moves by one page, the offset back by one, and
                // the spring carries both labels the rest of the way.
                withAnimation(DS.Motion.snappy) {
                    onSwitch(offset)
                    dragOffset = 0
                }
            }
    }

    private func hasNeighbor(toward translation: CGFloat) -> Bool {
        tabs.indices.contains(activeIndex + (translation < 0 ? 1 : -1))
    }

    /// Resistance at an end: the label gives a little and no more.
    private func rubberBand(_ translation: CGFloat, pageWidth: CGFloat) -> CGFloat {
        let limit = pageWidth / 4
        let distance = abs(translation)
        return (limit * distance / (distance + limit)) * (translation < 0 ? -1 : 1)
    }
}

private struct TitleCapsuleLabel: View {
    let tab: TerminalTab

    var body: some View {
        // The title alone: a phone's capsule is narrow, and the process
        // and device beside it left the title a few letters and an
        // ellipsis. The strip, the sidebar and the switcher still show them.
        HStack(spacing: DS.Padding.s) {
            ObservedTabLockBadge(attributes: tab.attributes)
            ObservedTabTitle(tab: tab)
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, DS.Padding.l)
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}
