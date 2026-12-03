import CryptoKit
import Foundation

// Protocol 2 uses a locally exchanged 128-bit secret and two fresh nonces.
final class SecureDeckSession: @unchecked Sendable {
    static func randomBytes() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func newSecret() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    private let incoming: SymmetricKey
    private let outgoing: SymmetricKey
    private let lock = NSLock()
    private var received: UInt64 = 0
    private var sent: UInt64 = 0

    init(secret: Data, clientNonce: Data, hostNonce: Data) {
        let key = SymmetricKey(data: secret)
        func derive(_ direction: String) -> SymmetricKey {
            let context = Data("MacDeck/2/\(direction)".utf8) + clientNonce + hostNonce
            return SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: context, using: key))
        }
        incoming = derive("phone")
        outgoing = derive("host")
    }

    func open(_ frame: Data) throws -> Data {
        try lock.withLock {
            let box = try AES.GCM.SealedBox(nonce: Self.nonce(received),
                                            ciphertext: frame.dropLast(16), tag: frame.suffix(16))
            let plain = try AES.GCM.open(box, using: incoming)
            received += 1
            return plain
        }
    }

    func seal(_ plain: Data) throws -> Data {
        try lock.withLock {
            let box = try AES.GCM.seal(plain, using: outgoing, nonce: Self.nonce(sent))
            sent += 1
            return box.ciphertext + box.tag
        }
    }

    private static func nonce(_ sequence: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) +
                         withUnsafeBytes(of: sequence.bigEndian) { Data($0) })
    }
}
