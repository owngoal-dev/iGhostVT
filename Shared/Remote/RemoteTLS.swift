import Foundation
import Network
import Security

/// TLS 1.2 PSK (`TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256`, 0xCCAC) via Network.framework.
/// Pinned to TLS 1.2 because Network.framework does not negotiate external PSK under TLS 1.3.
enum RemoteTLS {
    static let cipherSuite: UInt16 = 0xCCAC

    struct Key: Sendable {
        var identity: Data
        var secret: Data
    }

    /// The ALPN name a host's listener answers with (`listenerParameters`)
    /// and an app's link offers (`falseStart`). A host on 1.7.0 (462) sets
    /// none and ignores the offer. A listener refuses a client whose ALPN
    /// offer leaves this name out, so every later client keeps offering it.
    static let applicationProtocol = "ighostvt"

    /// Client sends one key + optional SNI (`hostID` for relay routing); server accepts any of `keys`.
    ///
    /// `falseStart`: offers `applicationProtocol`, and with a host that
    /// answers with it sends its first bytes along with its Finished, a
    /// round trip sooner. TLS then says ready before the host has shown it
    /// holds the key, so only a client that trusts nothing before the
    /// host's first frame may ask for it (`RemoteDaemonLink`). TLS False
    /// Starts only once ALPN is agreed: a host that sets none gets the
    /// handshake it always had.
    static func parameters(keys: [Key], serverName: String? = nil, falseStart: Bool = false) -> NWParameters {
        make(keys: keys, serverName: serverName, namesProtocol: falseStart, falseStart: falseStart)
    }

    /// A host's listener: `parameters(keys:)`, answering a client that
    /// offers `applicationProtocol` with it, which lets that client False
    /// Start. A client that offers none gets the handshake it always had.
    static func listenerParameters(keys: [Key]) -> NWParameters {
        make(keys: keys, serverName: nil, namesProtocol: true, falseStart: false)
    }

    private static func make(keys: [Key], serverName: String?, namesProtocol: Bool, falseStart: Bool) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        if let serverName {
            sec_protocol_options_set_tls_server_name(options, serverName.lowercased())
        }
        for key in keys {
            let secret = key.secret.withUnsafeBytes { DispatchData(bytes: $0) }
            let identity = key.identity.withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        if let suite = tls_ciphersuite_t(rawValue: cipherSuite) {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }
        if namesProtocol {
            sec_protocol_options_add_tls_application_protocol(options, applicationProtocol)
        }
        if falseStart {
            sec_protocol_options_set_tls_false_start_enabled(options, true)
        }
        let parameters = NWParameters(tls: tls, tcp: tcpOptions())
        parameters.includePeerToPeer = false
        return parameters
    }

    /// The TCP every remote-access connection runs, relay legs included.
    static func tcpOptions() -> NWProtocolTCP.Options {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Aggressive keepalive/drop timers detect dead links in ~25 s instead of OS defaults.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 15
        tcp.connectionTimeout = 10
        return tcp
    }

    /// This TLS session's exporter secret, the same on both ends. Read once
    /// the connection is ready; `nil` before that.
    static func exporterSecret(of connection: NWConnection) -> Data? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return nil }
        let label = Array(RemoteAccess.exporterLabel.utf8)
        let secret = label.withUnsafeBufferPointer { buffer -> DispatchData? in
            guard let base = buffer.baseAddress else { return nil }
            return base.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                sec_protocol_metadata_create_secret(
                    metadata.securityProtocolMetadata,
                    buffer.count,
                    $0,
                    RemoteAccess.exporterByteCount,
                ) as DispatchData?
            }
        }
        return secret.map { Data($0) }
    }
}
