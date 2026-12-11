//
//  ThemeListView.swift
//  iGhostVT
//

import GhosttyTheme
import SwiftUI

/// Which appearance slot a picked theme lands in.
enum ThemeSlot {
    case light
    case dark

    var title: LocalizedStringKey {
        self == .light ? "Light Theme" : "Dark Theme"
    }

    var localizedTitle: String {
        self == .light ? String(localized: "Light Theme") : String(localized: "Dark Theme")
    }

    @MainActor
    var defaultName: String {
        self == .light ? AppTheme.defaultLightName : AppTheme.defaultDarkName
    }

    func selectedName(in selection: AppTheme.Selection) -> String? {
        self == .light ? selection.lightName : selection.darkName
    }

    @MainActor
    func effectiveName(in selection: AppTheme.Selection) -> String {
        selectedName(in: selection) ?? defaultName
    }

    @MainActor
    func select(_ name: String, in theme: AppTheme) {
        switch self {
        case .light: theme.selection.lightName = name
        case .dark: theme.selection.darkName = name
        }
    }

    /// Chosen theme name, or the default with a localized `(Default)` marker.
    @MainActor
    func label(in selection: AppTheme.Selection) -> String {
        if let chosen = selectedName(in: selection) {
            return chosen
        }
        return String(
            format: NSLocalizedString("%@ (Default)", comment: "Theme name plus the default marker"),
            defaultName,
        )
    }
}

#if !targetEnvironment(macCatalyst)
    struct ThemeListView: View {
        let slot: ThemeSlot
        @ObservedObject private var theme = AppTheme.shared
        @State private var searchText = ""
        @State private var showsAll = false

        /// Shortlist plus the slot's current pick until Show All; search covers the full catalog.
        private var themes: [GhosttyThemeDefinition] {
            let all = GhosttyThemeCatalog.allThemes
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            guard searchText.isEmpty else {
                return all.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
            }
            guard !showsAll else { return all }
            return all.filter { ThemeShortlist.names.contains($0.name) || $0.name == selectedName }
        }

        private var selectedName: String? {
            slot.selectedName(in: theme.selection)
        }

        var body: some View {
            List {
                ForEach(themes) { definition in
                    Button(action: { slot.select(definition.name, in: theme) }) {
                        HStack(spacing: DS.Padding.m) {
                            swatch(for: definition, isSelected: definition.name == selectedName)
                            Text(definition.name)
                                .font(DS.Font.body)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Spacer(minLength: DS.Padding.s)
                            paletteStrip(for: definition)
                        }
                    }
                    .modifier(SeparatorFromRowEdge())
                    .accessibilityAddTraits(definition.name == selectedName ? [.isSelected] : [])
                }
            }
            .searchable(text: $searchText)
            // A fixed inherited font makes the native search field taller.
            .font(nil)
            .navigationTitle(slot.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(showsAll ? LocalizedStringKey("Show Fewer") : LocalizedStringKey("Show All")) {
                        withAnimation { showsAll.toggle() }
                    }
                }
            }
        }

        private func swatch(for definition: GhosttyThemeDefinition, isSelected: Bool) -> some View {
            ZStack {
                RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
                    .fill(Color(hex: definition.background))
                    .frame(width: 34, height: 24)
                    .overlay {
                        RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.15),
                                lineWidth: isSelected ? 2 : 1,
                            )
                    }
                Text(verbatim: "$_")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: definition.foreground))
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .offset(x: 5, y: -5)
                }
            }
            // Selection reaches VoiceOver via the row's `.isSelected` trait.
            .accessibilityHidden(true)
        }

        /// Eight base ANSI colors (0–7), falling back to foreground so every strip keeps equal width.
        private func paletteStrip(for definition: GhosttyThemeDefinition) -> some View {
            HStack(spacing: 0) {
                ForEach(0 ..< 8, id: \.self) { index in
                    Color(hex: definition.palette[index] ?? definition.foreground)
                        .frame(width: 7)
                }
            }
            .frame(height: 14)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
            }
            .accessibilityHidden(true)
        }
    }

    /// Spans the separator across the full row content on iOS 16+.
    private struct SeparatorFromRowEdge: ViewModifier {
        func body(content: Content) -> some View {
            if #available(iOS 16.0, *) {
                content.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            } else {
                content
            }
        }
    }
#endif
