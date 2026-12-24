//
//  PairingCodePopover.swift
//  iGhostVT
//

import AppKit
import Combine

/// Shows the code another device pairs with, until one has or the code runs out. Closing it ends the code.
final class PairingCodePopover: SetupPopover {
    private enum Page: Equatable {
        case code(String)
        case expired
        case paired(String)
    }

    private let model: RemoteAccessModel
    /// Tells a device that has just paired from one that was there, even when the same one pairs again.
    private var issuedAt = Date()
    private var page: Page?
    private let status = WrappingLabel(.detail)
    private var changes: Set<AnyCancellable> = []

    init(_ model: RemoteAccessModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        status.alignment = .center
        status.preferredMaxLayoutWidth = 210
        update()
        model.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &changes)
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.update() }
            .store(in: &changes)
    }

    override func popoverDidClose(_ notification: Notification) {
        changes = []
        if model.status.pairingCode != nil {
            model.endPairing()
        }
        super.popoverDidClose(notification)
    }

    private func update() {
        let page: Page = if let paired = newlyPaired {
            .paired(paired.name)
        } else if let code = model.status.pairingCode {
            .code(code)
        } else {
            .expired
        }
        let line = statusLine
        if line != status.stringValue {
            status.stringValue = line
            status.textColor = model.status.failedAttempts.isEmpty ? .secondaryLabelColor : .systemOrange
            if page == self.page {
                fit()
            }
        }
        guard page != self.page else { return }
        self.page = page
        switch page {
        case let .paired(name):
            showPaired(with: name, message: String(localized: "It can open terminals on this device now."))
        case let .code(code):
            showPage(
                symbol: "lock.iphone",
                title: String(localized: "Pair New Device (title)"),
                message: String(localized: "Enter this code on the other device."),
                content: [Self.digitBox(around: digits(code)), status],
            )
        case .expired:
            showPage(
                symbol: "clock",
                tint: .secondaryLabelColor,
                title: String(localized: "Code Expired"),
                message: String(localized: "A code lasts two minutes and three tries."),
                button: .push("Get a New Code") { [weak self] in self?.renew() },
            )
        }
    }

    private func renew() {
        issuedAt = Date()
        Task {
            await model.beginPairing()
            // Closed meanwhile: nobody is left to read the code out.
            if !isOpen {
                model.endPairing()
            }
        }
    }

    private func digits(_ code: String) -> NSView {
        let label = StyledLabel(.code)
        label.font = .monospacedSystemFont(ofSize: 25, weight: .semibold)
        label.alignment = .center
        // A right-to-left language would swap the two halves.
        label.baseWritingDirection = .leftToRight
        label.stringValue = code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
        // Digit by digit.
        label.setAccessibilityValue(code.map(String.init).joined(separator: " "))
        return label
    }

    /// The time left, and the last wrong try when there was one.
    private var statusLine: String {
        let now = Date()
        let seconds = max(0, Int((model.status.pairingExpiresAt ?? now).timeIntervalSince(now)))
        let remaining = String.localizedStringWithFormat(
            NSLocalizedString("Expires in %lld:%02lld", comment: "Time left on a pairing code, minutes:seconds"),
            seconds / 60,
            seconds % 60,
        )
        guard let last = model.status.failedAttempts.last else { return remaining }
        let wrong = String.localizedStringWithFormat(
            NSLocalizedString(
                "Wrong code from %1$@ (%2$lld of %3$lld tries)",
                comment: "A failed pairing try; %1$@ is the network address, then tries used and allowed",
            ),
            last.address,
            model.status.failedAttempts.count,
            RemoteAccess.pairingAttemptLimit,
        )
        return wrong + "\n" + remaining
    }

    private var newlyPaired: RemoteAccessStatus.Device? {
        // Whole seconds on the wire; a second's slack either way.
        model.status.devices
            .filter { $0.pairedAt.timeIntervalSince(issuedAt) > -1 }
            .max { $0.pairedAt < $1.pairedAt }
    }
}
