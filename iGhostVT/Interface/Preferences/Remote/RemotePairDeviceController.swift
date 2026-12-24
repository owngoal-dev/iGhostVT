//
//  RemotePairDeviceController.swift
//  iGhostVT
//

import UIKit

/// Takes the six digits another device shows. Pairing starts by itself with the sixth.
final class RemotePairDeviceController: SetupStepController, UITextFieldDelegate {
    private let host: DiscoveredRemoteHost
    private let field = UITextField()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var isPaired = false
    private var isPairing = false {
        didSet {
            field.textColor = isPairing ? .tertiaryLabel : .label
            spinner.alpha = isPairing ? 1 : 0
            if isPairing {
                spinner.startAnimating()
            } else {
                spinner.stopAnimating()
            }
        }
    }

    init(host: DiscoveredRemoteHost) {
        self.host = host
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        show(
            Step(
                symbol: "lock.iphone",
                title: String.localizedStringWithFormat(
                    NSLocalizedString("Pair with “%@”", comment: "Pairing sheet title; %@ is the other device"),
                    host.name
                ),
                message: String.localizedStringWithFormat(
                    NSLocalizedString(
                        "Enter the code shown on “%@”.",
                        comment: "Under the pairing code field; %@ is the other device"
                    ),
                    host.name
                ),
                content: makeEntry()
            ),
            canCancel: true
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isPaired {
            field.becomeFirstResponder()
        }
    }

    /// A table brings only the fields in its cells above the keyboard, and this one is in the header.
    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        super.scrollViewDidChangeAdjustedContentInset(scrollView)
        if field.isFirstResponder {
            scrollView.scrollRectToVisible(field.convert(field.bounds, to: scrollView), animated: false)
        }
    }

    private func makeEntry() -> UIView {
        field.placeholder = "000000"
        field.keyboardType = .numberPad
        field.textContentType = .oneTimeCode
        field.font = .monospacedSystemFont(ofSize: 34, weight: .semibold)
        field.textAlignment = .center
        field.backgroundColor = .secondarySystemBackground
        field.layer.cornerRadius = DS.Radius.l
        field.layer.cornerCurve = .continuous
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in self?.codeDidChange() }, for: .editingChanged)
        // Its place is always there: nothing moves when pairing begins.
        spinner.hidesWhenStopped = false
        spinner.alpha = 0
        let lineHeight = (field.font?.lineHeight ?? 0).rounded(.up)
        NSLayoutConstraint.activate([
            field.heightAnchor.constraint(equalToConstant: lineHeight + 2 * DS.Padding.m),
            spinner.heightAnchor.constraint(equalToConstant: 36),
        ])
        let entry = UIStackView(arrangedSubviews: [field, spinner])
        entry.axis = .vertical
        entry.spacing = DS.Padding.l
        return entry
    }

    /// The field keeps the keyboard while pairing, and takes nothing from it.
    func textField(_: UITextField, shouldChangeCharactersIn _: NSRange, replacementString _: String) -> Bool {
        !isPairing
    }

    private func codeDidChange() {
        let typed = field.text ?? ""
        let code = PairingCode.digits(in: typed)
        if code != typed {
            field.text = code
        }
        if code.count == RemoteAccess.pairingCodeLength {
            pair(with: code)
        }
    }

    private func pair(with code: String) {
        guard !isPairing else { return }
        isPairing = true
        Task { [weak self, host] in
            do {
                let paired = try await RemotePairingClient.pair(with: host, code: code)
                self?.showPaired(paired)
            } catch {
                self?.showFailure(error.localizedDescription)
            }
        }
    }

    private func showPaired(_ paired: PairedRemoteHost) {
        isPairing = false
        isPaired = true
        field.resignFirstResponder()
        showPaired(
            deviceName: paired.displayName,
            message: String(localized: "You can open terminals on it from New Tab.")
        )
    }

    /// The field takes the keyboard back once the alert is answered, for the next try.
    private func showFailure(_ message: String) {
        isPairing = false
        field.text = ""
        // The page may have been left meanwhile, and its window has other things on it.
        guard let window = view.window else { return }
        field.resignFirstResponder()
        AlertViewController(
            content: AlertContent(title: String(localized: "Unable to Pair"), message: message),
            actions: [AlertAction("Done", kind: .highlighted) { [weak self] in
                self?.field.becomeFirstResponder()
            }]
        ).present(in: window)
    }
}
