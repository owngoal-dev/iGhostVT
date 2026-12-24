import SwiftUI
import UIKit

/// Client pairing flow: enters the host's 6-digit code and automatically starts pairing on the sixth digit.
struct RemotePairDeviceView: View {
    let host: DiscoveredRemoteHost
    var isPopover = false
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var isPairing = false
    @State private var paired: PairedRemoteHost?
    @State private var window: UIWindow?
    @FocusState private var isCodeFocused: Bool

    var body: some View {
        SetupStepContainer(isPopover: isPopover, showsCancel: paired == nil) {
            page
        }
        .background(WindowReader(window: $window))
        .onAppear {
            isCodeFocused = true
        }
    }

    @ViewBuilder
    private var page: some View {
        if let paired {
            SetupPage.paired(
                deviceName: paired.displayName,
                message: String(localized: "You can open terminals on it from New Tab."),
            ) { dismiss() }
        } else {
            SetupPage(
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
            ) {
                entry
            }
        }
    }

    private var entry: some View {
        VStack(spacing: DS.Padding.l) {
            TextField("000000", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: isPopover ? 28 : 34, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .focused($isCodeFocused)
                .padding(.vertical, DS.Padding.m)
                .background(
                    Color(UIColor.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous)
                )
                .disabled(isPairing)
                .onChange(of: code) { value in
                    let digits = String(value.filter(\.isNumber).prefix(RemoteAccess.pairingCodeLength))
                    if digits != value {
                        code = digits
                    } else if digits.count == RemoteAccess.pairingCodeLength {
                        pair()
                    }
                }
            ProgressView()
                .opacity(isPairing ? 1 : 0)
                .frame(minHeight: 36)
        }
    }

    private func pair() {
        guard code.count == RemoteAccess.pairingCodeLength, !isPairing else { return }
        isPairing = true
        Task {
            do {
                paired = try await RemotePairingClient.pair(with: host, code: code)
            } catch {
                code = ""
                showFailure(error.localizedDescription)
            }
            isPairing = false
        }
    }

    /// The field takes the keyboard back once the alert is answered, for
    /// the next try.
    private func showFailure(_ message: String) {
        isCodeFocused = false
        let alert = AlertViewController(
            content: AlertViewController.Content(title: String(localized: "Unable to Pair"), message: message),
            actions: [AlertAction("Done", kind: .highlighted) { isCodeFocused = true }],
        )
        alert.present(in: window)
    }
}
