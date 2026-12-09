//
//  LockScreenView.swift
//  iGhostVTWidgets
//

import SwiftUI
import WidgetKit

/// The lock screen card: one header line — the ghost, the name, and the
/// counts in a single phrase — and a row per session saying what it is
/// running and where. A card that only counted spent its height on a big
/// number and a status bar that, with one session, was always full.
///
/// Rendered on the lock screen only; the island has its own trimmed rendition.
@available(iOS 16.2, *)
struct LockScreenView: View {
    @Environment(\.colorScheme) private var colorScheme

    let state: TerminalSessionAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.line) {
            SummaryHeader(state: state, glyphSize: 22)
            if let remote = state.remoteAccess {
                RemoteAccessLine(remote: remote)
            }
            SessionRows(state: state, limit: Self.rowLimit)
        }
        .padding(Spacing.card)
        .fontDesign(.rounded)
        .animation(.easeInOut(duration: 0.35), value: state)
        .activityBackgroundTint(colorScheme == .dark ? .black : .white)
        .activitySystemActionForegroundColor(Palette.accent)
    }

    /// The lock screen's card keeps to about the height the old one had.
    private static let rowLimit = 3
}

/// The ghost, the name, and the counts phrase trailing in the dim style.
@available(iOS 16.2, *)
struct SummaryHeader: View {
    let state: TerminalSessionAttributes.ContentState
    let glyphSize: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.line) {
            Image("GhostGlyph")
                .resizable()
                .scaledToFit()
                .frame(width: glyphSize, height: glyphSize)
                .accessibilityHidden(true)
            Text(verbatim: AppName.text)
                .font(.subheadline.weight(.bold))
            Spacer(minLength: Spacing.line)
            if let summary = state.summaryLine {
                Text(summary)
                    .font(.subheadline)
                    .opacity(0.6)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Remote access is on: what this device is called to the others, and who
/// is connected — the reason the activity is up with no session at all.
@available(iOS 16.2, *)
struct RemoteAccessLine: View {
    let remote: TerminalSessionAttributes.RemoteAccess

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.line) {
            Image(systemName: remote.isPairing ? "qrcode" : "network")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 8 + Spacing.line - 4, alignment: .leading)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: Spacing.line)
            Text(detail)
                .font(.footnote)
                .opacity(0.6)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        remote.isPairing
            ? String(localized: "Pairing a device", comment: "Live Activity: a pairing window is open")
            : String(localized: "Remote access on", comment: "Live Activity: other devices can open terminals here")
    }

    private var detail: String {
        if remote.connectedCount > 0 {
            return String(
                localized: "\(remote.connectedCount) connected",
                comment: "Live Activity: paired devices connected right now",
            )
        }
        return remote.hostName
    }
}

/// One line per listed session — its status dot, the program in front, and
/// the directory — then how many more there are past the last row.
@available(iOS 16.2, *)
struct SessionRows: View {
    let state: TerminalSessionAttributes.ContentState
    let limit: Int

    var body: some View {
        let shown = Array(state.sessions.prefix(limit))
        let hidden = state.totalCount - shown.count
        VStack(alignment: .leading, spacing: Spacing.row) {
            ForEach(shown) { session in
                SessionRow(session: session)
            }
            if hidden > 0 {
                Text("+\(hidden) more")
                    .font(.footnote)
                    .opacity(0.5)
                    .padding(.leading, SessionRow.dotColumn)
            }
        }
    }
}

@available(iOS 16.2, *)
private struct SessionRow: View {
    let session: TerminalSessionAttributes.Session

    /// The dot and its gap, so the "more" line can start where names do.
    static let dotColumn: CGFloat = SessionRowMetrics.dotWidth + SessionRowMetrics.gap

