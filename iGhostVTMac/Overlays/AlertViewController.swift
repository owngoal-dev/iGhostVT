//
//  AlertViewController.swift
//  iGhostVT
//

import AppKit
import Combine

/// An `AlertCard` in the middle of a dimmed window, in place of `NSAlert`. It covers what the window shows, not the
/// window's title bar: closing the window under an alert leaves it unanswered.
final class AlertViewController: NSViewController {
    typealias Content = AlertContent

    static let didDisappear = Notification.Name("wiki.qaq.ighostvt.alertDidDisappear")

    private enum Stage {
        case ready, waiting, shown, leaving, gone
    }

    /// Those on screen, on their way out, or waiting for another to be gone. Often nobody else holds them.
    private static var alerts: [AlertViewController] = []

    private let content: Content
    private let actions: [AlertAction]
    private var stage = Stage.ready
    private var hasAnswered = false
    private var completions: [() -> Void] = []
    private var contentChanges: AnyCancellable?
    private var windowChanges: Set<AnyCancellable> = []

    private weak var host: NSView?
    private weak var hostWindow: NSWindow?
    private weak var previousResponder: NSView?

    /// Runs if the alert goes without a button having been pressed (another alert took its place, or the window closed);
    /// defaults to the last `.normal` action.
    var onDismissUnanswered: (() -> Void)?

    /// What Escape and ⌘. press: also the last `.normal` action. Without one they do nothing.
    var cancelAction: AlertAction?

    convenience init(title: String.LocalizationValue, message: String.LocalizationValue, actions: [AlertAction]) {
        self.init(
            content: Content(title: String(localized: title), message: String(localized: message)),
            actions: actions,
        )
    }

