//
//  GlassPanelView.swift
//  iGhostVT
//

import UIKit

/// A glass shape over the terminal, hugging its content: the alert card and the status pills.
class GlassPanelView: UIView {
    /// Above anything the content asks for, and still not required: before the first layout there is no room at all.
    static let limit = UILayoutPriority(999)

    let glass: GlassView

    init(_ content: UIView, glass: GlassView, insets: NSDirectionalEdgeInsets) {
        self.glass = glass
        super.init(frame: .zero)
        addSubview(glass, insets: .zero)
        glass.contentView.addSubview(content, insets: insets)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Glass has its own way to appear; only what is on it fades.
    func setShown(_ isShown: Bool) {
        glass.setShown(isShown)
        glass.contentView.alpha = isShown ? 1 : 0
    }

    func center(in guide: UILayoutGuide) {
        stay(inside: guide)
        centerXAnchor.constraint(equalTo: guide.centerXAnchor).isActive = true
        centerYAnchor.constraint(equalTo: guide.centerYAnchor).isActive = true
    }

    /// Keeps clear of the edges it could outgrow.
    func stay(inside guide: UILayoutGuide) {
        translatesAutoresizingMaskIntoConstraints = false
        for edge in [
            topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: DS.Padding.l),
            leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: DS.Padding.l),
        ] {
            edge.priority = Self.limit
            edge.isActive = true
        }
    }
}

extension UIView {
    /// Adds `subview`, held `insets` away from every edge.
    func addSubview(_ subview: UIView, insets: NSDirectionalEdgeInsets) {
        subview.translatesAutoresizingMaskIntoConstraints = false
        addSubview(subview)
        NSLayoutConstraint.activate([
            subview.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            subview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.leading),
            bottomAnchor.constraint(equalTo: subview.bottomAnchor, constant: insets.bottom),
            trailingAnchor.constraint(equalTo: subview.trailingAnchor, constant: insets.trailing),
        ])
    }
}