    var body: some View {
        SessionRowLayout {
            Circle()
                .fill(session.status.color)
                .frame(width: SessionRowMetrics.dotWidth, height: SessionRowMetrics.dotWidth)
                .accessibilityHidden(true)
            // Every name at one weight: a bold one read as a heading, not
            // as the tab in front.
            Text(verbatim: session.name)
                .font(.subheadline)
                .lineLimit(1)
            if !session.directoryName.isEmpty {
                CollapsibleDirectorySlot {
                    Text(verbatim: session.directoryName)
                        .font(.footnote.monospaced())
                        .opacity(0.5)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(session.isActive ? .isSelected : [])
    }
}

/// Single-pass elastic 65% / 35% row layout backed by `SessionRowMetrics`:
/// keeps an 8pt minimum gap between title and directory, right-aligns the
/// directory, preserves `firstTextBaseline` alignment, and hides an
/// overflowing directory narrower than 48pt.
@available(iOS 16.2, *)
private struct SessionRowLayout: Layout {
    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) -> CGSize {
        guard subviews.count >= 2 else {
            return .zero
        }
        let dot = subviews[0]
        let title = subviews[1]
        let directory = subviews.count > 2 ? subviews[2] : nil

        let titleIdeal = title.sizeThatFits(.unspecified).width
        let directoryIdeal = directory?.sizeThatFits(.unspecified).width

        guard let proposedWidth = proposal.width, proposedWidth.isFinite else {
            let dotDims = dot.dimensions(in: .unspecified)
            let titleDims = title.dimensions(in: .unspecified)
            let dirDims = directory?.dimensions(in: .unspecified)
            let idealWidth = SessionRowMetrics.dotWidth + SessionRowMetrics.gap + titleIdeal
                + (directoryIdeal.map { SessionRowMetrics.gap + $0 } ?? 0)
            let height = rowHeight(dot: dotDims, title: titleDims, directory: dirDims)
            return CGSize(width: idealWidth, height: height)
        }

        let allocation = SessionRowMetrics.allocate(
            rowWidth: proposedWidth,
            titleIdealWidth: titleIdeal,
            directoryIdealWidth: directoryIdeal,
        )
        let titleProposal = proposalForText(allocated: allocation.titleWidth, ideal: titleIdeal)
        let dirProposal: ProposedViewSize? = if let directoryIdeal, allocation.showsDirectory {
            proposalForText(allocated: allocation.directoryWidth, ideal: directoryIdeal)
        } else {
            nil
        }

        let dotDims = dot.dimensions(in: .unspecified)
        let titleDims = title.dimensions(in: titleProposal)
        let dirDims = dirProposal.flatMap { directory?.dimensions(in: $0) }
        let height = rowHeight(dot: dotDims, title: titleDims, directory: dirDims)
        return CGSize(width: proposedWidth, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) {
        guard subviews.count >= 2 else {
            return
        }
        let dot = subviews[0]
        let title = subviews[1]
        let directory = subviews.count > 2 ? subviews[2] : nil

        let titleIdeal = title.sizeThatFits(.unspecified).width
        let directoryIdeal = directory?.sizeThatFits(.unspecified).width
        let allocation = SessionRowMetrics.allocate(
            rowWidth: bounds.width,
            titleIdealWidth: titleIdeal,
            directoryIdealWidth: directoryIdeal,
        )

        let titleProposal = proposalForText(allocated: allocation.titleWidth, ideal: titleIdeal)
        let dirProposal: ProposedViewSize? = if let directoryIdeal, allocation.showsDirectory {
            proposalForText(allocated: allocation.directoryWidth, ideal: directoryIdeal)
        } else {
            nil
        }

        let dotDims = dot.dimensions(in: .unspecified)
        let titleDims = title.dimensions(in: titleProposal)
        let dirDims = dirProposal.flatMap { directory?.dimensions(in: $0) }

        let baseline = maxBaseline(dot: dotDims, title: titleDims, directory: dirDims)

        dot.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + baseline - dotDims[.firstTextBaseline]),
            anchor: .topLeading,
            proposal: .unspecified,
        )
        title.place(
            at: CGPoint(
                x: bounds.minX + SessionRowMetrics.dotWidth + SessionRowMetrics.gap,
                y: bounds.minY + baseline - titleDims[.firstTextBaseline],
            ),
            anchor: .topLeading,
            proposal: titleProposal,
        )
        if let directory {
            if let dirProposal, let dirDims {
                directory.place(
                    at: CGPoint(x: bounds.maxX, y: bounds.minY + baseline - dirDims[.firstTextBaseline]),
                    anchor: .topTrailing,
                    proposal: dirProposal,
                )
            } else {
                directory.place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
            }
        }
    }

    func explicitAlignment(
        of guide: VerticalAlignment,
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) -> CGFloat? {
        guard guide == .firstTextBaseline || guide == .lastTextBaseline, subviews.count >= 2 else {
            return nil
        }
        let dot = subviews[0]
        let title = subviews[1]
        let directory = subviews.count > 2 ? subviews[2] : nil

        let titleIdeal = title.sizeThatFits(.unspecified).width
        let directoryIdeal = directory?.sizeThatFits(.unspecified).width
        let allocation = SessionRowMetrics.allocate(
            rowWidth: bounds.width,
            titleIdealWidth: titleIdeal,
            directoryIdealWidth: directoryIdeal,
        )
        let titleProposal = proposalForText(allocated: allocation.titleWidth, ideal: titleIdeal)
        let dirProposal: ProposedViewSize? = if let directoryIdeal, allocation.showsDirectory {
            proposalForText(allocated: allocation.directoryWidth, ideal: directoryIdeal)
        } else {
            nil
        }
        let dotDims = dot.dimensions(in: .unspecified)
        let titleDims = title.dimensions(in: titleProposal)
        let dirDims = dirProposal.flatMap { directory?.dimensions(in: $0) }
        return bounds.minY + maxBaseline(dot: dotDims, title: titleDims, directory: dirDims)
    }

    private func proposalForText(allocated: CGFloat, ideal: CGFloat) -> ProposedViewSize {
        if allocated >= ideal {
            return .unspecified
        }
        return ProposedViewSize(width: max(0, allocated), height: nil)
    }

    private func maxBaseline(
        dot: ViewDimensions,
        title: ViewDimensions,
        directory: ViewDimensions?,
    ) -> CGFloat {
        max(
            dot[.firstTextBaseline],
            max(title[.firstTextBaseline], directory?[.firstTextBaseline] ?? 0),
        )
    }

    private func rowHeight(
        dot: ViewDimensions,
        title: ViewDimensions,
        directory: ViewDimensions?,
    ) -> CGFloat {
        let ascent = maxBaseline(dot: dot, title: title, directory: directory)
        let dotDescent = dot.height - dot[.firstTextBaseline]
        let titleDescent = title.height - title[.firstTextBaseline]
        let dirDescent = directory.map { $0.height - $0[.firstTextBaseline] } ?? 0
        return ascent + max(dotDescent, max(titleDescent, dirDescent))
    }
}

/// Clips a trailing directory label to zero size when `SessionRowLayout`
/// hides it at narrow widths. A bare `Text` proposed `.zero` still draws its
/// ellipsis outside the zero frame, so the slot collapses its layout box to
/// `.zero` and clips to it.
@available(iOS 16.2, *)
private struct CollapsibleDirectorySlot<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        CollapsibleSlotLayout {
            content
        }
        .clipped()
    }
}

