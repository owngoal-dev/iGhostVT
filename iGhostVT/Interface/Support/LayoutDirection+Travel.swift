import SwiftUI

extension LayoutDirection {
    /// A gesture's horizontal travel, or an offset from it, along the reading direction. `offset(x:)`
    /// already mirrors in a right-to-left layout; a gesture's translation does not.
    func leadingToTrailing(_ x: CGFloat) -> CGFloat {
        self == .rightToLeft ? -x : x
    }
}
