import Darwin
import Foundation
import notify

/// Reads `.vtrpsc` relay configs and (on macOS) writes the app's canonical copy.
enum RelayStoreFile {
    static let maximumFileByteCount = 64 * 1024

    #if os(macOS)
        static var path: String {
            AppFiles.home + "/Library/Application Support/" + RelayConfiguration.macStoreSubpath
        }
    #endif

    /// Reads and validates a user-specified config without logging its private key.
    static func read(from path: String) throws -> RelayConfiguration {
        let url = URL(fileURLWithPath: path)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= maximumFileByteCount, let data = try? Data(contentsOf: url) else {
            throw CLIError.usage("Unable to read \(path).")
        }
        do {
            return try RelayConfiguration(data: data)
        } catch let error as RelayConfiguration.ParseError {
            throw CLIError.usage(error.errorDescription ?? "This file is not an iGhostVT relay configuration.")
        }
    }

    #if os(macOS)
        /// Atomically replaces the app's file via `mkstemp` (0600) + `rename`.
        static func save(_ configuration: RelayConfiguration) throws {
            let directory = (path as NSString).deletingLastPathComponent
            do {
                try FileManager.default.createDirectory(
                    atPath: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700],
                )
            } catch {
                throw CLIError.relayStoreFailed(directory)
            }
            var template = Array((directory + "/.Relay.XXXXXX").utf8CString)
            let descriptor = mkstemp(&template)
            guard descriptor >= 0 else { throw CLIError.relayStoreFailed(directory) }
            let temporary = String(cString: template)
            let data = configuration.encoded()
            let written = data.withUnsafeBytes { writeAll(fd: descriptor, bytes: $0) } && fsync(descriptor) == 0
            close(descriptor)
            // `rename` replaces a symlink rather than following it.
            guard written, rename(temporary, path) == 0 else {
                unlink(temporary)
                throw CLIError.relayStoreFailed(path)
            }
            announce()
        }

        static func remove() throws {
            guard unlink(path) == 0 || errno == ENOENT else {
                throw CLIError.relayStoreFailed(path)
            }
            announce()
        }

        private static func announce() {
            notify_post(RelayConfiguration.storeChangedNotification)
        }
    #endif
}
