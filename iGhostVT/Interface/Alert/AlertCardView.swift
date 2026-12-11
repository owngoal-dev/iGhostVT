//
//  AlertCardView.swift
//  iGhostVT
//

import SwiftUI
import UIKit

/// One alert action. `String.LocalizationValue` keeps literals localizable; use `verbatim:` otherwise.
struct AlertAction: Identifiable {
    let id = UUID()
    let title: String
    let kind: AlertButtonStyle.Kind
    let handler: () -> Void

    init(
        _ title: String.LocalizationValue,
        kind: AlertButtonStyle.Kind = .normal,
        handler: @escaping () -> Void = {},
    ) {
        self.init(verbatim: String(localized: title), kind: kind, handler: handler)
    }

    init(
        verbatim title: String,
        kind: AlertButtonStyle.Kind = .normal,
        handler: @escaping () -> Void = {},
    ) {
        self.title = title
        self.kind = kind
        self.handler = handler
    }
}

extension [AlertAction] {
    var defaultAction: AlertAction? {
        if count == 1 {
            return first
        }
        return first { $0.kind == .highlighted }
    }
}

/// Shared dimmed backdrop for modal (`AlertViewController`) and inline (`SessionStatusOverlay`) alert cards.
struct AlertBackdrop<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.25)
                .ignoresSafeArea()
            content
                .padding(DS.Padding.l)
        }
    }
}

/// Shared glass alert card shown inline by `SessionStatusOverlay` and modally by `AlertViewController`.
struct AlertCardView: View {
    let title: String
    let message: String
    let actions: [AlertAction]
    /// Background tabs stay mounted; only the active one may claim first responder.
    var claimsFirstResponder = true
    var progress: AlertProgress?

    var body: some View {
        assert(actions.filter { $0.kind == .highlighted }.count <= 1, "an alert highlights one action at most")
        return VStack(spacing: DS.Padding.l) {
            Image("AlertIcon")
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
                .accessibilityHidden(true)

            Text(title)
                .font(DS.Font.title)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            if !message.isEmpty {
                Text(message)
                    .font(DS.Font.detail)
                    .multilineTextAlignment(.center)
                    .lineLimit(6)
            }

            switch progress {
            case .indeterminate:
                ProgressView()
            case let .fraction(value):
                ProgressView(value: value)
                    .animation(.easeOut(duration: 0.3), value: value)
            case nil:
                EmptyView()
            }

            if actions.count > 2 {
                VStack(spacing: DS.Padding.s) {
                    buttons
                }
            } else {
                HStack(spacing: DS.Padding.s) {
                    buttons
                }
            }
        }
        .padding(DS.Padding.l)
        .frame(maxWidth: 350)
        .cardGlass(in: RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .background {
            if claimsFirstResponder {
                AlertFirstResponder {
                    actions.defaultAction?.handler()
                }
            }
        }
    }
}

enum AlertProgress: Equatable {
    case indeterminate
    case fraction(Double)
}

extension AlertCardView {
    private var buttons: some View {
        ForEach(actions) { action in
            Button(action: action.handler) {
                Text(action.title)
            }
            .buttonStyle(AlertButtonStyle(kind: actions.count == 1 ? .highlighted : action.kind))
        }
    }
}

/// Claims first responder asynchronously outside SwiftUI updates so the terminal drops its keyboard
/// and Return invokes the card's default action.
private struct AlertFirstResponder: UIViewRepresentable {
    var onReturn: () -> Void

    func makeUIView(context _: Context) -> ClaimView {
        let view = ClaimView()
        view.onReturn = onReturn
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: ClaimView, context _: Context) {
        view.onReturn = onReturn
        view.claimIfNeeded()
    }

    static func dismantleUIView(_ view: ClaimView, coordinator _: ()) {
        view.wantsFirstResponder = false
        if view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
    }

    final class ClaimView: UIView {
        var onReturn: () -> Void = {}
        var wantsFirstResponder = true
        private var isHandlingReturn = false

