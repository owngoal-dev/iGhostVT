//
//  SystemAlert.swift
//  iGhostVT
//

import AppKit
import Combine

/// One system alert, as a sheet on its window. A window has one at a time.
@MainActor
final class SystemAlert {
    /// Posted once it is off screen and what was answered has run.
    static let didDisappear = Notification.Name("\(AppEdition.identifierPrefix).alertDidDisappear")

    private enum Stage {
        case ready, waiting, shown, leaving, gone
    }

    /// Those on screen, on their way out, or waiting for their turn. Often nobody else holds them.
    private static var alerts: [SystemAlert] = []

    /// Runs if it goes without a button having been pressed: its window closed, the app quits, or another alert took its
    /// place. The cancel button's action unless set.
    var onDismissUnanswered: (() -> Void)?

    var title: String {
        didSet { showTexts() }
    }

    var message: String {
        didSet { showTexts() }
    }

    /// Nobody asked for it: a program did, or the app by itself. No key answers it until it can have been read.
    private let isUnasked: Bool
    private let alert = NSAlert()
    private let actions: [AlertAction]
    private var stage = Stage.ready
    private var hasAnswered = false
    private var answer: (() -> Void)?
    private var completions: [() -> Void] = []
    private weak var host: NSWindow?
    private var windowChanges: Set<AnyCancellable> = []
    private var shownAt = TimeInterval.infinity
    private var keyFilter: Any?

    convenience init(
        title: String.LocalizationValue,
        message: String.LocalizationValue,
        isUnasked: Bool = false,
        actions: [AlertAction],
    ) {
        self.init(
            verbatim: String(localized: title),
            message: String(localized: message),
            isUnasked: isUnasked,
            actions: actions,
        )
    }

    init(verbatim title: String, message: String = "", isUnasked: Bool = false, actions: [AlertAction]) {
        self.title = title
        self.message = message
        self.isUnasked = isUnasked
        let defaultID = actions.defaultAction?.id
        // AppKit puts the first one on the right, or on top.
        self.actions = actions.filter { $0.id == defaultID }
            + actions.filter { $0.id != defaultID && $0.role != .cancel }
            + actions.filter { $0.id != defaultID && $0.role == .cancel }
        onDismissUnanswered = actions.first { $0.role == .cancel }?.handler
        for action in self.actions {
            let button = alert.addButton(withTitle: action.title)
            let isDefault = action.id == defaultID
            // A button has one key. AppKit gives Escape only to one called Cancel.
            button.keyEquivalent = action.role == .cancel ? "\u{1B}" : isDefault ? "\r" : ""
            // A destructive one would not get Return.
            button.hasDestructiveAction = action.role == .destructive && !isDefault
        }
        showTexts()
    }

    private func showTexts() {
        alert.messageText = title
        // Keeps its line once it had one: AppKit takes the height back at once, and the alert jumps.
        alert.informativeText = message.isEmpty && !alert.informativeText.isEmpty ? "\u{2060}" : message
        if stage == .shown {
            alert.layout()
        }
    }

    // MARK: - Showing

    /// Counts one that is waiting to be shown, and one on its way out.
    static func isShowing(in window: NSWindow) -> Bool {
        let front = window.frontSheet
        return alerts.contains { $0.host === window || $0.host === front }
    }

    /// An alert already there is dismissed first, and this one appears once that is gone. In a window that is not in
    /// front it waits until that is: for a sheet AppKit brings a window ahead of every app, and out of the Dock.
    func present(in window: NSWindow?) {
        guard stage == .ready else { return }
        guard let window = window?.frontSheet else {
            AppLog.warning(.app, "an alert was not presented: no window to show it in")
            leave()
            return
        }
        stage = .waiting
        host = window
        let others = Self.alerts.filter { $0.host === window }
        Self.alerts.append(self)
        observe(window)
        if others.isEmpty {
            show()
        } else {
            // Those still waiting first, or one of them would take the place of the one on screen.
            others.reversed().forEach { $0.dismiss() }
        }
    }

    /// Takes it down without running an action. `completion` runs once it is gone.
    func close(then completion: (() -> Void)? = nil) {
        guard stage != .gone else {
            completion?()
            return
        }
        hasAnswered = true
        answer = nil
        completion.map { completions.append($0) }
        if stage == .ready {
            leave()
        } else {
            dismiss()
        }
    }

