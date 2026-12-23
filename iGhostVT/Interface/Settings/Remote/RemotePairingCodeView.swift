import Combine
import SwiftUI
import UIKit

/// Host pairing flow: shows the active pairing code, countdown, paired confirmation, or expiry state.
struct RemotePairingCodeView: View {
    @ObservedObject var model: RemoteAccessModel
    var isPopover = false
    @Environment(\.dismiss) private var dismiss

    /// Timestamp when this code was issued; identifies newly paired devices even on re-pairing with the same ID.
    @State private var issuedAt = Date()
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        SetupStepContainer(
            isPopover: isPopover,
            showsCancel: model.status.pairingCode != nil && newlyPaired == nil,
        ) {
            page
        }
        .onAppear {
            issuedAt = Date()
            model.appear()
        }
        .onDisappear {
            if model.status.pairingCode != nil {
                model.endPairing()
            }
        }
        .onReceive(clock) { now = $0 }
    }

    @ViewBuilder
    private var page: some View {
        if let paired = newlyPaired {
            SetupPage.paired(
                deviceName: paired.name,
                message: String(localized: "It can open terminals on this device now."),
            ) { dismiss() }
        } else if let code = model.status.pairingCode {
            SetupPage(
                symbol: "lock.iphone",
                title: String(localized: "Pair New Device (title)"),
                message: String(localized: "Enter this code on the other device."),
            ) {
                codeView(code)
            }
        } else {
            SetupPage(
                symbol: "clock",
                tint: .secondary,
                title: String(localized: "Code Expired"),
                message: String(localized: "A code lasts two minutes and three tries."),
            ) {
                EmptyView()
            } footer: {
                SetupPrimaryButton(title: String(localized: "Get a New Code")) {
                    Task {
                        issuedAt = Date()
                        await model.beginPairing()
                    }
                }
            }
        }
    }

    private func codeView(_ code: String) -> some View {
        VStack(spacing: DS.Padding.l) {
            Text(spaced(code))
                .font(.system(size: isPopover ? 32 : 44, weight: .semibold, design: .monospaced))
                .padding(.vertical, DS.Padding.m)
                .frame(maxWidth: .infinity)
                .background(
                    Color(UIColor.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous)
                )
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            Text(statusLine)
                .font(DS.Font.detail)
                .foregroundColor(model.status.failedAttempts.isEmpty ? .secondary : .orange)
                .multilineTextAlignment(.center)
        }
    }

    /// The time left, and the last wrong try when there was one.
    private var statusLine: String {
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

    private func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return String(code.prefix(3)) + " " + String(code.suffix(3))
    }
}
