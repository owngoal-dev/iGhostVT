//
//  LicensesView.swift
//  iGhostVT
//

import SwiftUI

#if !targetEnvironment(macCatalyst)
    struct LicensesView: View {
        @State private var sectionInset = DS.Padding.l

        var body: some View {
            GeometryReader { listGeometry in
                Form {
                    Section {
                        if LicenseCatalog.entries.isEmpty {
                            Text("No license information is available.")
                                .font(DS.Font.detail)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(LicenseCatalog.entries) { entry in
                                NavigationLink {
                                    LicenseTextView(entry: entry)
                                } label: {
                                    LicenseRow(entry: entry)
                                }
                                // Component names are catalog data, spoken verbatim.
                                .accessibilityLabel(Text(verbatim: entry.name))
                                .accessibilityValue(entry.licenseName)
                            }
                        }
                    } header: {
                        // Widths preserve the side inset during a navigation transition;
                        // a frame's origin also includes the page's animated movement.
                        GeometryReader { geometry in
                            let inset = (listGeometry.size.width - geometry.size.width) / 2
                            Color.clear
                                .onAppear { sectionInset = inset }
                                .onChange(of: inset) { sectionInset = $0 }
                        }
                        .frame(height: sectionInset)
                        .listRowInsets(EdgeInsets())
                    } footer: {
                        Color.clear
                            .frame(height: sectionInset)
                            .listRowInsets(EdgeInsets())
                    }
                }
            }
            .environment(\.defaultMinListHeaderHeight, 0)
            .navigationTitle("Licenses")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private struct LicenseRow: View {
        let entry: LicenseEntry

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.xs) {
                Text(verbatim: entry.name)
                Text(verbatim: entry.licenseName)
                    .foregroundColor(.secondary)
            }
        }
    }
#endif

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