    private func observe(_ window: NSWindow) {
        let center = NotificationCenter.default
        center.publisher(for: NSWindow.didEndSheetNotification, object: window)
            .sink { [weak self] _ in self?.sheetDidEnd() }
            .store(in: &windowChanges)
        center.publisher(for: NSWindow.didBecomeKeyNotification)
            // AppKit is not done with the window yet.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.show() }
            .store(in: &windowChanges)
        // Without its window a sheet is off screen, but nobody hears of it.
        for window in sequence(first: window, next: \.windowBelow) {
            center.publisher(for: NSWindow.willCloseNotification, object: window)
                .sink { [weak self] _ in self?.dismiss() }
                .store(in: &windowChanges)
            guard let parent = window.sheetParent else { continue }
            center.publisher(for: NSWindow.didEndSheetNotification, object: parent)
                .sink { [weak self] _ in self?.dismiss() }
                .store(in: &windowChanges)
        }
    }

    private func show() {
        guard stage == .waiting, let host, host.isInFront,
              Self.alerts.first(where: { $0.host === host }) === self
        else { return }
        stage = .shown
        if actions.isEmpty {
            // AppKit adds an OK when it lays the alert out. Hidden, no key presses it.
            alert.layout()
            alert.buttons.first?.isHidden = true
        }
        let panel = alert.window
        // Or the app could not be quit meanwhile.
        panel.preventsApplicationTerminationWhenModal = false
        // A Return typed or held down in the terminal would allow what nobody has read.
        keyFilter = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            event.window === panel && (event.isARepeat || self?.canAnswer(event) == false) ? nil : event
        }
        alert.beginSheetModal(for: host) { [weak self] response in
            self?.sheetWillEnd(with: response)
        }
        shownAt = ProcessInfo.processInfo.systemUptime
    }

    private func canAnswer(_ key: NSEvent) -> Bool {
        key.modifierFlags.contains(.command) || AlertReading.isOver(
            for: key.timestamp,
            now: ProcessInfo.processInfo.systemUptime,
            shownAt: shownAt,
            isUnasked: isUnasked,
        )
    }

    // MARK: - Leaving

    private func dismiss() {
        switch stage {
        case .waiting:
            leave()
        case .shown:
            host?.endSheet(alert.window)
        case .ready, .leaving, .gone:
            break
        }
    }

    private func sheetWillEnd(with response: NSApplication.ModalResponse) {
        stage = .leaving
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if !hasAnswered, actions.indices.contains(index) {
            hasAnswered = true
            answer = actions[index].handler
        }
    }

    private func sheetDidEnd() {
        // The window may have had another sheet, a file panel, ahead of this one.
        if stage == .leaving {
            leave()
        }
    }

    private func leave() {
        stage = .gone
        windowChanges = []
        keyFilter.map(NSEvent.removeMonitor)
        keyFilter = nil
        Self.alerts.removeAll { $0 === self }
        if hasAnswered {
            answer?()
        } else {
            hasAnswered = true
            onDismissUnanswered?()
        }
        let completions = completions
        self.completions = []
        completions.forEach { $0() }
        // Before anyone hears that this one is gone, or a question that waits its turn would take the moment between
        // two alerts for a free window.
        if let host {
            Self.alerts.first { $0.host === host }?.show()
        }
        NotificationCenter.default.post(name: Self.didDisappear, object: self)
    }
}

extension NSWindow {
    /// The page of the app's own that lies over this window, or the window itself.
    var frontSheet: NSWindow {
        // An alert or a file panel has no page.
        guard let attachedSheet, attachedSheet.contentViewController != nil, !(attachedSheet is NSSavePanel) else {
            return self
        }
        return attachedSheet.frontSheet
    }

    /// The one a sheet or a popover belongs to.
    fileprivate var windowBelow: NSWindow? {
        sheetParent ?? parent
    }

    fileprivate var isInFront: Bool {
        WindowOrder.isInFront(self, keyWindow: NSApp.keyWindow, windowBelow: \.windowBelow)
    }
}