        override var canBecomeFirstResponder: Bool {
            wantsFirstResponder
        }

        override var keyCommands: [UIKeyCommand]? {
            let command = UIKeyCommand(
                input: "\r",
                modifierFlags: [],
                action: #selector(performDefaultAction),
            )
            command.wantsPriorityOverSystemBehavior = true
            return [command]
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            #if targetEnvironment(macCatalyst)
                let center = NotificationCenter.default
                center.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
                if let window {
                    center.addObserver(
                        self,
                        selector: #selector(windowDidBecomeKey),
                        name: UIWindow.didBecomeKeyNotification,
                        object: window,
                    )
                }
            #endif
            if window != nil {
                claimIfNeeded()
            }
        }

        func claimIfNeeded() {
            guard wantsFirstResponder, !isFirstResponder, isInFrontmostPresentation, isInKeyWindow else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, wantsFirstResponder, isInFrontmostPresentation, isInKeyWindow else { return }
                _ = becomeFirstResponder()
            }
        }

        /// On Catalyst, only the key window's card may claim focus so background windows don't hijack Return.
        private var isInKeyWindow: Bool {
            #if targetEnvironment(macCatalyst)
                window?.isKeyWindow == true
            #else
                true
            #endif
        }

        #if targetEnvironment(macCatalyst)
            @objc private func windowDidBecomeKey() {
                claimIfNeeded()
            }
        #endif

        /// Only the front-most presentation may hold focus so inline cards under modals don't fight them.
        private var isInFrontmostPresentation: Bool {
            guard let window, var top = window.rootViewController else { return false }
            while let presented = top.presentedViewController, !presented.isBeingDismissed {
                top = presented
            }
            guard let topView = top.viewIfLoaded else { return false }
            return isDescendant(of: topView)
        }

        /// Reclaim if the terminal's async `requestFocus` wins a round while this card is still up.
        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned, wantsFirstResponder {
                claimIfNeeded()
            }
            return resigned
        }

        // Forward unhandled presses to `UIApplication`, never `super`, to avoid SwiftUI's
        // `UIKitKeyPressResponder` infinite recursion on iPadOS 26+.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if consumeReturn(presses) {
                return
            }
            UIApplication.shared.pressesBegan(presses, with: event)
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if isUnmodifiedReturn(presses) {
                return
            }
            UIApplication.shared.pressesEnded(presses, with: event)
        }

        override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            UIApplication.shared.pressesChanged(presses, with: event)
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            UIApplication.shared.pressesCancelled(presses, with: event)
        }

        @objc private func performDefaultAction() {
            fireReturn()
        }

        private func consumeReturn(_ presses: Set<UIPress>) -> Bool {
            guard isUnmodifiedReturn(presses) else { return false }
            fireReturn()
            return true
        }

        private func isUnmodifiedReturn(_ presses: Set<UIPress>) -> Bool {
            presses.contains { press in
                guard let key = press.key else { return false }
                let extras = key.modifierFlags.subtracting([.numericPad, .alphaShift])
                guard extras.isEmpty else { return false }
                return key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter
            }
        }

        private func fireReturn() {
            guard !isHandlingReturn else { return }
            isHandlingReturn = true
            onReturn()
            DispatchQueue.main.async { [weak self] in
                self?.isHandlingReturn = false
            }
        }
    }
}

struct AlertButtonStyle: ButtonStyle {
    enum Kind {
        case normal
        case highlighted
        /// Filled styling without becoming Return's default action.
        case filled
    }

    let kind: Kind

    private var isFilled: Bool {
        kind != .normal
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
        return configuration.label
            .font(isFilled ? DS.Font.controlEmphasis : DS.Font.body)
            .foregroundColor(isFilled ? .white : .accentColor)
            .padding(DS.Padding.s)
            .frame(maxWidth: .infinity)
            .background(isFilled ? Color.accentColor : Color.clear)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.accentColor, lineWidth: 1))
            // Needed so clear unfilled buttons hit-test across their interior, not just text/border.
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
