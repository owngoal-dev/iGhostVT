import Darwin
import Foundation

/// Resumable per-file upload store (`iGhostVTOperation.uploadFile`), confined to the io control queue.
/// Subdirectories are chowned to the session user, so everything below `rootPath` is accessed only via fd + `O_NOFOLLOW`.
final class FileUploadStore {
    struct Begun {
        var id: UInt64
        var path: String
    }

    private final class Upload {
        let descriptor: Int32
        let path: String
        let name: String
        let size: UInt64
        var received: UInt64 = 0
        var lastProgress = Date()

        init(descriptor: Int32, path: String, name: String, size: UInt64) {
            self.descriptor = descriptor
            self.path = path
            self.name = name
            self.size = size
        }
    }

    private struct Finished {
        var size: UInt64
        var path: String
        var name: String
    }

    private var uploads: [UInt64: Upload] = [:]
    private var finished: [UInt64: Finished] = [:]
    private var finishedOrder: [UInt64] = []
    private var expiry: DispatchSourceTimer?
    private let queue: DispatchQueue

    private static let idleLifetime: TimeInterval = 15 * 60
    private static let fileLifetime: TimeInterval = 24 * 60 * 60
    private static let reservedByteCount: UInt64 = 1 << 30
    private static let maximumRemovalDepth = 16

    var isEmpty: Bool {
        uploads.isEmpty
    }

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    private static var rootPath: String {
        #if os(macOS)
            (NSTemporaryDirectory() as NSString).appendingPathComponent("ighostvt-upload")
        #else
            RuntimeEnvironment.resolve(RuntimeEnvironment.bootstrapPath("/var/lib/ighostvt/upload"))
        #endif
    }

    private static func openRoot() -> Int32? {
        let root = ConfinedFile.openDirectory(rootPath)
        guard root >= 0 else { return nil }
        var info = stat()
        guard fstat(root, &info) == 0, info.st_uid == geteuid(), ConfinedFile.isPrivate(root) else {
            DaemonFileLog.log("upload refused: \(rootPath) is not this process's own")
            close(root)
            return nil
        }
        // Traversable by the session user while writable only by this process.
        fchmod(root, 0o755)
        return root
    }

