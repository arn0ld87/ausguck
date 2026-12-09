import Testing
@testable import AusguckKit

struct PeerFilterTests {
    @Test(arguments: ["127.0.0.1", "127.5.5.5", "::1", "::1%lo0"])
    func thisMac(address: String) {
        #expect(PeerFilter.origin(of: address) == .thisMac)
    }

    @Test(arguments: [
        "100.64.0.0", "100.64.0.1", "100.127.255.255", "100.100.1.2",
        "fd7a:115c:a1e0::1", "fd7a:115c:a1e0:ab12::5",
        "::ffff:100.100.1.2",
        "100.64.0.1%utun4", "fd7a:115c:a1e0::1%utun4", "::ffff:100.100.1.2%utun4",
    ])
    func privateNetwork(address: String) {
        #expect(PeerFilter.origin(of: address) == .privateNetwork)
    }

    @Test(arguments: [
        "100.63.255.255", "100.128.0.0", "192.168.1.5", "10.0.0.1", "8.8.8.8",
        "fd7a:115c:a1e1::1", "fe80::1", "fe80::1%en0", "::ffff:192.168.1.1", "::ffff:127.0.0.1x",
        "", "%", "%utun4", "not-an-address", "100.64.0.1.evil.example", "100.64.0.1 ", " 100.64.0.1",
        "100.64.0.256", "::",
    ])
    func rejected(address: String) {
        #expect(PeerFilter.origin(of: address) == .rejected)
    }

    @Test func mappedLoopbackIsThisMac() {
        // Dual-stack sockets report a local IPv4 peer in mapped form.
        #expect(PeerFilter.origin(of: "::ffff:127.0.0.1") == .thisMac)
    }
}
