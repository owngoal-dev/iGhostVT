//
//  LicensesView.swift
//  iGhostVT
//

import SwiftUI

/// Full selectable license text wrapped to the container width.
struct LicenseTextView: View {
    let entry: LicenseEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Padding.l) {
                VStack(alignment: .leading, spacing: DS.Padding.xs) {
                    Text(verbatim: entry.name)
                        .font(DS.Font.title)
                    Text(verbatim: entry.summary)
                        .font(DS.Font.detail)
                        .foregroundColor(.secondary)
                    if let homepage = entry.homepage {
                        Link(destination: homepage) {
                            Text(verbatim: homepage.absoluteString)
                                .font(DS.Font.detail)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                Text(verbatim: entry.text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Padding.l)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(Text(verbatim: entry.name))
        .navigationBarTitleDisplayMode(.inline)
    }
}