@available(iOS 16.2, *)
private struct CollapsibleSlotLayout: Layout {
    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) -> CGSize {
        guard let child = subviews.first else {
            return .zero
        }
        if proposal.width == 0, proposal.height == 0 {
            return .zero
        }
        return child.sizeThatFits(proposal)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) {
        guard let child = subviews.first else {
            return
        }
        if bounds.width <= 0 || bounds.height <= 0 {
            child.place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
            return
        }
        child.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
    }

    func explicitAlignment(
        of guide: VerticalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) -> CGFloat? {
        guard let child = subviews.first, bounds.width > 0, bounds.height > 0 else {
            return nil
        }
        let dims = child.dimensions(in: proposal)
        return bounds.minY + dims[guide]
    }
}

@available(iOS 16.2, *)
extension TerminalSessionAttributes.Session {
    /// Whatever the shell titled itself first, as the tab's own title
    /// reads (`TerminalTab.displayTitle`), then the program in front — the
    /// daemon's short name, which for some programs is only a version
    /// number — then the configured shell, then the session's number.
    var name: String {
        if !title.isEmpty {
            return title
        }
        if let process, !process.isEmpty {
            return process
        }
        if !shell.isEmpty {
            return shell
        }
        if let number {
            return String(localized: "Session \(number)", comment: "A session the widget has no other name for")
        }
        return "—"
    }

