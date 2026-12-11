//
//  SettingsValueRow.swift
//  iGhostVT
//

import SwiftUI

/// A labelled row with its value trailing in secondary (or warning red) color.
struct SettingsValueRow: View {
    let title: LocalizedStringKey
    let value: String
    var isWarning = false
    var lineLimit: Int?

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: DS.Padding.m)
            Text(value)
                .foregroundColor(isWarning ? .red : .secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(lineLimit)
        }
    }
}
