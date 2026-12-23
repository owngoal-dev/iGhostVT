import Foundation

/// Delegates consent to the daemon proxy so only the iGhostVT app (not the HTTP form) can approve clients.
protocol ConsentAuthority: AnyObject {
    /// Throws when no one can be asked: the app's settings page is closed.
    func beginConsent(clientName: String, redirect: String) throws -> (id: UInt64, code: String)
    func consentState(of id: UInt64) throws -> MCPConsentState
    /// How many clients hold a token; told as the server starts and
    /// whenever it changes, from a queue of the store's own.
    func authorizedClientsChanged(to count: Int)
}

extension DaemonShellBackend: ConsentAuthority {}
