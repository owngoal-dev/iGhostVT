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

    /// Client sends one key + optional SNI (`hostID` for relay routing); server accepts any of `keys`.
    static func parameters(keys: [Key], serverName: String? = nil) -> NWParameters {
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
