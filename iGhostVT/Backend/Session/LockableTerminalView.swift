//
//  LockableTerminalView.swift
//  iGhostVT
//

#if os(iOS)
    import GameController
    import GhosttyTerminal
    import UIKit

    /// `TerminalView` subclass enforcing interaction/keyboard locks, app shortcut interception,
    /// remote file paste/drop routing, and custom touch menus.
    final class LockableTerminalView: TerminalView {
        /// Refuses hit-testing and first responder while leaving the running session untouched.
        var isInteractionLocked = false {
            didSet {
                updateAccessibility()
                guard isInteractionLocked, isFirstResponder else { return }
                // Set while the tab's lock is still changing: a redraw from here would show the lock it had before.
                DispatchQueue.main.async { [weak self] in
                    guard let self, isInteractionLocked else { return }
                    resignFirstResponder()
                }
            }
        }

        /// Keeps the software keyboard suppressed via an empty `inputView` while keeping touches and hardware keys live.
        var isSoftwareKeyboardLocked = false {
            didSet {
                guard isSoftwareKeyboardLocked != oldValue else { return }
                updateAccessibility()
                // Hide the iPad shortcuts bar, which otherwise floats above an empty inputView.
                inputAssistantItem.leadingBarButtonGroups = []
                inputAssistantItem.trailingBarButtonGroups = []
                guard isFirstResponder else { return }
                reloadInputViews()
            }
        }

        var uploadDroppedFiles: (@MainActor ([URL]) async -> [String?])?
        var onDroppedPaths: (@MainActor ([String]) -> Void)?
        var awaitConnection: (@MainActor () async -> Bool)?
        var terminalColumns: (@MainActor () -> Int?)?
        var onFind: (@MainActor (String?) -> Void)?
        var onColorAppearanceChange: (() -> Void)?

        /// What the terminal shows now, or nil when that cannot be had.
        func picture() -> UIImage? {
            snapshotImage()
        }

        private lazy var suppressedInputView = UIView(frame: .zero)
        #if !targetEnvironment(macCatalyst)
            private lazy var keyBarWatcher = KeyBarWatcher()
        #endif
        var dictatedText = DictatedText()

        /// While it resigns, before it is no longer the first responder.
        var isLosingFocus = false

        override var canBecomeFirstResponder: Bool {
            !isInteractionLocked && super.canBecomeFirstResponder
        }

        #if !targetEnvironment(macCatalyst)
            /// At most one terminal in the process holds first responder and an active selection display interaction,
            /// so hidden tabs and background scenes never leave stale cursor/selection display interactions active.
            private weak static var activeResponder: LockableTerminalView?
            private weak static var activeCursorOwner: LockableTerminalView?

            /// Whether a terminal in a different foreground-active scene currently holds first responder.
            static func hasActiveResponder(inSceneOtherThan scene: UIWindowScene?) -> Bool {
                guard let active = activeResponder,
                      active.isFirstResponder,
                      active.isInFront,
                      let activeScene = active.window?.windowScene
                else { return false }
                return activeScene !== scene
            }

            @discardableResult
            override func becomeFirstResponder() -> Bool {
                guard canBecomeFirstResponder,
                      let scene = window?.windowScene,
                      scene.activationState != .background
                else { return false }
                if let previous = Self.activeResponder, previous !== self,
                   previous.window?.windowScene !== scene
                {
                    guard isInFront || !previous.isInFront else { return false }
                    previous.deactivateCursorAccessories()
                    if previous.isFirstResponder {
                        _ = previous.resignFirstResponder()
                    }
                }
                if #available(iOS 27.0, *), let bar = super.inputAccessoryView {
                    keyBarWatcher.watch(bar, for: self)
                }
                installCursorAccessories()
                let became = super.becomeFirstResponder()
                if became {
                    Self.activeResponder = self
                    if isInFront {
                        updateCursorAccessories()
                    } else {
                        deactivateCursorAccessories()
                    }
                }
                return became
            }
        #endif

        #if targetEnvironment(macCatalyst)
            static func hasActiveResponder(inSceneOtherThan _: UIWindowScene?) -> Bool {
                false
            }

            /// Prevent non-key Mac windows from stealing keyboard focus when their tabs reconnect or update.
            @discardableResult
            override func becomeFirstResponder() -> Bool {
                guard window?.hasKeyboard == true else { return false }
                return super.becomeFirstResponder()
            }
        #endif

        override var inputView: UIView? {
            isSoftwareKeyboardLocked ? suppressedInputView : super.inputView
        }

        override var inputAccessoryView: UIView? {
            if isSoftwareKeyboardLocked || barHiddenForHardwareKeyboard {
                return nil
            }
            return super.inputAccessoryView
        }

        /// Tracks whether onscreen keys are actually visible (a folded iPad folio still reports `GCKeyboard.coalesced != nil`).
        /// A terminal in front keeps this up to date; with none there it stays at what the last one saw.
        private(set) static var softwareKeysOnScreen = false
        private static let softwareKeysMinimumHeight: CGFloat = 120
        /// Cached decision updated only on keyboard/setting events so unrelated `reloadInputViews` calls don't flap the bar.
        private var barHiddenForHardwareKeyboard = false
        private var observesHardwareKeyboard = false

        private func observeHardwareKeyboard() {
            observesHardwareKeyboard = true
            let center = NotificationCenter.default
            for name in [.GCKeyboardDidConnect, .GCKeyboardDidDisconnect, UserDefaults.didChangeNotification] {
                center.addObserver(self, selector: #selector(hardwareKeyboardChanged), name: name, object: nil)
            }
            center.addObserver(
                self,
                selector: #selector(keyboardFrameWillChange(_:)),
                name: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
            )
            center.addObserver(
                self,
                selector: #selector(keyboardFrameDidChange),
                name: UIResponder.keyboardDidChangeFrameNotification,
                object: nil,
            )
            center.addObserver(
                self,
                selector: #selector(sceneDidActivate(_:)),
                name: UIScene.didActivateNotification,
                object: nil,
            )
            #if !targetEnvironment(macCatalyst)
                center.addObserver(
                    self,
                    selector: #selector(sceneWillDeactivate(_:)),
                    name: UIScene.willDeactivateNotification,
                    object: nil,
                )
            #endif
            updateHardwareKeyboardBar(reason: "window")
        }

        /// Ignore transient frame changes while Control Center or the app switcher covers the window.
        private var isInFront: Bool {
            window?.windowScene?.activationState == .foregroundActive
        }

        /// Non-zero for docked keyboards; zero means hidden or undocked (measured via layout guide once settled).
        private static var dockedKeyboardHeight: CGFloat = 0

        @objc private nonisolated func keyboardFrameWillChange(_ notification: Notification) {
            let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            Task { @MainActor [weak self] in
                guard let self, let frame, isInFront, let screen = window?.screen else { return }
                let visible = frame.intersection(screen.bounds)
                let height = visible.isNull ? 0 : visible.height
                Self.dockedKeyboardHeight = height
                guard height > 0 else { return }
                noteKeyboardHeight(height, reason: "keyboard frame")
            }
        }

        /// Only consult the window layout guide when no docked frame is active (iPadOS folio reports wrong guide height over docked keys).
        @objc private nonisolated func keyboardFrameDidChange() {
            Task { @MainActor [weak self] in
                guard let self, isInFront, Self.dockedKeyboardHeight == 0 else { return }
                measureUndockedKeyboard(reason: "keyboard settled")
            }
        }

        @objc private nonisolated func sceneDidActivate(_ notification: Notification) {
            guard let scene = notification.object as AnyObject? else { return }
            let sceneID = ObjectIdentifier(scene)
            Task { @MainActor [weak self] in
                guard let self,
                      let windowScene = window?.windowScene, ObjectIdentifier(windowScene) == sceneID
                else { return }
                #if !targetEnvironment(macCatalyst)
                    if isFirstResponder {
                        updateCursorAccessories()
                    }
                #endif
                updateHardwareKeyboardBar(reason: "scene active")
                guard Self.dockedKeyboardHeight == 0 else { return }
                measureUndockedKeyboard(reason: "scene active")
            }
        }

        #if !targetEnvironment(macCatalyst)
            @objc private nonisolated func sceneWillDeactivate(_ notification: Notification) {
                guard let scene = notification.object as AnyObject? else { return }
                let sceneID = ObjectIdentifier(scene)
                Task { @MainActor [weak self] in
                    guard let self,
                          !isInFront,
                          let windowScene = window?.windowScene, ObjectIdentifier(windowScene) == sceneID
                    else { return }
                    deactivateCursorAccessories()
                }
            }
        #endif

        private func measureUndockedKeyboard(reason: String) {
            guard let window else { return }
            guard #available(iOS 17.0, *) else {
                noteKeyboardHeight(0, reason: reason)
                return
            }
            let guide = window.keyboardLayoutGuide
            guide.followsUndockedKeyboard = true
            window.layoutIfNeeded()
            noteKeyboardHeight(guide.layoutFrame.intersection(window.bounds).height, reason: reason)
        }

        private func noteKeyboardHeight(_ height: CGFloat, reason: String) {
            var keysHeight = height
            if let bar = super.inputAccessoryView, bar.window != nil {
                keysHeight -= bar.bounds.height
            }
            Self.softwareKeysOnScreen = keysHeight >= Self.softwareKeysMinimumHeight
            updateHardwareKeyboardBar(reason: "\(reason), keys \(Int(keysHeight)) pt")
        }

        /// Nonisolated because `UserDefaults.didChangeNotification` posts on the writer's thread.
        @objc private nonisolated func hardwareKeyboardChanged() {
            Task { @MainActor [weak self] in
                self?.updateHardwareKeyboardBar(reason: "keyboard or setting")
            }
        }

        private func updateHardwareKeyboardBar(reason: String) {
            let hides = KeyboardBarStore.hidesWithHardwareKeyboard
                && GCKeyboard.coalesced != nil
                && !Self.softwareKeysOnScreen
            guard hides != barHiddenForHardwareKeyboard else { return }
            if isFirstResponder, !isInFront {
                return
            }
            barHiddenForHardwareKeyboard = hides
            guard isFirstResponder else { return }
            AppLog.info(.keyboard, "accessory bar \(hides ? "hidden" : "shown") (\(reason))")
            reloadInputViews()
        }

        var onLockedTouch: (() -> Void)?
        private var lastLockedTouch: TimeInterval = 0

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            if isInteractionLocked || isSoftwareKeyboardLocked, let event,
               event.type == .touches || (isInteractionLocked && event.type == .scroll),
               self.point(inside: point, with: event),
               event.timestamp - lastLockedTouch > 0.3
            {
                lastLockedTouch = event.timestamp
                // Defer SwiftUI state update out of UIKit's active hit-test pass.
                DispatchQueue.main.async { [weak self] in
                    self?.onLockedTouch?()
                }
            }
            return isInteractionLocked ? nil : super.hitTest(point, with: event)
        }

        // MARK: - Accessibility

        private func updateAccessibility() {
            isAccessibilityElement = !isInteractionLocked
            accessibilityLabel = String(localized: "Terminal")
            accessibilityValue = isSoftwareKeyboardLocked ? TabLock.keyboard.badgeTitle : nil
            accessibilityTraits.insert(.updatesFrequently)
        }

        // MARK: - The app's shortcuts

        /// Presses claimed by the app so their release is also withheld from the terminal surface.
        private var interceptedPresses: Set<UIPress> = []

        /// Intercepts app shortcuts before `TerminalView.pressesBegan` consumes every key without calling `super`.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            releaseDictatedText()
            var remaining = presses
            for press in presses {
                #if !targetEnvironment(macCatalyst)
                    if let key = press.key, Self.switchesInputSource(key) {
                        updateCursorAccessories()
                        remaining.remove(press)
                        inputSourcePresses.insert(press)
                        UIApplication.shared.pressesBegan([press], with: event)
                        continue
                    }
                #endif
                if let key = press.key, isRemotePaste(key) {
                    remaining.remove(press)
                    interceptedPresses.insert(press)
                    pasteThroughUpload()
                    continue
                }
                guard let key = press.key, let shortcut = KeyShortcuts.shortcut(for: key) else { continue }
                remaining.remove(press)
                interceptedPresses.insert(press)
                let sender = UICommand(title: "", action: shortcut.action, propertyList: shortcut.propertyList)
                // Up from here, not from the first responder: with a hardware keyboard's focus system, keys come to a
                // terminal that has let go of the keyboard as well, and then there may be none.
                let target = target(forAction: shortcut.action, withSender: sender)
                UIApplication.shared.sendAction(shortcut.action, to: target, from: sender, for: nil)
            }
            if !remaining.isEmpty {
                super.pressesBegan(remaining, with: event)
            }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            finishPresses(presses, forwardToApp: { UIApplication.shared.pressesEnded($0, with: event) }) {
                super.pressesEnded($0, with: event)
            }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            finishPresses(presses, forwardToApp: { UIApplication.shared.pressesCancelled($0, with: event) }) {
                super.pressesCancelled($0, with: event)
            }
        }

        private func finishPresses(
            _ presses: Set<UIPress>,
            forwardToApp: (Set<UIPress>) -> Void,
            forwardToSuper: (Set<UIPress>) -> Void,
        ) {
            var remaining = presses
            #if !targetEnvironment(macCatalyst)
                let system = takeInputSourcePresses(from: presses)
                if !system.isEmpty {
                    forwardToApp(system)
                    remaining.subtract(system)
                }
            #endif
            remaining.subtract(interceptedPresses)
            interceptedPresses.subtract(presses)
            if !remaining.isEmpty {
                forwardToSuper(remaining)
            }
        }

        #if !targetEnvironment(macCatalyst)
            private var inputSourcePresses: Set<UIPress> = []

            private func takeInputSourcePresses(from presses: Set<UIPress>) -> Set<UIPress> {
                let taken = presses.intersection(inputSourcePresses)
                inputSourcePresses.subtract(taken)
                return taken
            }

            private var cursorAccessories: (any UIInteraction)?

            private func installCursorAccessories() {
                guard #available(iOS 17.0, *), cursorAccessories == nil else { return }
                let interaction = UITextSelectionDisplayInteraction(
                    textInput: self,
                    delegate: CursorAccessoryDelegate.shared
                )
                interaction.cursorView = ClearTextCursorView()
                addInteraction(interaction)
                cursorAccessories = interaction
            }

            private func updateCursorAccessories() {
                guard #available(iOS 17.0, *),
                      isFirstResponder,
                      isInFront,
                      let interaction = cursorAccessories as? UITextSelectionDisplayInteraction
                else { return }
                if let previous = Self.activeCursorOwner, previous !== self {
                    previous.deactivateCursorAccessories()
                }
                Self.activeCursorOwner = self
                interaction.isActivated = true
                interaction.setNeedsSelectionUpdate()
                interaction.layoutManagedSubviews()
            }

            func deactivateCursorAccessories() {
                if Self.activeCursorOwner === self {
                    Self.activeCursorOwner = nil
                }
                guard #available(iOS 17.0, *),
                      let interaction = cursorAccessories as? UITextSelectionDisplayInteraction,
                      interaction.isActivated
                else { return }
                interaction.isActivated = false
            }

            func clearActiveResponderIfNeeded() {
                if Self.activeResponder === self {
                    Self.activeResponder = nil
                }
            }

            private static var hasSeveralInputSources: Bool {
                UITextInputMode.activeInputModes.filter { mode in
                    guard let language = mode.primaryLanguage else { return false }
                    return language != "emoji" && language != "dictation"
                }.count > 1
            }

            private static func switchesInputSource(_ key: UIKey) -> Bool {
                guard key.keyCode == .keyboardSpacebar else { return false }
                let modifiers = key.modifierFlags.intersection([.control, .shift, .alternate, .command])
                return (modifiers == .control || modifiers == [.control, .shift])
                    && InputSourceSwitch.isEnabled
                    && hasSeveralInputSources
            }

            override var keyCommands: [UIKeyCommand]? {
                guard InputSourceSwitch.isEnabled, Self.hasSeveralInputSources else { return super.keyCommands }
                return super.keyCommands?.filter { $0.input != " " || !$0.modifierFlags.contains(.control) }
            }
        #endif

        // MARK: - Paste on a remote tab

        override func paste(_ sender: Any?) {
            guard uploadDroppedFiles != nil, TerminalDropDelegate.pasteNeedsUpload() else {
                super.paste(sender)
                return
            }
            pasteThroughUpload()
        }

        private func pasteThroughUpload() {
            AppLog.info(.drop, "paste on a remote tab: copying the pasteboard's files over")
            TerminalDropDelegate.deliver(UIPasteboard.general.itemProviders, to: self)
        }

        private func isRemotePaste(_ key: UIKey) -> Bool {
            uploadDroppedFiles != nil
                && key.modifierFlags.intersection([.command, .control, .alternate, .shift]) == .command
                && key.charactersIgnoringModifiers.lowercased() == "v"
                && TerminalDropDelegate.pasteNeedsUpload()
        }

        #if !targetEnvironment(macCatalyst)
            override func touchMenuItems(for context: TerminalTouchMenuContext) -> [UIMenuElement] {
                var items = routingPaste(super.touchMenuItems(for: context))
                let find = UIAction(
                    title: String(localized: "Find…"),
                    image: UIImage(systemName: "magnifyingglass"),
                    identifier: UIAction.Identifier("\(AppEdition.actionPrefix).find"),
                ) { [weak self] _ in
                    self?.onFind?(nil)
                }
                let selectAll = items.firstIndex { ($0 as? UIAction)?.identifier.rawValue == "terminal.selectAll" }
                let beforeSystemItems = max(0, items.count - context.systemMenuItems.count)
                items.insert(find, at: selectAll.map { $0 + 1 } ?? beforeSystemItems)
                return items
            }

            override func touchSelectionMenuItems(for context: TerminalTouchSelectionMenuContext) -> [UIMenuElement] {
                var items = routingPaste(super.touchSelectionMenuItems(for: context))
                var extras: [UIMenuElement] = []
                if let line = OneLineText.join(context.selectedText, columns: terminalColumns?()) {
                    extras.append(UIAction(
                        title: String(localized: "Copy as One Line"),
                        image: UIImage(systemName: "arrow.right.to.line"),
                        identifier: UIAction.Identifier("\(AppEdition.actionPrefix).copyOneLine"),
                    ) { _ in
                        UIPasteboard.general.string = line
                    })
                }
                if let url = TerminalTextLink.url(in: context.selectedText) {
                    let open = UIAction(
                        title: String(localized: "Open Link"),
                        image: UIImage(systemName: "safari"),
                        identifier: UIAction.Identifier("\(AppEdition.actionPrefix).openLink"),
                    ) { _ in
                        UIApplication.shared.open(url)
                    }
                    // Replace the library's single-row Open Link with our joined-selection link.
                    if let index = items.firstIndex(where: { ($0 as? UIAction)?.identifier.rawValue == "terminal.openLink" }) {
                        items[index] = open
                    } else {
                        extras.append(open)
                    }
                }
                let selection = context.selectedText
                if !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    extras.append(UIAction(
                        title: String(localized: "Find Selection"),
                        image: UIImage(systemName: "magnifyingglass"),
                        identifier: UIAction.Identifier("\(AppEdition.actionPrefix).findSelection"),
                    ) { [weak self] _ in
                        self?.onFind?(selection)
                    })
                }
                guard !extras.isEmpty else { return items }
                let copy = items.firstIndex { ($0 as? UIAction)?.identifier.rawValue == "terminal.copy" }
                items.insert(contentsOf: extras, at: copy.map { $0 + 1 } ?? 0)
                return items
            }

            private func routingPaste(_ items: [UIMenuElement]) -> [UIMenuElement] {
                guard uploadDroppedFiles != nil else { return items }
                return items.map { element in
                    if let menu = element as? UIMenu {
                        return menu.replacingChildren(routingPaste(menu.children))
                    }
                    guard let action = element as? UIAction,
                          action.identifier.rawValue == "terminal.paste"
                    else { return element }
                    return UIAction(
                        title: action.title,
                        image: action.image,
                        identifier: action.identifier,
                    ) { [weak self] _ in
                        self?.paste(nil)
                    }
                }
            }

            /// Asked once a tap turns out not to be the first of two, by when the terminal may be covered.
            var mayToggleKeyboard: (() -> Bool)?

            override func toggleSoftwareKeyboard() {
                guard !isSoftwareKeyboardLocked, mayToggleKeyboard?() != false else { return }
                super.toggleSoftwareKeyboard()
            }
        #endif

        /// Retains our drop delegate (UIDropInteraction holds it weakly) and marks the swap complete.
        private var dropDelegate: TerminalDropDelegate?

        override func willMove(toWindow newWindow: UIWindow?) {
            #if !targetEnvironment(macCatalyst)
                if newWindow == nil {
                    deactivateCursorAccessories()
                    clearActiveResponderIfNeeded()
                }
            #endif
            super.willMove(toWindow: newWindow)
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
               window?.windowScene?.activationState != .background
            {
                onColorAppearanceChange?()
            }
            super.traitCollectionDidChange(previousTraitCollection)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateAccessibility()
            // Suppress the full-pane focus ring under Full Keyboard Access while staying focusable.
            focusEffect = nil
            if !observesHardwareKeyboard {
                observeHardwareKeyboard()
            }
            guard window != nil, dropDelegate == nil else { return }
            // Replace the library's drop interaction (its performDrop is public, not open).
            for interaction in interactions where interaction is UIDropInteraction {
                removeInteraction(interaction)
            }
            let delegate = TerminalDropDelegate(terminal: self)
            dropDelegate = delegate
            addInteraction(UIDropInteraction(delegate: delegate))
        }
    }

    #if !targetEnvironment(macCatalyst)
        /// Lies behind the key bar to tell when the system puts it up, takes it down or turns it with the screen.
        final class KeyBarWatcher: UIView {
            static let barDidMove = Notification.Name("KeyBarWatcher.barDidMove")
            private weak var owner: LockableTerminalView?
            private weak var lastScene: UIWindowScene?

            func watch(_ bar: UIView, for owner: LockableTerminalView) {
                self.owner = owner
                if let scene = owner.window?.windowScene {
                    lastScene = scene
                }
                guard superview !== bar else { return }
                isUserInteractionEnabled = false
                frame = bar.bounds
                autoresizingMask = [.flexibleWidth, .flexibleHeight]
                bar.insertSubview(self, at: 0)
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                report()
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                report()
            }

            /// Defers past the current pass, which may still be placing the bar.
            private func report() {
                if let current = owner?.window?.windowScene {
                    lastScene = current
                }
                let scene = owner?.window?.windowScene ?? lastScene
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.barDidMove, object: scene)
                }
            }
        }

        @available(iOS 17.0, *)
        @MainActor
        private final class CursorAccessoryDelegate: NSObject, UITextSelectionDisplayInteractionDelegate {
            static let shared = CursorAccessoryDelegate()
        }

        @available(iOS 17.0, *)
        private final class ClearTextCursorView: UIView, UITextCursorView {
            var isBlinking = false

            func resetBlinkAnimation() {}

            override func hitTest(_: CGPoint, with _: UIEvent?) -> UIView? {
                nil
            }
        }
    #endif
#endif
