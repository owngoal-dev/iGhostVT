//
//  PairDevicePopover.swift
//  iGhostVT
//

import AppKit

/// Takes the code another device shows, and pairs with it at the sixth digit.
final class PairDevicePopover: SetupPopover {
    var hostID: String {
        host.id
    }

    private let host: DiscoveredRemoteHost
    private let field = PairingCodeField()
    private let spinner = NSProgressIndicator()
    private var isPairing = false
    private var isPaired = false
    private weak var failure: SystemAlert?

    init(_ host: DiscoveredRemoteHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        field.onComplete = { [weak self] in self?.pair($0) }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        // Its place is kept: nothing moves when it comes.
        spinner.heightAnchor.constraint(equalToConstant: 28).isActive = true
        showPage(
            symbol: "lock.iphone",
            title: String.localizedStringWithFormat(
                NSLocalizedString("Pair with “%@”", comment: "Pairing sheet title; %@ is the other device"),
                host.name,
            ),
            message: String.localizedStringWithFormat(
                NSLocalizedString(
                    "Enter the code shown on “%@”.",
                    comment: "Under the pairing code field; %@ is the other device",
                ),
                host.name,
            ),
            content: [Self.digitBox(around: field), spinner],
        )
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if !isPaired {
            view.window?.makeFirstResponder(field)
        }
    }

    override func popoverDidClose(_ notification: Notification) {
        super.popoverDidClose(notification)
        failure?.close()
    }

    private func pair(_ code: String) {
        guard !isPairing else { return }
        isPairing = true
        field.isEnabled = false
        spinner.startAnimation(nil)
        let fallback = view.window?.parent
        Task {
            do {
                let paired = try await RemotePairingClient.pair(with: host, code: code)
                isPaired = true
                showPaired(
                    with: paired.displayName,
                    message: String(localized: "You can open terminals on it from New Tab."),
                )
            } catch {
                showFailure(error.localizedDescription, fallback: fallback)
            }
            spinner.stopAnimation(nil)
            isPairing = false
        }
    }

    /// The field takes the keyboard back once the alert is answered, for the next try.
    private func showFailure(_ message: String, fallback: NSWindow?) {
        field.clear()
        let alert = SystemAlert(
            verbatim: String(localized: "Unable to Pair"),
            message: message,
            actions: [AlertAction("Done", isDefault: true) { [weak self] in
                guard let self else { return }
                field.isEnabled = true
                view.window?.makeFirstResponder(field)
            }],
        )
        failure = alert
        // On the popover itself: a sheet on the window it hangs from closes it.
        alert.present(in: view.window?.isVisible == true ? view.window : fallback)
    }
}

private final class PairingCodeField: NSTextField, NSTextFieldDelegate {
    /// Six digits are in.
    var onComplete: (String) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        alignment = .center
        font = .monospacedSystemFont(ofSize: 22, weight: .semibold)
        placeholderAttributedString = {
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            return NSAttributedString(string: "000000", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: NSColor.placeholderTextColor,
                .paragraphStyle: centered,
            ])
        }()
        contentType = .oneTimeCode
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func clear() {
        abortEditing()
        stringValue = ""
    }

    func controlTextDidChange(_: Notification) {
        let digits = String(stringValue.filter(\.isNumber).prefix(RemoteAccess.pairingCodeLength))
        if digits != stringValue {
            stringValue = digits
        }
        if digits.count == RemoteAccess.pairingCodeLength {
            onComplete(digits)
        }
    }
}