    /// The directory's last component, as the tab's subtitle shows it
    /// (`TerminalDirectory.name`): `~`, `/` and `@jb` stay whole.
    var directoryName: String {
        let trimmed = directory.hasSuffix("/") && directory.count > 1 ? String(directory.dropLast()) : directory
        guard let slash = trimmed.lastIndex(of: "/"), slash != trimmed.index(before: trimmed.endIndex) else {
            return trimmed
        }
        return String(trimmed[trimmed.index(after: slash)...])
    }
}

@available(iOS 16.2, *)
extension TerminalSessionAttributes.Session.Status {
    var color: Color {
        switch self {
        case .live: Palette.accent
        case .starting: Palette.starting
        case .failed: Palette.failed
        }
    }
}

/// What the card and the island derive from the payload. The counts
/// describe the listed sessions — the payload carries no status for
/// overflowed or detached ones.
@available(iOS 16.2, *)
extension TerminalSessionAttributes.ContentState {
    var liveCount: Int {
        sessions.filter { $0.status == .live }.count
    }

    var startingCount: Int {
        sessions.filter { $0.status == .starting }.count
    }

    var failedCount: Int {
        sessions.filter { $0.status == .failed }.count
    }

    /// "5 live · 1 starting · 1 detached", skipping empty groups; nil when
    /// there is nothing at all.
    var summaryLine: String? {
        var parts: [String] = []
        if liveCount > 0 {
            parts.append(String(localized: "\(liveCount) live", comment: "Sessions with a running shell"))
        }
        if startingCount > 0 {
            parts.append(String(localized: "\(startingCount) starting", comment: "Sessions still spawning"))
        }
        if failedCount > 0 {
            parts.append(String(localized: "\(failedCount) failed", comment: "Sessions whose transport gave up"))
        }
        if detachedCount > 0 {
            parts.append(String(
                localized: "\(detachedCount) detached",
                comment: "Sessions running with no tab attached",
            ))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Previews

#if DEBUG

    @available(iOS 16.2, *)
    extension TerminalSessionAttributes {
        static let preview = TerminalSessionAttributes()
    }

    @available(iOS 16.2, *)
    extension TerminalSessionAttributes.ContentState {
        /// The common case: a couple of tabs, one frontmost.
        static let typical = TerminalSessionAttributes.ContentState(
            sessions: [
                .init(
                    id: "a",
                    title: "make deb",
                    directory: "~/Documents/GitHub/iGhostVT",
                    shell: "zsh",
                    process: "make",
                    number: 1,
                    status: .live,
                    isActive: true,
                ),
                .init(
                    id: "b",
                    title: "",
                    directory: "~",
                    shell: "fish",
                    process: "fish",
                    number: 2,
                    status: .live,
                    isActive: false,
                ),
            ],
            overflowCount: 0,
            detachedCount: 0,
        )

        /// `typical`, a moment later — the same two sessions, a third one
        /// opening and one failed, more of them past the row cap. The overlap
        /// lets the canvas demonstrate the transition: the counts roll and
        /// the rows reorder.
        static let crowded = TerminalSessionAttributes.ContentState(
            sessions: [
                .init(
                    id: "a",
                    title: "make deb",
                    directory: "~/Documents/GitHub/iGhostVT",
                    shell: "zsh",
                    process: "make",
                    number: 1,
                    status: .live,
                    isActive: false,
                ),
                .init(
                    id: "b",
                    title: "",
                    directory: "~",
                    shell: "fish",
                    process: "fish",
                    number: 2,
                    status: .failed,
                    isActive: false,
                ),
                .init(
                    id: "c",
                    title: "ssh build-host",
                    directory: "",
                    shell: "zsh",
                    process: "ssh",
                    number: 3,
                    status: .starting,
                    isActive: true,
                ),
            ],
            overflowCount: 2,
            detachedCount: 1,
        )
    }

    /// Same iOS 17.0 scope as the island previews — see
    /// TerminalSessionActivityWidget.swift.
    @available(iOS 17.0, *)
    private enum LockScreenPreviews {
        #Preview("Lock Screen", as: .content, using: TerminalSessionAttributes.preview) {
            TerminalSessionActivityWidget()
        } contentStates: {
            TerminalSessionAttributes.ContentState.typical
            TerminalSessionAttributes.ContentState.crowded
        }
    }

#endif
