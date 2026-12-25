//
//  WindowPrompts.swift
//  iGhostVT
//

import Combine
import Foundation
import GhosttyTerminal

/// Asks a window's own questions one after another: closing a tab, the clipboard, moving to Applications, an update.
/// They wait for each other and for any other alert in the window, and never take one down.
@MainActor
final class WindowPrompts {
    private let tabManager: TabManager
    private weak var window: PlatformWindow?
    private let onAnswered: () -> Void

    // What is still to be asked, as last sent by each model. Reading the models back instead would ask about the move
    // to Applications forever: the app is still in the wrong place after an answer that changes nothing.
    private var closingTab: TerminalTab?
    private var clipboardRequest: TerminalClipboardConfirmationRequest?
    private var needsRelocation = false
    private var wasUpdated = false

    private var current: SystemAlert?
    /// The tab or the clipboard request `current` is about.
    private var subject: AnyObject?
    private var closingStatus: AnyCancellable?
    private var owesAnswered = false
    private var isReviewScheduled = false
    private var observations: Set<AnyCancellable> = []

    var isShowing: Bool {
        current != nil
    }

    init(tabManager: TabManager, window: PlatformWindow, onAnswered: @escaping () -> Void) {
        self.tabManager = tabManager
        self.window = window
        self.onAnswered = onAnswered
        tabManager.$closeRequest
            .sink { [weak self] tab in
                self?.closingTab = tab
                self?.watch(tab)
                self?.reviewSoon()
            }
            .store(in: &observations)
        tabManager.$clipboardRequests
            .sink { [weak self] requests in
                self?.clipboardRequest = requests.first?.request
                self?.reviewSoon()
            }
            .store(in: &observations)
        MacLaunchAgent.shared.$status
            .removeDuplicates()
            .sink { [weak self] status in
                self?.needsRelocation = status == .needsRelocation
                self?.reviewSoon()
            }
            .store(in: &observations)
        UpdateNotice.shared.$isPending
            .sink { [weak self] isPending in
                self?.wasUpdated = isPending
                self?.reviewSoon()
            }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: SystemAlert.didDisappear)
            .sink { [weak self] _ in self?.reviewSoon() }
            .store(in: &observations)
    }

    /// A tab that comes to need no question while it is asked about goes back to the card over it, which can close it.
    private func watch(_ tab: TerminalTab?) {
        closingStatus = tab?.store.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak tab, weak tabManager] _ in
                if tab?.detachesUnasked == true {
                    tabManager?.closeRequest = nil
                }
            }
    }

    /// One turn later: an alert that takes another's place is presented only once that one has reported itself gone, and
    /// a question asked before it would be the next to be taken down.
    private func reviewSoon() {
        guard !isReviewScheduled else { return }
        isReviewScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.isReviewScheduled = false
            self?.review()
        }
    }

    private func review() {
        if let current, let subject, subject !== closingTab, subject !== clipboardRequest {
            self.subject = nil
            current.close { [weak self] in self?.release() }
        }
        guard current == nil, let window, !SystemAlert.isShowing(in: window) else { return }
        if let alert = nextAlert() {
            current = alert
            alert.present(in: window)
        } else if owesAnswered {
            owesAnswered = false
            onAnswered()
        }
    }

    /// An answer frees this window's place first and tells the model second: the model may send the next question at once.
    /// It is told even if the window closed under the alert.
    private func nextAlert() -> SystemAlert? {
        if let closingTab {
            subject = closingTab
            return PromptAlerts.closeTab(closingTab, in: tabManager) { [weak self, tabManager] in
                self?.closingTab = nil
                self?.release()
                tabManager.closeRequest = nil
            }
        }
        if let clipboardRequest {
            subject = clipboardRequest
            return PromptAlerts.clipboard(clipboardRequest) { [weak self, tabManager] in
                self?.clipboardRequest = nil
                self?.release()
                tabManager.finish(clipboardRequest)
            }
        }
        if needsRelocation {
            return PromptAlerts.relocation(.shared) { [weak self] in
                self?.needsRelocation = false
                self?.release()
            }
        }
        if wasUpdated {
            return PromptAlerts.updated { [weak self] in
                self?.wasUpdated = false
                self?.release()
                UpdateNotice.shared.isPending = false
            }
        }
        return nil
    }

    private func release() {
        current = nil
        subject = nil
        owesAnswered = true
        reviewSoon()
    }
}