    func begin(name rawName: String, size: UInt64, requestedID: UInt64?) -> Result<Begun, iGhostVTFailure> {
        let name = Self.safeName(rawName)
        if let requestedID,
           let existing = uploads[requestedID].map({ ($0.name, $0.size, $0.path) })
           ?? finished[requestedID].map({ ($0.name, $0.size, $0.path) })
        {
            guard existing.0 == name, existing.1 == size else {
                return .failure(iGhostVTFailure(.invalidRequest, "That upload id is in use."))
            }
            return .success(Begun(id: requestedID, path: existing.2))
        }
        guard size <= iGhostVTProtocol.maximumUploadByteCount else {
            return .failure(iGhostVTFailure(.invalidRequest, "The file is larger than the host accepts."))
        }
        guard uploads.count < iGhostVTProtocol.maximumPendingUploadCount else {
            return .failure(iGhostVTFailure(.operationFailed, "Too many files are being copied to the host at once."))
        }
        guard let root = Self.openRoot() else {
            return .failure(iGhostVTFailure(.operationFailed, "The host has no safe folder to receive the file in."))
        }
        defer { close(root) }
        guard let rootKernelPath = Self.kernelPath(of: root) else {
            return .failure(iGhostVTFailure(.operationFailed, "The host could not name its upload folder."))
        }
        sweep(root)
        var volume = statfs()
        if fstatfs(root, &volume) == 0 {
            let free = UInt64(volume.f_bavail) * UInt64(volume.f_bsize)
            guard free > Self.reservedByteCount, size <= free - Self.reservedByteCount else {
                return .failure(iGhostVTFailure(.operationFailed, "The other device does not have enough free space."))
            }
        }

        var id = requestedID ?? 0
        var directoryName = ""
        while true {
            if requestedID == nil {
                id = UInt64.random(in: 1 ... .max)
            }
            directoryName = String(id, radix: 16)
            if mkdirat(root, directoryName, 0o700) == 0 {
                break
            }
            guard errno == EEXIST, requestedID == nil else {
                return .failure(iGhostVTFailure(.invalidRequest, "That upload id is in use."))
            }
        }
        let directory = openat(root, directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            unlinkat(root, directoryName, AT_REMOVEDIR)
            return .failure(iGhostVTFailure(.operationFailed, "The host could not make a folder for the file."))
        }
        defer { close(directory) }
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            let reason = String(cString: strerror(errno))
            unlinkat(root, directoryName, AT_REMOVEDIR)
            return .failure(iGhostVTFailure(.operationFailed, "The host could not create the file: \(reason)."))
        }
        if let credentials = ShellLaunch.sessionCredentials {
            fchown(descriptor, credentials.uid, credentials.gid)
            fchown(directory, credentials.uid, credentials.gid)
        }
        fchmod(directory, 0o755)
        let path = rootKernelPath + "/" + directoryName + "/" + name
        uploads[id] = Upload(descriptor: descriptor, path: path, name: name, size: size)
        armExpiry()
        if size == 0 {
            finish(id)
        }
        DaemonFileLog.log("upload \(directoryName) began: \(size) byte(s) as \(name)")
        return .success(Begun(id: id, path: path))
    }

    func received(_ id: UInt64) -> UInt64? {
        uploads[id]?.received ?? finished[id]?.size
    }

    /// Accepts overlapping retransmissions (skipping already-written bytes) and rejects holes or out-of-range offsets.
    func write(_ id: UInt64, offset: UInt64, data: Data) -> Result<UInt64, iGhostVTReplyCode> {
        let count = UInt64(data.count)
        guard let upload = uploads[id] else {
            // Subtract rather than add so untrusted client offsets cannot overflow.
            if let done = finished[id], offset <= done.size, count <= done.size - offset {
                return .success(done.size)
            }
            return .failure(.unknownSession)
        }
        guard offset <= upload.received, count <= upload.size - offset else {
            return .failure(.invalidRequest)
        }
        let end = offset + count
        guard end > upload.received else {
            return .success(upload.received)
        }
        let skip = Int(upload.received - offset)
        let written = data.withUnsafeBytes { buffer -> Bool in
            var done = skip
            while done < buffer.count {
                let result = pwrite(
                    upload.descriptor,
                    buffer.baseAddress! + done,
                    buffer.count - done,
                    off_t(offset) + off_t(done),
                )
                if result < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return false
                }
                done += result
            }
            return true
        }
        guard written else {
            DaemonFileLog.log("upload \(String(id, radix: 16)) write failed: \(String(cString: strerror(errno)))")
            cancel(id)
            return .failure(.operationFailed)
        }
        upload.received = end
        upload.lastProgress = Date()
        if upload.received == upload.size {
            finish(id)
        }
        return .success(end)
    }

    func cancel(_ id: UInt64) {
        guard let upload = uploads.removeValue(forKey: id) else { return }
        close(upload.descriptor)
        if let root = Self.openRoot() {
            Self.removeTree(String(id, radix: 16), in: root, depth: 0)
            close(root)
        }
        DaemonFileLog.log("upload \(String(id, radix: 16)) cancelled at \(upload.received) of \(upload.size) byte(s)")
    }

    func cancelAll() {
        for id in Array(uploads.keys) {
            cancel(id)
        }
    }

    private func finish(_ id: UInt64) {
        guard let upload = uploads.removeValue(forKey: id) else { return }
        close(upload.descriptor)
        finished[id] = Finished(size: upload.size, path: upload.path, name: upload.name)
        finishedOrder.append(id)
        if finishedOrder.count > 64 {
            finished.removeValue(forKey: finishedOrder.removeFirst())
        }
        DaemonFileLog.log("upload \(String(id, radix: 16)) finished: \(upload.size) byte(s)")
    }

    // MARK: - Expiry

    private func armExpiry() {
        guard expiry == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 60, repeating: 60)
        timer.setEventHandler { [weak self] in self?.expireIdle() }
        timer.resume()
        expiry = timer
    }

    private func expireIdle() {
        let cutoff = Date().addingTimeInterval(-Self.idleLifetime)
        for (id, upload) in uploads where upload.lastProgress < cutoff {
            DaemonFileLog.log(
                "upload \(String(id, radix: 16)) given up: idle at \(upload.received) of \(upload.size) byte(s)"
            )
            cancel(id)
        }
        if uploads.isEmpty {
            expiry?.cancel()
            expiry = nil
        }
    }

    private func sweep(_ root: Int32) {
        let active = Set(uploads.keys.map { String($0, radix: 16) })
        let cutoff = Date().addingTimeInterval(-Self.fileLifetime).timeIntervalSince1970
        var stale: [String] = []
        for name in Self.entries(of: root) where !active.contains(name) {
            var info = stat()
            guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  Double(info.st_mtimespec.tv_sec) < cutoff
            else { continue }
            stale.append(name)
        }
        for name in stale {
            Self.removeTree(name, in: root, depth: 0)
        }
    }

    private static func removeTree(_ name: String, in directory: Int32, depth: Int) {
        if unlinkat(directory, name, 0) == 0 {
            return
        }
        guard depth < maximumRemovalDepth else { return }
        let inner = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard inner >= 0 else { return }
        for entry in entries(of: inner) {
            removeTree(entry, in: inner, depth: depth + 1)
        }
        close(inner)
        unlinkat(directory, name, AT_REMOVEDIR)
    }

    private static func entries(of directory: Int32) -> [String] {
        let listing = dup(directory)
        guard listing >= 0 else { return [] }
        guard let stream = fdopendir(listing) else {
            close(listing)
            return []
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { buffer in
                String(cString: buffer.bindMemory(to: CChar.self).baseAddress!)
            }
            if name != ".", name != ".." {
                names.append(name)
            }
        }
        return names
    }

    // MARK: - Names

    private static func kernelPath(of descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return String(cString: buffer)
    }

    static func safeName(_ raw: String) -> String {
        var name = String(raw.map { character -> Character in
            character == "/"
                || character.unicodeScalars.contains { $0.value < 0x20 || (0x7F ... 0x9F).contains($0.value) }
                ? "_" : character
        })
        if name.isEmpty || name == "." || name == ".." {
            name = "file"
        }
        guard name.utf8.count > 255 else { return name }
        let ext = (name as NSString).pathExtension
        var stem = ext.isEmpty || ext.utf8.count > 64 ? name : (name as NSString).deletingPathExtension
        let suffix = stem == name ? "" : "." + ext
        while stem.utf8.count + suffix.utf8.count > 255 {
            stem.removeLast()
        }
        return stem + suffix
    }
}
