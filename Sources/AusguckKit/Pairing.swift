import Foundation
import Network
import Security

/// What a receiver needs to reach and authenticate one Mac: an address inside
/// the private network and the shared key. Travels as a QR code or pasted text:
///
///     ausguck://pair?host=<name or address>&port=47800&key=<base64url, 32 bytes>
public struct Pairing: Sendable, Equatable, Codable {
    public static let keyLength = 32

    public var host: String
    public var port: UInt16
    public var key: Data

    public init(host: String, port: UInt16 = WireProtocol.defaultPort, key: Data) {
        self.host = host
        self.port = port
        self.key = key
    }

    /// A fresh random key from the system's secure generator.
    public static func makeKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: keyLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "the system random generator failed")
        return Data(bytes)
    }

    public var url: String {
        var parts = URLComponents()
        parts.scheme = "ausguck"
        parts.host = "pair"
        parts.queryItems = [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "key", value: key.base64URLEncoded),
        ]
        return parts.string ?? ""
    }

    public init?(url text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "ausguck", parts.host == "pair" else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        guard let host = value("host"), !host.isEmpty,
              let port = value("port").flatMap(UInt16.init),
              let key = value("key").flatMap(Data.init(base64URLEncoded:)),
              key.count == Pairing.keyLength else { return nil }
        self.init(host: host, port: port, key: key)
    }
}

public extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        self.init(base64Encoded: base64)
    }
}

/// TLS 1.2 with a pre-shared key: both ends prove they hold the pairing key,
/// and everything after the handshake is encrypted (AES-256-GCM). No certificates.
/// The stream runs inside the private network's own encryption, which adds
/// forward secrecy that plain PSK suites lack.
public enum SecureTransport {
    static let identity = Data("ausguck-v1".utf8)

    public static func parameters(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let keyData = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, keyData as __DispatchData, identityData as __DispatchData)
        // TLS_PSK_WITH_AES_256_GCM_SHA384 (RFC 5487). The Swift enum lists no PSK
        // suites, so this goes in by its registered number.
        guard let suite = tls_ciphersuite_t(rawValue: 0x00A9) else {
            preconditionFailure("TLS_PSK_WITH_AES_256_GCM_SHA384 is unavailable")
        }
        sec_protocol_options_append_tls_ciphersuite(options, suite)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.connectionTimeout = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }
}
