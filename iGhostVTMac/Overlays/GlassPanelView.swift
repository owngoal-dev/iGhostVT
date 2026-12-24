//
//  GlassPanelView.swift
//  iGhostVT
//

import AppKit

/// Glass over a terminal, as large as what it holds.
class GlassPanelView: NSView {
    init(_ content: NSView, shape: GlassView.Shape, padding: NSSize) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let glass = GlassView(shape: shape, floatsOverContent: true)
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        let holder = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(content)
        glass.contentView = holder
        // To this view: the glass keeps its content at its own size, and does not take the content's.
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor, constant: padding.height),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.height),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.width),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding.width),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
