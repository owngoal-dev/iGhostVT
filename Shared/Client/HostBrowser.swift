import Dispatch
import Network

/// Looks for one paired host on this network over Bonjour.
final class HostBrowser {
    private let browser: NWBrowser

    /// Calls `found` on `queue`, once, with where the host is.
    init(hostID: String, queue: DispatchQueue, found: @escaping (NWEndpoint) -> Void) {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteAccess.serviceType, domain: nil), using: parameters)
        var isFound = false
        browser.browseResultsChangedHandler = { results, _ in
            guard !isFound else { return }
            for result in results {
                guard case let .bonjour(record) = result.metadata,
                      record[RemoteAccess.TXTKey.hostID] == hostID
                else { continue }
                isFound = true
                found(result.endpoint)
                return
            }
        }
        browser.start(queue: queue)
    }

    func cancel() {
        browser.cancel()
    }
}
