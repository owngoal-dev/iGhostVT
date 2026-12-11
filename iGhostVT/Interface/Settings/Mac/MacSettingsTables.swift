//
//  MacSettingsTables.swift
//  iGhostVT
//

import SwiftUI

#if targetEnvironment(macCatalyst)

    /// Bordered Mac-style table container on `systemBackground`.
    struct MacTableFrame<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
                        .strokeBorder(Color(.separator), lineWidth: 1),
                )
        }
    }

    /// Alternating row fill for Mac settings tables.
    enum MacTableStripe {
        static func color(_ index: Int) -> Color {
            index.isMultiple(of: 2) ? .clear : Color(.secondarySystemBackground).opacity(0.6)
        }
    }

    /// Table of shortcuts grouped by menu section; unchecked keys pass through to the terminal.
    struct MacShortcutsPane: View {
        @StateObject private var model = MacShortcutsModel()

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.m) {
                MacTableFrame {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(ShortcutGroup.allCases, id: \.self) { group in
                                Text(group.title)
                                    .font(DS.Font.captionEmphasis)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, DS.Padding.m)
                                    .padding(.top, DS.Padding.m)
                                    .padding(.bottom, DS.Padding.xs)
                                let shortcuts = KeyShortcuts.listed(in: group)
                                ForEach(Array(shortcuts.enumerated()), id: \.element.id) { index, shortcut in
                                    row(shortcut)
                                        .background(MacTableStripe.color(index))
                                }
                            }
                        }
                        .padding(.bottom, DS.Padding.s)
                    }
                }
                HStack(alignment: .top, spacing: DS.Padding.m) {
                    status
                    Spacer(minLength: DS.Padding.m)
                    Button("Restore Defaults") {
                        model.restoreDefaults()
                    }
                }
            }
            .padding(DS.Padding.xl)
            .onAppear {
                model.refreshTakenKeys()
            }
            .onReceive(NotificationCenter.default.publisher(for: MacShortcutsModel.appBecameActive)) { _ in
                model.refreshTakenKeys()
            }
            .onDisappear {
                model.stopRecording()
            }
        }

        @ViewBuilder
        private var status: some View {
            if let notice = model.notice {
                HStack(alignment: .firstTextBaseline, spacing: DS.Padding.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.yellow)
                    Text(verbatim: notice)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(DS.Font.detail)
            } else if let recording = model.recording {
                Text("Press the keys for “\(recording.title)”. Escape cancels.")
                    .font(DS.Font.detail)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MacSettingsNote("Click keys to change them.")
            }
        }

        private func row(_ shortcut: KeyShortcut) -> some View {
            let isOn = shortcut.isEnabled
            return HStack(spacing: DS.Padding.m) {
                Button {
                    model.toggle(shortcut)
                } label: {
                    HStack(spacing: DS.Padding.m) {
                        MacCheckboxBox(isOn: isOn)
                        Text(shortcut.title)
                            .foregroundColor(.primary)
                        Spacer(minLength: DS.Padding.m)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
                if shortcut.isCustomized {
                    MacInlineIconButton(symbol: "arrow.uturn.backward", label: "Restore Default") {
                        model.restoreDefault(shortcut)
                    }
                }
                if let warning = model.warning(for: shortcut) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.yellow)
                        .help(warning)
                        .accessibilityLabel(Text(verbatim: warning))
                }
                keys(of: shortcut, isOn: isOn)
            }
            .padding(.horizontal, DS.Padding.m)
            .padding(.vertical, DS.Padding.xs)
        }

        private func keys(of shortcut: KeyShortcut, isOn: Bool) -> some View {
            let isRecording = model.isRecording(shortcut)
            let shape = RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
            return Button {
                model.record(shortcut)
            } label: {
                Text(verbatim: isRecording ? String(localized: "Type Shortcut") : shortcut.display)
                    .font(.system(.body, design: .rounded))
                    .foregroundColor(isRecording ? .accentColor : isOn ? .primary : .secondary)
                    .padding(.horizontal, DS.Padding.s)
                    .padding(.vertical, 2)
                    .frame(minWidth: 56)
                    .background(shape.fill(Color.primary.opacity(0.06)))
                    .overlay(shape.strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(shortcut.title) \(shortcut.display)"))
        }
    }

    /// Master-detail license browser for the Mac About pane.
    struct MacLicensesBrowser: View {
        @State private var selectedID: String? = LicenseCatalog.entries.first?.id

        var body: some View {
            let entries = LicenseCatalog.entries
            if entries.isEmpty {
                Text("No license information is available.")
                    .font(DS.Font.detail)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: DS.Padding.m) {
                    MacTableFrame {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                    row(entry, index: index)
                                }
                            }
                        }
                    }
                    .frame(width: 210)
                    MacTableFrame {
                        if let entry = entries.first(where: { $0.id == selectedID }) {
                            LicenseTextView(entry: entry)
                                .id(entry.id)
                        }
                    }
                }
            }
        }

        private func row(_ entry: LicenseEntry, index: Int) -> some View {
            let isSelected = entry.id == selectedID
            return Button {
                selectedID = entry.id
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name)
                        .lineLimit(1)
                    Text(verbatim: entry.shortSummary)
                        .font(DS.Font.caption)
                        .opacity(0.7)
                        .lineLimit(1)
                }
                .foregroundColor(isSelected ? .white : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Padding.m)
                .padding(.vertical, DS.Padding.xs + 2)
                .background(isSelected ? Color.accentColor : MacTableStripe.color(index))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: entry.name))
            .accessibilityValue(entry.shortSummary)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        }
    }

    /// Mac pane for editing custom Ghostty lines and previewing the rendered config.
    struct MacConfigurationPane: View {
        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.m) {
                Text("Custom Configuration")
                    .font(DS.Font.labelEmphasis)
                MacTableFrame {
                    CustomConfigurationEditor(inset: DS.Padding.xs)
                }
                .frame(height: 110)
                MacSettingsNote("Only new tabs load the changed configuration.")
                MacTableFrame {
                    RenderedConfigurationView(scrollsLines: true)
                }
            }
            .padding(DS.Padding.xl)
        }
    }

#endif
