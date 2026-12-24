//
//  MacSettingsControls.swift
//  iGhostVT
//

import SwiftUI

#if targetEnvironment(macCatalyst)

    // Mac-styled controls for Catalyst's iPad idiom, where SwiftUI Toggle renders as a switch and Menu as a bare button.

    /// Trailing-aligned label column beside a control, with details indented below.
    /// Defaults to `.center` alignment (for steppers/popups); pass `.firstTextBaseline` for multi-line controls.
    struct MacSettingsRow<Control: View, Details: View>: View {
        let label: LocalizedStringKey
        let labelWidth: CGFloat
        let alignment: VerticalAlignment
        @ViewBuilder let control: () -> Control
        @ViewBuilder let details: () -> Details

        /// `labelWidth` is narrower in a sheet, which can be no wider than
        /// the settings window it hangs from.
        init(
            _ label: LocalizedStringKey,
            labelWidth: CGFloat = Self.paneLabelWidth,
            alignment: VerticalAlignment = .center,
            @ViewBuilder control: @escaping () -> Control,
            @ViewBuilder details: @escaping () -> Details,
        ) {
            self.label = label
            self.labelWidth = labelWidth
            self.alignment = alignment
            self.control = control
            self.details = details
        }

        /// Wide enough for the longest label in any language the app
        /// ships; a longer one wraps rather than pushing the controls.
        static var paneLabelWidth: CGFloat {
            150
        }

        static var spacing: CGFloat {
            DS.Padding.m
        }

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.s) {
                HStack(alignment: alignment, spacing: Self.spacing) {
                    Text(label)
                        .multilineTextAlignment(.trailing)
                        .frame(width: labelWidth, alignment: .trailing)
                    control()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: DS.Padding.s) {
                    details()
                }
                .padding(.leading, labelWidth + Self.spacing)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    extension MacSettingsRow where Details == EmptyView {
        init(
            _ label: LocalizedStringKey,
            labelWidth: CGFloat = Self.paneLabelWidth,
            alignment: VerticalAlignment = .center,
            @ViewBuilder control: @escaping () -> Control,
        ) {
            self.init(label, labelWidth: labelWidth, alignment: alignment, control: control, details: { EmptyView() })
        }
    }

    /// The dim explanation under a row's controls.
    struct MacSettingsNote: View {
        let text: Text

        init(_ text: LocalizedStringKey) {
            self.text = Text(text)
        }

        @_disfavoredOverload
        init(_ text: String) {
            self.text = Text(verbatim: text)
        }

        var body: some View {
            text
                .font(DS.Font.detail)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A small round glyph button set after a line of text, the text's own
    /// size and on its baseline (the caller's `HStack` aligns them).
    struct MacInlineIconButton: View {
        let symbol: String
        let label: LocalizedStringKey
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .foregroundColor(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(label)
        }
    }

    extension View {
        /// The sheet as big as its content: a plain sheet on the Mac is a
        /// fixed form sheet much larger than a short list.
        @ViewBuilder
        func fittedSheet() -> some View {
            if #available(macCatalyst 18.0, *) {
                presentationSizing(.fitted)
            } else {
                self
            }
        }
    }

    /// A pane's body: rows top to bottom at the pane's margins, groups of
    /// rows parted by `Divider`s.
    struct MacSettingsForm<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.l) {
                content()
            }
            .padding(.horizontal, DS.Padding.xl)
            .padding(.vertical, DS.Padding.xl)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// Custom AppKit-style checkbox: `UISwitch` checkbox style throws in Catalyst's iPad idiom and SwiftUI `.checkbox` is AppKit-only.
    struct MacCheckbox: View {
        let title: String
        @Binding var isOn: Bool
        @Environment(\.isEnabled) private var isEnabled

        init(_ title: String, isOn: Binding<Bool>) {
            self.title = title
            _isOn = isOn
        }

        var body: some View {
            Button {
                isOn.toggle()
            } label: {
                HStack(spacing: DS.Padding.s) {
                    MacCheckboxBox(isOn: isOn)
                    Text(verbatim: title)
                        .foregroundColor(.primary)
                }
                .contentShape(Rectangle())
                // Drawn by hand, so it dims by hand as AppKit's does.
                .opacity(isEnabled ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(isOn ? Text("On") : Text("Off"))
        }
    }

    /// The box alone, for a table row that is itself the click target.
    struct MacCheckboxBox: View {
        let isOn: Bool

        /// 14 screen points, the size AppKit draws a regular checkbox — in
        /// the iPad idiom's 77% points.
        private static let side: CGFloat = 18
        private let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)

        var body: some View {
            ZStack {
                if isOn {
                    shape.fill(Color.accentColor)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                } else {
                    shape.fill(Color(.systemBackground))
                    shape.strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .shadow(color: .black.opacity(isOn ? 0.12 : 0.08), radius: 0.5, y: 0.5)
            .accessibilityHidden(true)
        }
    }

    /// Rounded popup-button label with value and up-down chevrons.
    struct MacPopupLabel: View {
        let title: String

        var body: some View {
            HStack(spacing: DS.Padding.s) {
                Text(verbatim: title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(.primary)
                Spacer(minLength: DS.Padding.s)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DS.Padding.m)
            .padding(.vertical, DS.Padding.xs + 2)
            .frame(maxWidth: 340, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
                    .fill(Color(.tertiarySystemFill)),
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous))
        }
    }

#endif
