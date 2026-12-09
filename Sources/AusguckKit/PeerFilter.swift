import Foundation

/// Which peers may even start a handshake. The server listens for the private
/// overlay network (Tailscale) and for this Mac itself, never for the LAN or the internet.
public enum PeerFilter {
    public enum Origin: Equatable, Sendable {
        case thisMac
        case privateNetwork
        case rejected
    }

    /// `address` is a numeric IPv4 or IPv6 address, with or without a zone (`%utun4`).
    public static func origin(of address: String) -> Origin {
        let bare = address.split(separator: "%").first.map(String.init) ?? address
        if let v4 = ipv4(bare) { return origin(v4: v4) }
        if let v6 = ipv6(bare) {
            // ::ffff:a.b.c.d is an IPv4 peer on a dual-stack socket.
            if v6[0..<10].allSatisfy({ $0 == 0 }), v6[10] == 0xff, v6[11] == 0xff {
                return origin(v4: Array(v6[12..<16]))
            }
            if v6[0..<15].allSatisfy({ $0 == 0 }), v6[15] == 1 { return .thisMac }
            // Tailscale's unique local prefix fd7a:115c:a1e0::/48.
            if Array(v6[0..<6]) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] { return .privateNetwork }
        }
        return .rejected
    }

    private static func origin(v4: [UInt8]) -> Origin {
        if v4[0] == 127 { return .thisMac }
        // 100.64.0.0/10, the carrier-grade NAT range Tailscale assigns from.
        if v4[0] == 100, v4[1] & 0b1100_0000 == 64 { return .privateNetwork }
        return .rejected
    }

    private static func ipv4(_ text: String) -> [UInt8]? {
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address) { Array($0) }
    }

    private static func ipv6(_ text: String) -> [UInt8]? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address) { Array($0) }
    }
}
