//
//  WrappingLabel.swift
//  iGhostVT
//

import AppKit

/// A label over as many lines as its width asks for. The width has to be given to it: left to its text, it stays as
/// narrow as the shortest text it has shown.
class WrappingLabel: StyledLabel {
    init(_ role: DS.TextRole, color: NSColor = .labelColor, lines: Int = 0) {
        super.init(role, color: color)
        usesSingleLineMode = false
        cell?.wraps = true
        cell?.isScrollable = false
        lineBreakMode = .byWordWrapping
        cell?.truncatesLastVisibleLine = lines > 0
        maximumNumberOfLines = lines
        alignment = .natural
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    /// The height follows from the width, which is known only once the label has been placed.
    override func layout() {
        super.layout()
        let width = alignmentRect(forFrame: bounds).width
        guard width > 0, abs(preferredMaxLayoutWidth - width) > 0.5 else { return }
        preferredMaxLayoutWidth = width
        superview?.needsLayout = true
    }
}
