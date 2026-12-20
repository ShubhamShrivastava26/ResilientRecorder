import CryptoKit
import Foundation

enum Checksum {
    /// SHA-256 of the file at `url`, as lowercase hex.
    static func sha256(of url: URL, fileSystem: any FileSystem) throws -> String {
        let digest = SHA256.hash(data: try fileSystem.readData(at: url))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
