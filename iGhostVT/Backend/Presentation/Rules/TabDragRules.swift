//
//  TabDragRules.swift
//  iGhostVT
//

import Foundation

/// The arithmetic of carrying a tab chip along its strip or out of it, and of the phone's title swipe.
///
/// Distances along a strip run in reading order, or downwards in a column: the caller mirrors for right-to-left.
enum TabDragRules {
    static let pickUpDelay: TimeInterval = 0.3
    /// A touch that travels further than this before `pickUpDelay` scrolls the strip instead.
    static let pickUpSlop: CGFloat = 10
    /// A picked-up chip let go within this distance was never dragged.
    static let dragStart: CGFloat = 6
    static let detachDistance: CGFloat = 40

    enum Outcome: Equatable {
        case stay
        case reorder(Int)
        case newWindow
        case joinWindow
    }

    /// An even share of `available`, which includes the gaps between chips; or `minimum`, and the strip scrolls.
    /// Rounded down to 1/64 pt so chips that fit never overflow the scroller by a subpixel.
    static func chipLength(available: CGFloat, count: Int, spacing: CGFloat, minimum: CGFloat) -> CGFloat {
        let count = CGFloat(max(count, 1))
        let share = (available - spacing * (count - 1)) / count
        guard share >= minimum else { return minimum }
        return (share * 64).rounded(.down) / 64
    }

    /// The slot nearest to a chip carried `offset` away from its own. `step` is one chip and one gap.
    static func targetIndex(from index: Int, offset: CGFloat, step: CGFloat, count: Int) -> Int {
        guard step > 0, count > 0 else { return index }
        // Clamped before the conversion, which traps on a number past `Int`.
        let slots = min(max(offset / step, -CGFloat(count)), CGFloat(count))
        return min(max(index + Int(slots.rounded()), 0), count - 1)
    }

    /// The slot the chip at `index` shows in while the one from `source` is over `target`: those between make room.
    static func slot(of index: Int, whileCarrying source: Int, over target: Int) -> Int {
        if index == source {
            target
        } else if source < index, index <= target {
            index - 1
        } else if target <= index, index < source {
            index + 1
        } else {
            index
        }
    }

    /// What letting go does. `crossDistance` is how far the chip was pulled across the strip, either way.
    static func outcome(
        target: Int,
        from index: Int,
        crossDistance: CGFloat,
        isOverOtherWindow: Bool,
        canMove: Bool,
    ) -> Outcome {
        if isOverOtherWindow {
            return .joinWindow
        }
        if abs(crossDistance) > detachDistance, canMove {
            return .newWindow
        }
        return target == index ? .stay : .reorder(target)
    }

    /// How fast a strip `length` long scrolls, in points a second, under a chip held at `position` in it.
    static func autoscrollSpeed(at position: CGFloat, length: CGFloat) -> CGFloat {
        let zone = min(44, length / 4)
        guard zone > 0 else { return 0 }
        let depth = if position < zone {
            position - zone
        } else if position > length - zone {
            position - (length - zone)
        } else {
            CGFloat(0)
        }
        return min(max(depth / zone, -1), 1) * 600
    }

    // MARK: - The phone's title swipe

    /// The title follows the finger; with no tab that way it gives a little and then holds, short of a quarter of
    /// its width.
    static func titleOffset(translation: CGFloat, width: CGFloat, hasNeighbor: Bool) -> CGFloat {
        guard !hasNeighbor, translation != 0 else { return translation }
        let limit = width / 4
        let distance = abs(translation)
        return limit * distance / (distance + limit) * (translation < 0 ? -1 : 1)
    }

    /// `predicted` is where the finger's speed would carry the translation.
    static func commitsTitleSwipe(
        translation: CGFloat,
        predicted: CGFloat,
        width: CGFloat,
        hasNeighbor: Bool,
    ) -> Bool {
        guard hasNeighbor else { return false }
        return abs(translation) > width / 3
            || (abs(predicted) > width / 2 && predicted.sign == translation.sign)
    }
}

/// What fits in the Duo's side strip. Its column is short on a phone, and shorter still over a keyboard.
enum SideStripRules {
    struct Plan: Equatable {
        /// Of the sidebar button and +, how many stay, from the top.
        var leadingButtons: Int
        /// Nil when not one whole tab fits; else what the tabs may take, scrolling past it.
        var tabsLength: CGFloat?
    }

    /// ⋯ always stays, then the tabs as long as one of them shows whole; + goes before the sidebar button.
    static func plan(length: CGFloat, buttonSide: CGFloat, gap: CGFloat, oneTab: CGFloat) -> Plan {
        let room = length - buttonSide
        for buttons in [2, 1, 0] {
            let tabs = room - CGFloat(buttons) * (buttonSide + gap) - gap
            if tabs >= oneTab {
                return Plan(leadingButtons: buttons, tabsLength: tabs)
            }
        }
        return Plan(leadingButtons: min(max(Int(room / (buttonSide + gap)), 0), 2), tabsLength: nil)
    }
}
