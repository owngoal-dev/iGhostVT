//
//  GhosttyConfigurationView.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    /// Settings ▸ Ghostty Configuration: user custom lines and the final rendered config.
    struct GhosttyConfigurationView: View {
        var body: some View {
            Form {
                Section {
                    CustomConfigurationEditor()
                        .frame(minHeight: 120)
                } header: {
                    Text("Custom Configuration")
                        .font(DS.Font.caption)
                } footer: {
                    Text("Only new tabs load the changed configuration.")
                        .font(DS.Font.detail)
                }
                Section {
                    RenderedConfigurationView()
                        .listRowInsets(EdgeInsets())
                } header: {
                    Text("Configuration")
                        .font(DS.Font.caption)
                }
            }
            .navigationTitle("Ghostty Configuration")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
#endif

/// Monospace Ghostty config editor; straightens smart punctuation because `TextEditor` cannot disable it.
struct CustomConfigurationEditor: View {
    @AppStorage(GhosttyAppConfiguration.customConfigurationKey) private var customConfiguration = ""
    var inset: CGFloat = 0

    var body: some View {
        TextEditor(text: Binding(
            get: { customConfiguration },
            set: { customConfiguration = GhosttyAppConfiguration.straighteningPunctuation($0) },
        ))
        .font(.system(.footnote, design: .monospaced))
        #if !targetEnvironment(macCatalyst)
            .textInputAutocapitalization(.never)
        #endif
        .disableAutocorrection(true)
        .padding(inset)
        .overlay(alignment: .topLeading) {
            if customConfiguration.isEmpty {
                // Config syntax, not copy: identical on every locale.
                Text(verbatim: "cursor-style = bar\nfont-thicken = false")
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundColor(Color(.placeholderText))
                    // Matches UITextView's default textContainerInset so placeholder aligns with typed text.
                    .padding(.top, 8 + inset)
                    .padding(.leading, 5 + inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("Custom Configuration")
    }
}

/// Read-only preview of the generated Ghostty config for new tabs, refreshing on theme, font size, or custom-line changes.
struct RenderedConfigurationView: View {
    var scrollsLines = false

    @ObservedObject private var theme = AppTheme.shared
    @AppStorage(TerminalFontSize.key) private var terminalFontSize = TerminalFontSize.default
    @AppStorage(GhosttyAppConfiguration.customConfigurationKey) private var customConfiguration = ""
    @Environment(\.colorScheme) private var colorScheme

    private var renderedContents: String {
        _ = customConfiguration
        return GhosttyAppConfiguration.renderedConfig(for: colorScheme == .dark ? .dark : .light)
    }

    var body: some View {
        ConfigurationFileView(contents: renderedContents, scrollsLines: scrollsLines)
            // Reading `terminalFontSize` and `theme` forces SwiftUI to re-render when either changes.
            .id("\(terminalFontSize)-\(theme.selection.lightName ?? "")-\(theme.selection.darkName ?? "")")
    }
}

/// Monospace code-block viewer with a header strip (filename, line count, Copy) and horizontal scrolling.
struct ConfigurationFileView: View {
    let contents: String
    /// Scrolls lines under a fixed header (Mac pane); otherwise expands vertically inside the parent scroll view.
    var scrollsLines = false

    private var lines: [String] {
        var lines = contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Padding.s) {
                Image(systemName: "doc.text")
                    .font(DS.Font.captionEmphasis)
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
                Text(verbatim: "ghostty.conf")
                    .font(DS.Font.captionEmphasis)
                    .foregroundColor(.secondary)
                Text(String.localizedStringWithFormat(
                    NSLocalizedString("%lld lines", comment: "A line count"),
                    lines.count,
                ))
                .font(DS.Font.caption)
                .foregroundColor(Color.secondary.opacity(0.7))
                Spacer()
                // Keep label constant so swapping text doesn't shift height; CopiedIndicator confirms.
                Button(action: copy) {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(DS.Font.captionEmphasis)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .foregroundColor(.accentColor)
            }
            .padding(.horizontal, DS.Padding.m)
            .padding(.vertical, DS.Padding.s)
            .background(Color(.tertiarySystemFill))

            if scrollsLines {
                ScrollView(.vertical) { numberedLines(lines) }
            } else {
                numberedLines(lines)
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func numberedLines(_ lines: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: DS.Padding.m) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { index in
                        Text(verbatim: "\(index + 1)")
                            .foregroundColor(Color.secondary.opacity(0.5))
                    }
                }
                // Gutter numbers are noise for VoiceOver; the code lines carry the content.
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { index in
                        ConfigurationLine(text: lines[index])
                    }
                }
            }
            .font(.system(.footnote, design: .monospaced))
            .padding(DS.Padding.m)
        }
        .textSelection(.enabled)
    }

    private func copy() {
        UIPasteboard.general.string = contents
        CopiedIndicator.present(in: nil)
    }
}

private struct ConfigurationLine: View {
    let text: String

    var body: some View {
        if let separator = text.range(of: " = ") {
            (Text(verbatim: String(text[..<separator.lowerBound]))
                .foregroundColor(.accentColor)
                + Text(verbatim: " = ")
                .foregroundColor(.secondary)
                + Text(verbatim: String(text[separator.upperBound...]))
                .foregroundColor(.primary))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        } else {
            Text(verbatim: text)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}
