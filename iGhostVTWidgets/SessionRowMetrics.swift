//
//  SessionRowMetrics.swift
//  iGhostVTWidgets
//

import CoreGraphics

/// Width allocation for one Live Activity session row:
/// `[dot 8pt] [gap 8pt] [title] [gap >= 8pt] [directory]`
///
/// Kept free of SwiftUI so the host test harness can exercise every branch
/// directly.
enum SessionRowMetrics {
    static let dotWidth: CGFloat = 8
    static let gap: CGFloat = Spacing.line
    static let titleShare: CGFloat = 0.65
    static let directoryShare: CGFloat = 0.35
    static let minimumTruncatedDirectoryWidth: CGFloat = 48

    struct Allocation: Equatable {
        /// Width offered to the session title.
        let titleWidth: CGFloat
        /// Width offered to the trailing directory (`0` when absent or hidden).
        let directoryWidth: CGFloat
        /// Whether the directory label is shown on this row.
        let showsDirectory: Bool
    }

    /// Divides `rowWidth` between the session title and an optional trailing
    /// directory.
    ///
    /// - Both fit with at least an 8pt gap: each gets its ideal width.
    /// - One overflows the row while the other stays within its 65% / 35%
    ///   share: the shorter side keeps its full width and the longer side
    ///   takes the rest.
    /// - Both exceed their share: the title takes 65% and the directory 35%.
    /// - Narrow fallback: if the directory would be truncated below 48pt, drop
    ///   it so the title uses the whole row instead of showing a clipped stub;
    ///   a short directory that fits whole (such as `~` or `/`) stays.
    static func allocate(
        rowWidth: CGFloat,
        titleIdealWidth: CGFloat,
        directoryIdealWidth: CGFloat?,
    ) -> Allocation {
        let fullTitleWidth = max(0, rowWidth - dotWidth - gap)

        guard let rawDirIdeal = directoryIdealWidth, rawDirIdeal > 0 else {
            return Allocation(
                titleWidth: fullTitleWidth,
                directoryWidth: 0,
                showsDirectory: false,
            )
        }

        let titleIdeal = max(0, titleIdealWidth)
        let dirIdeal = max(0, rawDirIdeal)
        let available = max(0, rowWidth - dotWidth - gap - gap)

        let titleWidth: CGFloat
        let dirWidth: CGFloat

        if titleIdeal + dirIdeal <= available {
            titleWidth = titleIdeal
            dirWidth = dirIdeal
        } else {
            let titleCap = available * titleShare
            let dirCap = available * directoryShare
            if dirIdeal <= dirCap {
                dirWidth = dirIdeal
                titleWidth = available - dirIdeal
            } else if titleIdeal <= titleCap {
                titleWidth = titleIdeal
                dirWidth = available - titleIdeal
            } else {
                titleWidth = titleCap
                dirWidth = dirCap
            }
        }

        if dirWidth < dirIdeal, dirWidth < minimumTruncatedDirectoryWidth {
            return Allocation(
                titleWidth: fullTitleWidth,
                directoryWidth: 0,
                showsDirectory: false,
            )
        }

        return Allocation(
            titleWidth: titleWidth,
            directoryWidth: dirWidth,
            showsDirectory: true,
        )
    }
}
