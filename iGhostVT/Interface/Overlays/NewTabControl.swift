//
//  NewTabControl.swift
//  iGhostVT
//

import Combine
import UIKit

/// Makes any button a +: it opens a tab at once while there is nothing to choose between, and a menu otherwise.
@MainActor
enum NewTabControl {
    static func attach(to button: UIButton, tabManager: TabManager, onOpen: @escaping () -> Void) {
        let control = NewTabButtonState(button: button, tabManager: tabManager, onOpen: onOpen)
        // The action keeps `control` for as long as the button lives. A second attach replaces the first.
        button.addAction(
            UIAction(identifier: UIAction.Identifier("\(AppEdition.identifierPrefix).new-tab")) { _ in control.openTab() },
            for: .primaryActionTriggered,
        )
    }
}

/// UIKit wants to know before a press whether the button has a menu, so this follows everything the choice depends on.
@MainActor
private final class NewTabButtonState {
    private weak var button: UIButton?
    private weak var tabManager: TabManager?
    private let onOpen: () -> Void
    private var changes: AnyCancellable?

    init(button: UIButton, tabManager: TabManager, onOpen: @escaping () -> Void) {
        self.button = button
        self.tabManager = tabManager
        self.onOpen = onOpen
        changes = tabManager.didChange
            .map { _ in () }
            .prepend(())
            .map { [weak tabManager] in Self.directoryChanges(of: tabManager?.tabs ?? []) }
            .switchToLatest()
            .merge(with: RecentDirectoryStore.shared.objectWillChange, RemoteHostDirectory.shared.objectWillChange)
            // Published before it is written.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
        update()
    }

    private static func directoryChanges(of tabs: [TerminalTab]) -> AnyPublisher<Void, Never> {
        Publishers.MergeMany(tabs.flatMap { tab in
            [
                tab.store.$currentDirectory.map { _ in () }.eraseToAnyPublisher(),
                tab.attributes.$sessionID.map { _ in () }.eraseToAnyPublisher(),
            ]
        })
        .prepend(())
        .eraseToAnyPublisher()
    }

    /// Without a device to open one on, Ghost Remote shows Settings instead. `onOpen` closes what the button is on, the
    /// tab overview, and would take Settings down with it.
    func openTab() {
        guard tabManager?.newTab() != nil else { return }
        onOpen()
    }

    /// Touches the button only when the answer changes: its menu may be open.
    private func update() {
        guard let button, let tabManager else { return }
        let hasChoice = !NewTabDirectoryChoices(tabManager: tabManager).isEmpty
        guard hasChoice != button.showsMenuAsPrimaryAction else { return }
        button.menu = hasChoice
            ? UIMenu(children: [NewTabMenuElements.deferred(tabManager: tabManager, onOpen: onOpen)])
            : nil
        button.showsMenuAsPrimaryAction = hasChoice
    }
}
