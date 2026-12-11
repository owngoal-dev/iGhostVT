//
//  LockScreenView.swift
//  iGhostVTWidgets
//

import SwiftUI
import WidgetKit

/// Lock Screen Live Activity card: summary header, optional remote-access row, and up to 3 session rows.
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

    private static let rowLimit = 3
}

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

/// Single-pass elastic 65% / 35% row layout backed by `SessionRowMetrics`.
@available(iOS 16.2, *)
private struct SessionRowLayout: Layout {
    private struct Measurement {
        let dot: ViewDimensions
        let title: ViewDimensions
        let directory: ViewDimensions?
        let titleProposal: ProposedViewSize
        let directoryProposal: ProposedViewSize?

        var baseline: CGFloat {
            max(dot[.firstTextBaseline], max(title[.firstTextBaseline], directory?[.firstTextBaseline] ?? 0))
        }

        var height: CGFloat {
            let dotDescent = dot.height - dot[.firstTextBaseline]
            let titleDescent = title.height - title[.firstTextBaseline]
            let dirDescent = directory.map { $0.height - $0[.firstTextBaseline] } ?? 0
            return baseline + max(dotDescent, max(titleDescent, dirDescent))
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) -> CGSize {
        guard subviews.count >= 2 else { return .zero }
        guard let proposedWidth = proposal.width, proposedWidth.isFinite else {
            let directory = subviews.count > 2 ? subviews[2] : nil
            let titleIdeal = subviews[1].sizeThatFits(.unspecified).width
            let directoryIdeal = directory?.sizeThatFits(.unspecified).width
            let measurement = Measurement(
                dot: subviews[0].dimensions(in: .unspecified),
                title: subviews[1].dimensions(in: .unspecified),
                directory: directory?.dimensions(in: .unspecified),
                titleProposal: .unspecified,
                directoryProposal: directory != nil ? .unspecified : nil,
            )
            let idealWidth = SessionRowMetrics.dotWidth + SessionRowMetrics.gap + titleIdeal
                + (directoryIdeal.map { SessionRowMetrics.gap + $0 } ?? 0)
            return CGSize(width: idealWidth, height: measurement.height)
        }
        guard let measurement = measure(width: proposedWidth, subviews: subviews) else { return .zero }
        return CGSize(width: proposedWidth, height: measurement.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) {
        guard let measurement = measure(width: bounds.width, subviews: subviews) else { return }
        let baseline = measurement.baseline
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + baseline - measurement.dot[.firstTextBaseline]),
            anchor: .topLeading,
            proposal: .unspecified,
        )
        subviews[1].place(
            at: CGPoint(
                x: bounds.minX + SessionRowMetrics.dotWidth + SessionRowMetrics.gap,
                y: bounds.minY + baseline - measurement.title[.firstTextBaseline],
            ),
            anchor: .topLeading,
            proposal: measurement.titleProposal,
        )
        if subviews.count > 2 {
            let directory = subviews[2]
            if let dirProposal = measurement.directoryProposal, let dirDims = measurement.directory {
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
        guard guide == .firstTextBaseline || guide == .lastTextBaseline,
              let measurement = measure(width: bounds.width, subviews: subviews)
        else { return nil }
        return bounds.minY + measurement.baseline
    }

    private func measure(width: CGFloat, subviews: Subviews) -> Measurement? {
        guard subviews.count >= 2 else { return nil }
        let dot = subviews[0]
        let title = subviews[1]
        let directory = subviews.count > 2 ? subviews[2] : nil

        let titleIdeal = title.sizeThatFits(.unspecified).width
        let directoryIdeal = directory?.sizeThatFits(.unspecified).width
        let allocation = SessionRowMetrics.allocate(
            rowWidth: width,
            titleIdealWidth: titleIdeal,
            directoryIdealWidth: directoryIdeal,
        )
        let titleProposal = proposalForText(allocated: allocation.titleWidth, ideal: titleIdeal)
        let dirProposal: ProposedViewSize? = if let directoryIdeal, allocation.showsDirectory {
            proposalForText(allocated: allocation.directoryWidth, ideal: directoryIdeal)
        } else {
            nil
        }
        return Measurement(
            dot: dot.dimensions(in: .unspecified),
            title: title.dimensions(in: titleProposal),
            directory: dirProposal.flatMap { directory?.dimensions(in: $0) },
            titleProposal: titleProposal,
            directoryProposal: dirProposal,
        )
    }

    private func proposalForText(allocated: CGFloat, ideal: CGFloat) -> ProposedViewSize {
        allocated >= ideal ? .unspecified : ProposedViewSize(width: max(0, allocated), height: nil)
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

@available(iOS 16.2, *)
extension TerminalSessionAttributes.ContentState {
    /// "5 live · 1 starting · 1 detached", skipping empty groups; nil when empty.
    var summaryLine: String? {
        let liveCount = sessions.filter { $0.status == .live }.count
        let startingCount = sessions.filter { $0.status == .starting }.count
        let failedCount = sessions.filter { $0.status == .failed }.count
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
