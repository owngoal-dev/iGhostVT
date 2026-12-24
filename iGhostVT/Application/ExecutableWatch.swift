import Foundation

/// Fires once on the main queue when this process's executable loses its last link (e.g. dpkg replace).
enum ExecutableWatch {
    static func start(_ replaced: @escaping () -> Void) {
        guard let path = Bundle.main.executablePath else { return }
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.delete, .link],
            queue: .main
        )
        // Handler retains `source` until cancelled; `st_nlink == 0` distinguishes unlink from `.dpkg-tmp`.
        let check = {
            guard !source.isCancelled else { return }
            var status = stat()
            guard fstat(descriptor, &status) == 0, status.st_nlink == 0 else { return }
            source.cancel()
            replaced()
        }
        source.setEventHandler(handler: check)
        // Re-check on registration in case unlink happened after open() and before kqueue registration.
        source.setRegistrationHandler(handler: check)
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }
}
