//
//  TabDrop.swift
//  iGhostVT
//

import Foundation

/// What a dragged tab does to the tab list it is let go on.
enum TabDrop: Equatable {
    /// The list's own tab: it took each slot it passed over, and stays in the last.
    case reorder
    /// Another window's tab: it moves over.
    case join
    /// A tab that closed since it was lifted, or that another window has nothing to attach to.
    case refuse

    /// `source`: the window the tab is open in, nil once it closed.
    init(from source: AnyObject?, to destination: AnyObject, canChangeWindows: Bool) {
        if source === destination {
            self = .reorder
        } else if source != nil, canChangeWindows {
            self = .join
        } else {
            self = .refuse
        }
    }

    /// Where a joining tab goes in: the slot of the tab it was let go on, or last.
    static func slot<ID: Equatable>(of neighbor: ID?, in tabs: [ID]) -> Int {
        neighbor.flatMap { tabs.firstIndex(of: $0) } ?? tabs.count
    }
}
