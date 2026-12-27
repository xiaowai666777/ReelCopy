#if os(Windows)
// Test-only CryptoKit-compatible adapter. The Apple builds always use CryptoKit.
import Foundation
import WinSDK

struct SHA256 {
    private let implementation = WindowsDigest()
    mutating func update(data: Data) { implementation.update(data: data) }
    func finalize() -> [UInt8] { implementation.finalize() }
    static func hash(data: Data) -> [UInt8] {
        var h = SHA256()
        h.update(data: data)
        return h.finalize()
    }
}

private final class WindowsDigest {
    private var algorithm: BCRYPT_ALG_HANDLE?
    private var state: BCRYPT_HASH_HANDLE?
    init() {
        let status = "SHA256".withCString(encodedAs: UTF16.self) {
            BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0)
        }
        precondition(status == 0)
        precondition(BCryptCreateHash(algorithm, &state, nil, 0, nil, 0, 0) == 0)
    }
    func update(data: Data) {
        data.withUnsafeBytes { bytes in
            let ptr = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
            precondition(BCryptHashData(state, ptr, ULONG(bytes.count), 0) == 0)
        }
    }
    func finalize() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(BCryptFinishHash(state, &bytes, 32, 0) == 0)
        return bytes
    }
    deinit {
        BCryptDestroyHash(state)
        BCryptCloseAlgorithmProvider(algorithm, 0)
    }
}
#endif
