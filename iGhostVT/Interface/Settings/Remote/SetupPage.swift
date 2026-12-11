import SwiftUI

/// iOS setup-style step page (symbol, title, explanation, middle content, bottom footer).
/// Uses compact popover sizing when `setupPageIsCompact` is true.
struct SetupPage<Content: View, Footer: View>: View {
    @Environment(\.setupPageIsCompact) private var isCompact
    let symbol: String
    var tint: Color = .accentColor
    let title: String
    let message: String
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    /// A setup page stays a column on a wide sheet, as the system's does.
    private static var columnWidth: CGFloat {
        480
    }

    var body: some View {
        if isCompact {
            compact
        } else {
            regular
        }
    }

    /// A popover's worth: the same parts at the sizes a Mac popover uses.
    private var compact: some View {
        VStack(spacing: DS.Padding.m) {
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .regular))
                .foregroundColor(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(DS.Font.title)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(DS.Font.detail)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            content()
            footer()
        }
        // Clear inherited popover anchor tint so prominent buttons keep system contrast.
        .foregroundColor(nil)
        .padding(DS.Padding.xl)
        .frame(width: 320)
    }

    private var regular: some View {
        VStack(spacing: 0) {
            // Centred in the height above the buttons, the way the
            // system's setup steps sit; a step taller than that scrolls.
            GeometryReader { proxy in
                ScrollView {
                    centredColumn(minHeight: proxy.size.height)
                }
            }
            VStack(spacing: DS.Padding.m) {
                footer()
            }
            .padding(.horizontal, DS.Padding.xl)
            .padding(.top, DS.Padding.s)
            .padding(.bottom, DS.Padding.l)
            .frame(maxWidth: Self.columnWidth)
        }
    }

    private func centredColumn(minHeight: CGFloat) -> some View {
        VStack(spacing: DS.Padding.l) {
            Image(systemName: symbol)
                .font(.system(size: 64, weight: .regular))
                .foregroundColor(tint)
                .frame(height: 76)
                .accessibilityHidden(true)
            Text(title)
                .font(DS.Font.heroTitle)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(DS.Font.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            content()
                .padding(.top, DS.Padding.l)
        }
        .padding(.horizontal, DS.Padding.xl)
        .padding(.vertical, DS.Padding.xl)
        .frame(maxWidth: Self.columnWidth)
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }
}

extension SetupPage where Footer == EmptyView {
    init(
        symbol: String,
        tint: Color = .accentColor,
        title: String,
        message: String,
        @ViewBuilder content: @escaping () -> Content,
    ) {
        self.init(symbol: symbol, tint: tint, title: title, message: message, content: content, footer: { EmptyView() })
    }
}

extension SetupPage where Content == EmptyView, Footer == SetupPrimaryButton {
    static func paired(
        deviceName: String,
        message: String,
        onDone: @escaping () -> Void,
    ) -> SetupPage {
        SetupPage(
            symbol: "checkmark.circle.fill",
            tint: .green,
            title: String.localizedStringWithFormat(
                NSLocalizedString("Paired with “%@”", comment: "%@ is the device that just paired"),
                deviceName,
            ),
            message: message,
        ) {
            EmptyView()
        } footer: {
            SetupPrimaryButton(title: String(localized: "Done"), action: onDone)
        }
    }
}

/// Hosts a setup step in a compact popover or a stack sheet with an optional Cancel button.
struct SetupStepContainer<Content: View>: View {
    let isPopover: Bool
    let showsCancel: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if isPopover {
            content().environment(\.setupPageIsCompact, true)
        } else {
            NavigationView {
                content()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            if showsCancel {
                                Button("Cancel") { dismiss() }
                            }
                        }
                    }
            }
            .navigationViewStyle(.stack)
        }
    }
}

/// The step's main button, full width at the bottom of a `SetupPage`; in
/// a popover, a regular default button.
struct SetupPrimaryButton: View {
    @Environment(\.setupPageIsCompact) private var isCompact
    let title: String
    let action: () -> Void

    var body: some View {
        if isCompact {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        } else {
            Button(action: action) {
                Text(title)
                    .font(DS.Font.controlEmphasis)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DS.Padding.xs)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
    }
}

extension EnvironmentValues {
    // Draws a `SetupPage` at popover size.
    @Entry var setupPageIsCompact: Bool = false
}
