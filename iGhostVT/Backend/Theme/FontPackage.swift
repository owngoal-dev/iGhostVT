//
//  FontPackage.swift
//  iGhostVT
//

import CoreText
import Foundation

/// A terminal font as it is installed: a `.igvtfont` folder of font files with a `manifest.plist` that names them.
struct FontPackage {
    static let fileExtension = "igvtfont"
    static let manifestName = "manifest.plist"

    struct Invalid: Error, CustomStringConvertible {
        let description: String
    }

    /// The family every file was found to have. It goes into the configuration, so the manifest's word is not enough.
    let family: String
    let files: [URL]

    private struct Format: Decodable {
        let version: Int

        enum CodingKeys: String, CodingKey {
            case version = "FormatVersion"
        }
    }

    private struct Manifest: Decodable {
        let identifier: String
        let family: String
        let version: String
        let files: [String]

        enum CodingKeys: String, CodingKey {
            case identifier = "Identifier"
            case family = "Family"
            case version = "Version"
            case files = "Files"
        }
    }

    init(at folder: URL, manifest data: Data) throws {
        // Read by itself: a later format may have changed everything else.
        let format = try PropertyListDecoder().decode(Format.self, from: data).version
        guard format == 1 else {
            throw Invalid(description: "its format is \(format), and this app reads 1")
        }
        let manifest = try PropertyListDecoder().decode(Manifest.self, from: data)
        guard manifest.identifier == folder.deletingPathExtension().lastPathComponent else {
            throw Invalid(description: "its Identifier is not its name")
        }
        guard !manifest.files.isEmpty else {
            throw Invalid(description: "it lists no Files")
        }
        files = try manifest.files.map { name in
            guard !name.contains("/"), !name.contains("..") else {
                throw Invalid(description: "\(name.debugDescription) is not the name of a file in it")
            }
            let file = folder.appendingPathComponent(name)
            let families = Self.families(in: file)
            guard !families.isEmpty else {
                throw Invalid(description: "\(name) is missing or is no font")
            }
            guard families == [manifest.family] else {
                throw Invalid(description: "\(name) holds \(families.sorted()), not \(manifest.family.debugDescription)")
            }
            return file
        }
        family = manifest.family
    }

    private static func families(in file: URL) -> Set<String> {
        let fonts = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
        return Set(fonts.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String })
    }

    /// For this process alone, all of the files or none.
    func register() throws {
        for (index, file) in files.enumerated() {
            var error: Unmanaged<CFError>?
            guard CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) else {
                Self.unregister(files[..<index])
                throw error?.takeRetainedValue() ?? Invalid(description: "\(file.lastPathComponent) was not registered")
            }
        }
    }

    func unregister() {
        Self.unregister(files[...])
    }

    private static func unregister(_ files: ArraySlice<URL>) {
        for file in files {
            CTFontManagerUnregisterFontsForURL(file as CFURL, .process, nil)
        }
    }
}
