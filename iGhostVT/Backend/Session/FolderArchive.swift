import Foundation

/// An upload carries one file, so a folder goes to a remote tab as a zip archive of it.
enum FolderArchive {
    /// `files` with an archive in each folder's place, made in `directory`.
    static func replacingFolders(in files: [URL], archivingIn directory: URL) async throws -> [URL] {
        guard files.contains(where: \.hasDirectoryPath) else { return files }
        return try await Task.detached(priority: .userInitiated) {
            try files.enumerated().map { index, file in
                guard file.hasDirectoryPath else { return file }
                // Two folders may share a name.
                let parent = directory.appendingPathComponent(String(index), isDirectory: true)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                return try archive(of: file, in: parent)
            }
        }.value
    }

    private static func archive(of folder: URL, in directory: URL) throws -> URL {
        let copy = directory.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: copy)
        try replaceLinks(in: copy, copiedFrom: folder)

        let archive = directory.appendingPathComponent(folder.lastPathComponent + ".zip")
        var coordinationError: NSError?
        var result = Result<Void, Error>.success(())
        NSFileCoordinator().coordinate(readingItemAt: copy, options: .forUploading, error: &coordinationError) { zip in
            result = Result { try FileManager.default.copyItem(at: zip, to: archive) }
        }
        if let coordinationError {
            throw coordinationError
        }
        try result.get()
        return archive
    }

    /// The system archives no folder with a symbolic link in it, as most projects have: a link to a file becomes the
    /// file, any other is left out.
    private static func replaceLinks(in copy: URL, copiedFrom folder: URL) throws {
        guard let paths = FileManager.default.enumerator(atPath: copy.path) else { return }
        let links = paths.compactMap { $0 as? String }.filter { path in
            (try? FileManager.default.destinationOfSymbolicLink(atPath: copy.appendingPathComponent(path).path)) != nil
        }
        for path in links {
            let link = copy.appendingPathComponent(path)
            try FileManager.default.removeItem(at: link)
            let target = folder.appendingPathComponent(path).resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                try FileManager.default.copyItem(at: target, to: link)
            }
        }
    }
}
