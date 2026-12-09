import Foundation
import Testing
@testable import AusguckKit

struct PairingTests {
    private let key = Data((0..<32).map { UInt8($0) })

    private func keyText(_ data: Data) -> String { data.base64URLEncoded }

    @Test func makeKeyIs32Bytes() {
        #expect(Pairing.makeKey().count == 32)
        #expect(Pairing.keyLength == 32)
    }

    @Test func makeKeyDiffersBetweenCalls() {
        #expect(Pairing.makeKey() != Pairing.makeKey())
    }

    @Test func urlRoundTrip() throws {
        let pairing = Pairing(host: "100.64.1.2", port: 12_345, key: key)
        let parsed = try #require(Pairing(url: pairing.url))
        #expect(parsed.host == "100.64.1.2")
        #expect(parsed.port == 12_345)
        #expect(parsed.key == key)
        #expect(parsed == pairing)
    }

    @Test func urlRoundTripWithHostNameAndDefaultPort() throws {
        let pairing = Pairing(host: "mac.tail1234.ts.net", key: Pairing.makeKey())
        #expect(pairing.port == WireProtocol.defaultPort)
        #expect(Pairing(url: pairing.url) == pairing)
    }

    @Test func urlRoundTripWithSurroundingWhitespace() {
        let pairing = Pairing(host: "100.64.1.2", key: key)
        #expect(Pairing(url: "  \(pairing.url)\n") == pairing)
    }

    @Test func urlRoundTripWithRandomKeys() {
        for _ in 0..<50 {
            let pairing = Pairing(host: "h", port: UInt16.random(in: 0...UInt16.max), key: Pairing.makeKey())
            #expect(Pairing(url: pairing.url) == pairing)
        }
    }

    @Test func rejectsWrongScheme() {
        #expect(Pairing(url: "https://pair?host=a&port=1&key=\(keyText(key))") == nil)
    }

    @Test func rejectsWrongHost() {
        #expect(Pairing(url: "ausguck://other?host=a&port=1&key=\(keyText(key))") == nil)
    }

    @Test func rejectsMissingKey() {
        #expect(Pairing(url: "ausguck://pair?host=a&port=1") == nil)
    }

    @Test func rejectsMissingHostOrPort() {
        #expect(Pairing(url: "ausguck://pair?port=1&key=\(keyText(key))") == nil)
        #expect(Pairing(url: "ausguck://pair?host=a&key=\(keyText(key))") == nil)
        #expect(Pairing(url: "ausguck://pair?host=&port=1&key=\(keyText(key))") == nil)
    }

    @Test(arguments: [0, 16, 31, 33, 64])
    func rejectsKeyOfWrongLength(count: Int) {
        let short = Data(repeating: 7, count: count)
        #expect(Pairing(url: "ausguck://pair?host=a&port=1&key=\(keyText(short))") == nil)
    }

    @Test func rejectsKeyWithInvalidBase64() {
        #expect(Pairing(url: "ausguck://pair?host=a&port=1&key=!!!!") == nil)
    }

    @Test(arguments: ["abc", "", "-1", "65536", "99999999999", "1.5", "0x10"])
    func rejectsBadPort(port: String) {
        #expect(Pairing(url: "ausguck://pair?host=a&port=\(port)&key=\(keyText(key))") == nil)
    }

    @Test func acceptsPortBounds() {
        #expect(Pairing(url: "ausguck://pair?host=a&port=0&key=\(keyText(key))")?.port == 0)
        #expect(Pairing(url: "ausguck://pair?host=a&port=65535&key=\(keyText(key))")?.port == 65_535)
    }

    @Test(arguments: ["", "garbage", "ausguck://", "ausguck:", "://pair?host=a", "not a url at all %%%"])
    func rejectsGarbage(text: String) {
        #expect(Pairing(url: text) == nil)
    }

    @Test func base64URLHasNoUnsafeCharacters() {
        // 0xFB 0xFF 0xBF encodes to "+/+/" in standard base64; length 31 forces padding.
        let samples = [Data([0xFB, 0xFF, 0xBF]), Data(repeating: 0xFF, count: 31), Data(repeating: 0xFE, count: 32)]
            + (0..<50).map { _ in Pairing.makeKey() }
        for sample in samples {
            let text = sample.base64URLEncoded
            #expect(!text.contains("+"))
            #expect(!text.contains("/"))
            #expect(!text.contains("="))
            #expect(Data(base64URLEncoded: text) == sample)
        }
        #expect(Data([0xFB, 0xFF, 0xBF]).base64URLEncoded == "-_-_")
    }
}
