//
//  LicensesView.swift
//  iGhostVT
//

import SwiftUI

/// One bundled license row from `Licenses.json` (`Scripts/collect-licenses.py`).
struct LicenseEntry: Decodable, Identifiable {
    let name: String
    let version: String?
    /// A short identifier ("MIT", "Apache-2.0") the collector read off the
    /// text; "Other" when it recognised none.
    let license: String
    let url: String
    let text: String

    var id: String {
        "\(name)@\(version ?? "")"
    }

    var homepage: URL? {
        url.isEmpty ? nil : URL(string: url)
    }

    var licenseName: String {
        switch license {
        case "MIT": String(localized: "MIT License")
        case "Apache-2.0": String(localized: "Apache 2.0")
        default: license
        }
    }

    /// "MIT · 1.5.1" — the identifier, then the version when there is one.
    var summary: String {
        [license, version].compactMap(\.self).joined(separator: " · ")
    }

    /// Shortens 40-char commit hashes to 7 chars for list rows; detail view keeps full commit.
    var shortSummary: String {
        guard let version,
              version.count == 40,
              version.allSatisfy(\.isHexDigit)
        else { return summary }
        return [license, String(version.prefix(7))].joined(separator: " · ")
    }
}

enum LicenseCatalog {
    /// Bundled licenses in collector order; empty if the Collect Licenses phase did not run.
    static let entries: [LicenseEntry] = {
        guard let url = Bundle.main.url(forResource: "Licenses", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([LicenseEntry].self, from: data)
        else { return [] }
        return entries
    }()
}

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
