//
//  GlassView.swift
//  iGhostVT
//

import AppKit

/// Liquid Glass from macOS 26, a material below, around the one view it carries.
final class GlassView: NSView {
    enum Shape: Equatable {
        case capsule
        case rounded(CGFloat)
    }

    var contentView: NSView? {
        didSet { show(contentView, insteadOf: oldValue) }
    }

    private let shape: Shape
    private let backing: NSView

    /// Glass in a see-through window samples the desktop and turns grey, so what sits on the window's own background is
    /// a plain tint there; `floatsOverContent` is for what has the terminal behind it.
    init(shape: Shape, floatsOverContent: Bool = false) {
        self.shape = shape
        if #available(macOS 26.0, *) {
            backing = WindowTranslucency.isEnabled && !floatsOverContent ? TintView() : NSGlassEffectView()
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .withinWindow
            material.wantsLayer = true
            backing = material
        }
        super.init(frame: .zero)
        pin(backing, in: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let radius = switch shape {
        case .capsule: min(bounds.width, bounds.height) / 2
        case let .rounded(radius): radius
        }
        if #available(macOS 26.0, *), let glass = backing as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else {
            backing.layer?.cornerCurve = .continuous
            backing.layer?.cornerRadius = radius
            backing.layer?.masksToBounds = true
        }
    }

    private func show(_ content: NSView?, insteadOf previous: NSView?) {
        guard content !== previous else { return }
        // Only what is in the glass's own content view is sure to be drawn over it.
        if #available(macOS 26.0, *), let glass = backing as? NSGlassEffectView {
            glass.contentView = content
        } else {
            previous?.removeFromSuperview()
            if let content {
                pin(content, in: backing)
            }
        }
    }

    private func pin(_ view: NSView, in container: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }
}

private final class TintView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textColor.withAlphaComponent(0.08).cgColor
    }
}
