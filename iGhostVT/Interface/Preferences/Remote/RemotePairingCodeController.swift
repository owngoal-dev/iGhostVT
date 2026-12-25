//
//  RemotePairingCodeController.swift
//  iGhostVT
//

import Combine
import UIKit

/// Shows the code another device pairs with, until it has been used, has expired or the page is closed.
final class RemotePairingCodeController: SetupStepController {
    private enum Page: Equatable {
        case code(String)
        case expired
        case paired(String)
    }

    private let model: RemoteAccessModel
    private var subscriptions: Set<AnyCancellable> = []
    private var shownPage: Page?
    /// A device that pairs again keeps its id, so a new pairing is told by its time.
    private var issuedAt = Date()
    private var isAskingForCode = false
    private let statusLabel = StyledLabel(.detail, color: .secondaryLabel)

    init(model: RemoteAccessModel) {
        self.model = model
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        // The model says that it changes before it has.
        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.showStatus() }
            .store(in: &subscriptions)
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.appear()
    }

    /// A code nobody looks at any more is a way in left open.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if model.status.pairingCode != nil {
            model.endPairing()
        }
    }

    private func refresh() {
        let page: Page = if let device = newlyPaired {
            .paired(device.name)
        } else if let code = model.status.pairingCode {
            .code(code)
        } else {
            .expired
        }
        showStatus()
        guard page != shownPage else { return }
        shownPage = page
        switch page {
        case let .code(code):
            show(
                Step(
                    symbol: "lock.iphone",
                    title: String(localized: "Pair New Device (title)"),
                    message: String(localized: "Enter this code on the other device."),
                    content: makeCodeView(code)
                ),
                canCancel: true
            )
        case .expired:
            show(
                Step(
                    symbol: "clock",
                    tint: .secondaryLabel,
                    title: String(localized: "Code Expired"),
                    message: String(localized: "A code lasts two minutes and three tries."),
                    button: (String(localized: "Get a New Code"), { [weak self] in self?.askForCode() })
                ),
                canCancel: false
            )
        case let .paired(name):
            showPaired(
                deviceName: name,
                message: String(localized: "It can open terminals on this device now.")
            )
        }
    }

    private var newlyPaired: RemoteAccessStatus.Device? {
        // Whole seconds on the wire; a second's slack either way.
        model.status.devices
            .filter { $0.pairedAt.timeIntervalSince(issuedAt) > -1 }
            .max { $0.pairedAt < $1.pairedAt }
    }

    private func askForCode() {
        guard !isAskingForCode else { return }
        isAskingForCode = true
        issuedAt = Date()
        Task { [weak self, model] in
            await model.beginPairing()
            guard let self else { return }
            isAskingForCode = false
            if view.window == nil {
                model.endPairing()
            }
        }
    }

    private func makeCodeView(_ code: String) -> UIView {
        let label = UILabel()
        label.text = PairingCode.spaced(code)
        label.accessibilityLabel = code.map(String.init).joined(separator: " ")
        label.font = .monospacedSystemFont(ofSize: 44, weight: .semibold)
        label.adjustsFontSizeToFitWidth = true
        label.textAlignment = .center
        label.backgroundColor = .secondarySystemBackground
        label.layer.cornerRadius = DS.Radius.l
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.heightAnchor.constraint(
            equalToConstant: label.font.lineHeight.rounded(.up) + 2 * DS.Padding.m
        ).isActive = true
        let view = UIStackView(arrangedSubviews: [label, statusLabel])
        view.axis = .vertical
        view.spacing = DS.Padding.l
        return view
    }

    /// The time left, under the last wrong try when there was one.
    private func showStatus() {
        let now = Date()
        let left = PairingCode.timeLeft(until: model.status.pairingExpiresAt ?? now, from: now)
        let remaining = String.localizedStringWithFormat(
            NSLocalizedString("Expires in %lld:%02lld", comment: "Time left on a pairing code, minutes:seconds"),
            left.minutes,
            left.seconds
        )
        guard let last = model.status.failedAttempts.last else {
            statusLabel.text = remaining
            statusLabel.textColor = .secondaryLabel
            return
        }
        let wrong = String.localizedStringWithFormat(
            NSLocalizedString(
                "Wrong code from %1$@ (%2$lld of %3$lld tries)",
                comment: "A failed pairing try; %1$@ is the network address, then tries used and allowed"
            ),
            last.address,
            model.status.failedAttempts.count,
            RemoteAccess.pairingAttemptLimit
        )
        statusLabel.text = wrong + "\n" + remaining
        statusLabel.textColor = .systemOrange
    }
}
