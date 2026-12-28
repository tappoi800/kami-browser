import CryptoKit
import Foundation

/// One file that holds a whole profile, sealed with a password of its own.
///
/// "KAMI1", salt (16 bytes), then records: length (4 bytes) and a sealed piece. A piece is the length of a
/// name (2 bytes), the name, and up to 4 MB of that file. The number of a record is part of what is sealed,
/// so that none can be moved or left out; the last has an empty name.
enum ProfileFile {
    enum Trouble: LocalizedError {
        case foreign, password, broken
        var errorDescription: String? {
            switch self {
            case .foreign: return "このアプリで書き出したファイルではありません。"
            case .password: return "パスワードが違います。"
            case .broken: return "ファイルが途中で切れているか、壊れています。"
            }
        }
    }

    private static let mark = Data("KAMI1".utf8)
    private static let piece = 4 << 20
    static let rounds = 300_000

    final class Writer {
        private let out: FileHandle
        private let key: SymmetricKey
        private var number: UInt64 = 0

        init(to url: URL, password: String) throws {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            out = try FileHandle(forWritingTo: url)
            let salt = PasswordHash.random(16)
            key = SymmetricKey(data: PasswordHash.derive(password, salt: salt, rounds: ProfileFile.rounds))
            try out.write(contentsOf: mark + salt)
        }

        func add(_ name: String, _ data: Data) throws {
            var at = data.startIndex
            repeat {
                let end = min(at + piece, data.endIndex)
                try record(name, data[at..<end])
                at = end
            } while at < data.endIndex
        }

        /// A large file, piece by piece.
        func add(_ name: String, from url: URL) throws {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var first = true
            while true {
                let data = try file.read(upToCount: piece) ?? Data()
                if data.isEmpty && !first { return }
                try record(name, data)
                first = false
            }
        }

        func finish() throws {
            try record("", Data())
            try out.close()
        }

        private func record(_ name: String, _ data: Data) throws {
            let name = Data(name.utf8)
            let sealed = try Vault.seal(Data(ProfileFile.bytes(UInt16(name.count))) + name + data, with: key,
                                        knowing: Data(ProfileFile.bytes(number)))
            number += 1
            try out.write(contentsOf: Data(ProfileFile.bytes(UInt32(sealed.count))) + sealed)
        }
    }

    /// Hands out the pieces in their order. Nothing may be trusted before this returns.
    static func read(_ url: URL, password: String, _ body: (String, Data) throws -> Void) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.read(upToCount: mark.count) == mark, let salt = try file.read(upToCount: 16), salt.count == 16 else { throw Trouble.foreign }
        let key = SymmetricKey(data: PasswordHash.derive(password, salt: salt, rounds: rounds))
        var number: UInt64 = 0
        while true {
            guard let head = try file.read(upToCount: 4), head.count == 4 else { throw Trouble.broken }
            let size = Int(head.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard size > 0, size <= piece + 70_000, let sealed = try file.read(upToCount: size), sealed.count == size else { throw Trouble.broken }
            guard let open = try? Vault.open(sealed, with: key, knowing: Data(bytes(number))) else { throw number == 0 ? Trouble.password : Trouble.broken }
            number += 1
            let plain = [UInt8](open.prefix(2))
            guard plain.count == 2 else { throw Trouble.broken }
            let length = Int(plain[0]) << 8 | Int(plain[1])
            guard open.count >= 2 + length, let name = String(data: open.dropFirst(2).prefix(length), encoding: .utf8) else { throw Trouble.broken }
            if name.isEmpty { return }
            try body(name, Data(open.dropFirst(2 + length)))
        }
    }

    fileprivate static func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }
}
