import Foundation

enum Platform: String, Codable, Hashable {
    case gb = "GB", gbc = "GBC", gba = "GBA", nds = "DS", n3ds = "3DS", unknown = "?"

    static func of(_ url: URL) -> Platform {
        switch url.pathExtension.lowercased() {
        case "gb": return .gb
        case "gbc": return .gbc
        case "gba": return .gba
        case "nds": return .nds
        case "3ds", "cci": return .n3ds
        default: return .unknown
        }
    }

    /// Whether Bloom Player runs it yet (3DS: Azahar comes next).
    var playable: Bool { self != .n3ds && self != .unknown }
}

/// What the library shows of a ROM: the title and code from its cart header.
struct CartInfo: Codable, Hashable {
    var title: String
    var code: String
    var platform: Platform
}

enum Cart {
    static let extensions: Set<String> = ["gb", "gbc", "gba", "nds", "3ds", "cci"]

    static func read(_ url: URL) -> CartInfo? {
        let platform = Platform.of(url)
        guard platform.playable, let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 0x150), head.count >= 0x150 else { return nil }
        let b = [UInt8](head)
        switch platform {
        case .gba:
            guard b[0xB2] == 0x96 else { return nil }
            return CartInfo(title: ascii(b[0xA0..<0xAC]), code: ascii(b[0xAC..<0xB0]), platform: .gba)
        case .gb, .gbc:
            // The last title byte is the Color flag on newer carts.
            let end = b[0x143] & 0x80 != 0 ? 0x143 : 0x144
            return CartInfo(title: ascii(b[0x134..<end]), code: "", platform: b[0x143] & 0x80 != 0 ? .gbc : .gb)
        case .nds:
            return CartInfo(title: ascii(b[0x00..<0x0C]), code: ascii(b[0x0C..<0x10]), platform: .nds)
        case .n3ds, .unknown:
            return nil
        }
    }

    private static func ascii(_ s: ArraySlice<UInt8>) -> String {
        String(decoding: s.prefix { $0 != 0 }.filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
    }
}
