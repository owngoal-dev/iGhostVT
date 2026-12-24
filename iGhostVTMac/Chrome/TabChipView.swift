//
//  TabChipView.swift
//  iGhostVT
//

import AppKit

/// One tab of the strip. A click selects it, a drag moves the window like the rest of the title bar, and holding still
/// first lifts it to be carried.
final class TabChipView: TabItemView {
    /// What letting go of the lifted chip would do; its close button turns into the matching sign.
    enum Lift {
        case reordering
        case toNewWindow
        case toOtherWindow

        var symbol: String {
            switch self {
            case .reordering: "xmark"
            case .toNewWindow: "arrow.up.right"
            case .toOtherWindow: "arrow.down.left"
            }
        }
    }

    static let height: CGFloat = 25
    private static let closeSize: CGFloat = 15
    private static let liftedScale: CGFloat = 1.04
    /// How far a press may wander before it is the window that moves.
    private static let windowDragDistance: CGFloat = 3

    weak var strip: TabChipsView?

    /// A single tab has nothing to be told apart from.
    var showsSelection = false {
        didSet { selection.isHidden = !(isActive && showsSelection) }
    }

    var lift: Lift? {
        didSet {
            guard lift != oldValue else { return }
            closeButton.glyph.setSymbol(lift?.symbol ?? "xmark", animated: true)
        }
    }

    private let title = TabTitleLabel(.label)
    private let selection = PlateView(fill: .selectionFill)
    private let liftedPlate = PlateView()
    private var press: NSEvent?
    private var hold: Task<Void, Never>?

    override init(tabManager: TabManager, interface: WindowInterfaceState) {
        super.init(tabManager: tabManager, interface: interface)
        selection.isHidden = true
        liftedPlate.alphaValue = 0
        liftedPlate.isHidden = true
        for view in [liftedPlate, selection, title, lockBadge, closeButton] {
            addSubview(view)
        }
    }

    override func show(_ tab: TerminalTab) {
        super.show(tab)
        title.tab = tab
    }

    override func activeStateDidChange() {
        selection.isHidden = !(isActive && showsSelection)
    }

    override var spokenParts: [String] {
        Array(super.spokenParts.prefix(1))
    }

    override func layout() {
        super.layout()
        selection.frame = bounds
        liftedPlate.frame = bounds
        let gap = DS.Padding.xs
        var trailing = bounds.width - DS.Padding.m - Self.closeSize
        place(
            closeButton,
            leading: trailing,
            y: (bounds.height - Self.closeSize) / 2,
            width: Self.closeSize,
            height: Self.closeSize,
        )
        if !lockBadge.isHidden {
            let size = lockBadge.intrinsicContentSize
            trailing -= gap + size.width
            place(
                lockBadge,
                leading: trailing,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height,
            )
        }
        let height = title.intrinsicContentSize.height
        place(
            title,
            leading: DS.Padding.m,
            y: (bounds.height - height) / 2,
            width: trailing - gap - DS.Padding.m,
            height: height,
        )
    }

    // MARK: - Lifted look

    /// Call inside the animation that carries the lift.
    func applyLiftedLook() {
        let isLifted = lift != nil
        liftedPlate.alphaValue = isLifted ? 1 : 0
        // AppKit keeps a layer's anchor in its corner, so growing around the middle takes a shift as well.
        let scale = isLifted ? Self.liftedScale : 1
        var transform = CATransform3DMakeTranslation(
            bounds.width * (1 - scale) / 2,
            bounds.height * (1 - scale) / 2,
            0,
        )
        transform = CATransform3DScale(transform, scale, scale, 1)
        layer?.transform = transform
        layer?.zPosition = isLifted ? 1 : 0
    }

    func prepareLiftedPlate() {
        liftedPlate.isHidden = false
        liftedPlate.fill = .liftedChipFill
        liftedPlate.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.22)
            shadow.shadowBlurRadius = 5
            shadow.shadowOffset = NSSize(width: 0, height: -1.5)
            return shadow
        }()
    }

    func removeLiftedPlate() {
        if lift == nil {
            liftedPlate.isHidden = true
        }
    }

    // MARK: - Pointer

    override func mouseDown(with event: NSEvent) {
        press = event
        hold?.cancel()
        hold = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(TabDragRules.pickUpDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.heldStill()
        }
    }

    private func heldStill() {
        guard lift == nil, let press else { return }
        strip?.lift(self, heldBy: press)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        if lift != nil {
            strip?.carry(self, to: event)
            return
        }
        let start = press.locationInWindow, now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= Self.windowDragDistance else { return }
        endPress()
        window?.moveWithPointer(from: press)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        endPress()
        if lift != nil {
            strip?.drop(self, with: event)
        } else if holds(event) {
            select()
        }
    }

    /// The strip went away under the press: nothing it was about to do happens.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        endPress()
        strip?.cancelCarry(of: self)
    }

    private func endPress() {
        press = nil
        hold?.cancel()
        hold = nil
    }
}

private extension NSColor {
    /// The theme's background with a little of the text color over it, opaque so the chips passed over do not show.
    static var liftedChipFill: NSColor {
        let background = AppTheme.shared.backgroundColor
        return NSColor(name: nil) { appearance in
            var fill = background
            appearance.performAsCurrentDrawingAppearance {
                let text = NSColor.labelColor.withAlphaComponent(1)
                fill = background.usingColorSpace(.sRGB)?.blended(withFraction: 0.08, of: text) ?? background
            }
            return fill
        }
    }
}
