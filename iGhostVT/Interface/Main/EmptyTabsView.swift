//
//  EmptyTabsView.swift
//  iGhostVT
//

import SwiftUI

/// Empty-window placeholder; uses theme colors directly because the backdrop ignores system color scheme.
struct EmptyTabsView: View {
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(spacing: DS.Padding.l) {
            Text(verbatim: "❯")
                .font(DS.Font.heroPrompt)
                .foregroundColor(theme.foreground(for: colorScheme).opacity(0.7))
                .accessibilityHidden(true)
            Text("No Open Tabs")
                .font(DS.Font.title)
                .foregroundColor(theme.foreground(for: colorScheme))
        }
        .padding(DS.Padding.xl)
        // Greedy frame keeps the top bar's safe-area inset spanning the full terminal column.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if horizontalSizeClass == .regular {
                Text("OwnGoal Studio × AI")
                    .font(DS.Font.caption)
                    .foregroundColor(theme.foreground(for: colorScheme).opacity(0.4))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DS.Padding.xl)
                    .padding(.bottom, DS.Padding.xl)
            }
        }
    }
}