    init(content: Content, actions: [AlertAction]) {
        self.content = content
        self.actions = actions
        cancelAction = actions.last { $0.kind == .normal }
        onDismissUnanswered = cancelAction?.handler
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let backdrop = AlertBackdropView()
        let card = AlertCard(
            actions: actions.map(button),
            cancelAction: cancelAction.map(button),
            isOverEverything: true,
        )
        // Each value arrives before `content` holds it.
        contentChanges = Publishers.CombineLatest3(content.$title, content.$message, content.$progress)
            .sink { [weak card] title, message, progress in
                card?.show(title: title, message: message, progress: progress)
            }
        backdrop.addSubview(card)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: backdrop.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualTo: backdrop.widthAnchor, constant: -2 * DS.Padding.l),
        ])
        // A popover closes by taking its content out of its window.
        backdrop.onLeavingWindow = { [weak self] in self?.end() }
        view = backdrop
    }

    // MARK: - Presenting

    /// Counts one that is about to be shown.
    static func isShowing(in window: PlatformWindow) -> Bool {
        let front = window.frontSheet
        return alerts.contains { $0.hostWindow === window || $0.hostWindow === front }
    }

    /// An alert already there is dismissed first, so its unanswered handler runs, and this one appears once it is gone.
    func present(in window: PlatformWindow?) {
        present(over: window?.frontSheet.contentView)
    }

    /// Over the page in a popover, which a card in the window it hangs from would be behind. The page grows to the card.
    func present(over page: NSViewController) {
        present(over: page.view)
        let card = view.subviews.first?.frame.height ?? 0
        page.preferredContentSize.height = max(page.preferredContentSize.height, card + 2 * DS.Padding.l)
    }

    private func present(over host: NSView?) {
        guard stage == .ready else { return }
        guard let host, let window = host.window else {
            AppLog.warning(.app, "an alert was not presented: no window to show it in")
            end()
            return
        }
        self.host = host
        hostWindow = window
        stage = .waiting
        let others = Self.alerts.filter { $0.hostWindow === window }
        Self.alerts.append(self)
        observe(window)
        if others.isEmpty {
            show()
        } else {
            others.forEach { $0.leave() }
        }
    }

    /// Dismisses without running an action.
    func close(then completion: (() -> Void)? = nil) {
        hasAnswered = true
        switch stage {
        case .ready:
            stage = .gone
            completion?()
        case .gone:
            completion?()
        case .waiting, .shown, .leaving:
            completion.map { completions.append($0) }
            leave()
        }
    }

    private func button(for action: AlertAction) -> AlertAction {
        AlertAction(verbatim: action.title, kind: action.kind) { [weak self] in
            self?.answer(action)
        }
    }

    private func answer(_ action: AlertAction) {
        guard !hasAnswered else { return }
        close(then: action.handler)
    }

    private func observe(_ window: NSWindow) {
        let center = NotificationCenter.default
        center.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.end() }
            .store(in: &windowChanges)
        guard let parent = window.sheetParent else { return }
        center.publisher(for: NSWindow.didEndSheetNotification, object: parent)
            .sink { [weak self] _ in self?.end() }
            .store(in: &windowChanges)
    }

    private func show() {
        guard let host, let hostWindow else { return end() }
        stage = .shown
        previousResponder = hostWindow.typingView
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        view.alphaValue = 0
        host.addSubview(view)
        view.layoutSubtreeIfNeeded()
        DS.animate(.smooth) { [view] in view.alphaValue = 1 }
    }

    private func leave() {
        switch stage {
        case .waiting:
            end()
        case .shown:
            stage = .leaving
            DS.animate(.smooth) { [view] in
                view.alphaValue = 0
            } completion: { [weak self] in
                self?.end()
            }
        case .ready, .leaving, .gone:
            break
        }
    }

    private func end() {
        guard stage != .gone else { return }
        let wasShown = stage == .shown || stage == .leaving
        stage = .gone
        windowChanges = []
        contentChanges = nil
        if wasShown {
            view.removeFromSuperview()
            returnKeyboard()
        }
        Self.alerts.removeAll { $0 === self }
        if !hasAnswered {
            hasAnswered = true
            onDismissUnanswered?()
        }
        // Before anyone hears that this one is gone, or a question that waits its turn would take the moment between
        // two alerts for a free window.
        if let hostWindow {
            let others = Self.alerts.filter { $0.hostWindow === hostWindow }
            // This one may have gone while it waited, with the one it waited for still fading out.
            if others.allSatisfy({ $0.stage == .waiting }) {
                others.first?.show()
            }
        }
        NotificationCenter.default.post(name: Self.didDisappear, object: self)
        let completions = completions
        self.completions = []
        completions.forEach { $0() }
    }

    /// To the field being typed in when the alert appeared. The terminal gets it back from `FocusKeeper`, which knows
    /// whether it still may have it.
    private func returnKeyboard() {
        guard let hostWindow, hostWindow.firstResponder === hostWindow,
              let previousResponder, previousResponder.window === hostWindow,
              !previousResponder.isHiddenOrHasHiddenAncestor, !(previousResponder is LockableTerminalView)
        else { return }
        hostWindow.makeFirstResponder(previousResponder)
    }
}

extension NSWindow {
    /// A sheet takes the clicks of the window behind it, so what covers that window goes on the sheet. Not on the
    /// system's file panels: those are drawn by another process.
    var frontSheet: NSWindow {
        guard let attachedSheet, !(attachedSheet is NSSavePanel) else { return self }
        return attachedSheet.frontSheet
    }

    /// The field itself rather than the window's shared editor in it.
    fileprivate var typingView: NSView? {
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            return editor.delegate as? NSView
        }
        return firstResponder as? NSView
    }
}

/// Takes every click, scroll and drop meant for what it covers.
final class AlertBackdropView: NSView {
    var onLeavingWindow: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = AlertCard.backdropColor.cgColor
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
        ))
        // A drag goes to the frontmost view registered for it, not the frontmost view: turned down here, it stays off
        // the terminal.
        registerForDraggedTypes(TerminalDrop.types)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onLeavingWindow()
        }
    }

    /// The terminal underneath still follows the pointer and would show its own.
    override func cursorUpdate(with _: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseMoved(with _: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with _: NSEvent) {}
    override func mouseDragged(with _: NSEvent) {}
    override func mouseUp(with _: NSEvent) {}
    override func rightMouseDown(with _: NSEvent) {}
    override func rightMouseUp(with _: NSEvent) {}
    override func otherMouseDown(with _: NSEvent) {}
    override func otherMouseUp(with _: NSEvent) {}
    override func scrollWheel(with _: NSEvent) {}
}
