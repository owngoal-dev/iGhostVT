/// Where the command's requests go: `--host`, else this device's daemon.
enum DaemonTarget {
    /// The `--host` given, or `IGHOSTVT_HOST`; nil for this device.
    nonisolated(unsafe) static var hostSelector: String?

    static func connect() throws -> DaemonRequester {
        guard let selector = hostSelector else {
            let client = DaemonClient()
            try client.connect()
            return client
        }
        try AppFiles.requireUser()
        let host = try HostSelector.resolve(selector, in: PairedHostFile.read(at: AppFiles.pairedHostsURL).hosts)
        return try RemoteDaemonClient.connect(to: host)
    }
}
