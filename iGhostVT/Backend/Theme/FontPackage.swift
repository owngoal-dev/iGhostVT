//
//  FontPackage.swift
//  iGhostVT
//

import CoreText
import Foundation

/// A terminal font as it is installed: a `.igvtfont` folder of font files with a `manifest.plist` that names them.
struct FontPackage: Equatable {
    static let fileExtension = "igvtfont"
    static let manifestName = "manifest.plist"
    static let licenseName = "LICENSE.txt"

    enum Invalid: Error, Equatable {
        case newerFormat(Int)
        /// The reason is for the log.
        case damaged(String)
    }

    let folder: URL
    let identifier: String
    /// The family every file was found to have. It goes into the configuration as it is, on one line.
    let family: String
    let version: String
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
        let manifest: Manifest
        do {
            // Read by itself: a later format may have changed everything else.
            let format = try PropertyListDecoder().decode(Format.self, from: data).version
            guard format == 1 else { throw Invalid.newerFormat(format) }
            manifest = try PropertyListDecoder().decode(Manifest.self, from: data)
        } catch let error as DecodingError {
            throw Invalid.damaged("its manifest does not read: \(error)")
        }
        guard Self.isName(manifest.identifier) else {
            throw Invalid.damaged("\(manifest.identifier.debugDescription) cannot be its name")
        }
        guard manifest.family.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw Invalid.damaged("\(manifest.family.debugDescription) cannot be a Family")
        }
        guard !manifest.files.isEmpty else {
            throw Invalid.damaged("it lists no Files")
        }
        self.folder = folder
        identifier = manifest.identifier
        version = manifest.version
        files = try manifest.files.map { name in
            guard Self.isName(name) else {
                throw Invalid.damaged("\(name.debugDescription) is not the name of a file in it")
            }
            let file = folder.appendingPathComponent(name)
            let families = Self.isFile(file) ? Self.families(in: file) : []
            guard !families.isEmpty else {
                throw Invalid.damaged("\(name) is missing or is no font")
            }
            guard families == [manifest.family] else {
                throw Invalid.damaged("\(name) holds \(families.sorted()), not \(manifest.family.debugDescription)")
            }
            return file
        }
        family = manifest.family
    }

    /// Of something right in its folder.
    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("..")
    }

    /// A file itself: a symbolic link could name anything on the device.
    static func isFile(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeRegular
    }

    private static func families(in file: URL) -> Set<String> {
        let fonts = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? []
        return Set(fonts.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String })
    }

    /// What its first file can draw. The others are further styles of the family.
    var characters: CharacterSet {
        let fonts = CTFontManagerCreateFontDescriptorsFromURL(files[0] as CFURL) as? [CTFontDescriptor] ?? []
        guard let font = fonts.first else { return CharacterSet() }
        return CTFontCopyCharacterSet(CTFontCreateWithFontDescriptor(font, 0, nil)) as CharacterSet
    }

    /// For this process alone, all of the files or none.
    func register() throws {
        // CoreText does not let go of a file that is already deleted, as when `dpkg` removes a package, and would
        // refuse the next one at its path.
        unregister()
        for (index, file) in files.enumerated() {
            var error: Unmanaged<CFError>?
            guard CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) else {
                Self.unregister(files[..<index])
                throw error?.takeRetainedValue() ?? Invalid.damaged("\(file.lastPathComponent) was not registered")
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
