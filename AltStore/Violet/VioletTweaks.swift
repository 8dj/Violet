import Foundation

/// Reads and edits 64-bit Mach-O load commands. No signing happens here.
enum VioletMachO {
    static let loadDylib: UInt32 = 0xC, loadWeak: UInt32 = 0x8000_0018, reexport: UInt32 = 0x8000_001F
    private static let segment64: UInt32 = 0x19, encryption64: UInt32 = 0x2C

    struct Command { let kind: UInt32; let offset: Int; let size: Int }

    private static func u32(_ data: Data, _ at: Int) throws -> UInt32 {
        guard at >= 0, at + 4 <= data.count else { throw VioletError("This file has a damaged executable.") }
        return data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
    }

    private static func put(_ value: UInt32, _ data: inout Data, _ at: Int) {
        withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(at..<at + 4, with: $0) }
    }

    /// Start of every 64-bit slice, for thin and universal files.
    static func slices(_ data: Data) throws -> [Int] {
        let magic = try u32(data, 0)
        if magic == 0xfeed_facf { return [0] }
        let wide = magic.byteSwapped == 0xcafe_babf
        guard wide || magic.byteSwapped == 0xcafe_babe else { throw VioletError("This is not an iOS executable or dylib.") }
        let count = Int(try u32(data, 4).byteSwapped)
        guard count > 0, count < 20 else { throw VioletError("This file has a damaged executable.") }
        var result = [Int]()
        for i in 0..<count {
            let entry = 8 + i * (wide ? 32 : 20)
            let base = Int(try u32(data, entry + (wide ? 12 : 8)).byteSwapped)
            if try u32(data, base) == 0xfeed_facf { result.append(base) }
        }
        guard !result.isEmpty else { throw VioletError("This file has no 64-bit code.") }
        return result
    }

    static func commands(_ data: Data, _ base: Int) throws -> [Command] {
        let count = Int(try u32(data, base + 16))
        var offset = base + 32
        let end = offset + Int(try u32(data, base + 20))
        var result = [Command]()
        for _ in 0..<count {
            let size = Int(try u32(data, offset + 4))
            guard size >= 8, offset + size <= end, end <= data.count else { throw VioletError("This file has a damaged executable.") }
            result.append(Command(kind: try u32(data, offset), offset: offset, size: size))
            offset += size
        }
        return result
    }

    static func cpuTypes(_ data: Data) throws -> Set<UInt32> { Set(try slices(data).map { try u32(data, $0 + 4) }) }

    static func isDylib(_ data: Data) throws -> Bool { try slices(data).allSatisfy { try u32(data, $0 + 12) == 6 } }

    static func isEncrypted(_ data: Data) throws -> Bool {
        for base in try slices(data) {
            for command in try commands(data, base) where command.kind == encryption64 && command.size >= 20 {
                if try u32(data, command.offset + 16) != 0 { return true }
            }
        }
        return false
    }

    private static func name(_ data: Data, _ command: Command) throws -> String {
        let start = Int(try u32(data, command.offset + 8))
        guard start >= 12, start < command.size else { throw VioletError("This file has a damaged executable.") }
        let bytes = data.subdata(in: command.offset + start..<command.offset + command.size).prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func libraries(_ data: Data) throws -> [String] {
        try slices(data).flatMap { base in
            try commands(data, base).filter { [loadDylib, loadWeak, reexport].contains($0.kind) }.map { try name(data, $0) }
        }
    }

    /// Points an existing dependency somewhere else without moving any code.
    static func redirect(_ data: inout Data, _ change: (String) -> String?) throws {
        for base in try slices(data) {
            for command in try commands(data, base) where [loadDylib, loadWeak, reexport].contains(command.kind) {
                guard let next = change(try name(data, command)) else { continue }
                let start = Int(try u32(data, command.offset + 8))
                let room = command.size - start
                let bytes = Data(next.utf8)
                guard bytes.count < room else { throw VioletError("A tweak dependency path can’t be changed safely.") }
                data.replaceSubrange(command.offset + start..<command.offset + command.size,
                                     with: bytes + Data(count: room - bytes.count))
            }
        }
    }

    /// Adds a load command in the unused space after the header.
    static func inject(_ path: String, into data: inout Data) throws {
        if try libraries(data).contains(path) { return }
        let text = Data(path.utf8)
        let size = (24 + text.count + 1 + 7) & ~7
        for base in try slices(data) {
            let list = try commands(data, base)
            let used = Int(try u32(data, base + 20))
            var first = Int.max
            for command in list where command.kind == segment64 {
                let sections = Int(try u32(data, command.offset + 64))
                for i in 0..<sections {
                    let section = command.offset + 72 + i * 80
                    let kind = try u32(data, section + 64) & 0xff
                    let offset = Int(try u32(data, section + 48))
                    // Zero-fill sections have no bytes in the file.
                    if offset > 0, ![0x1, 0xC, 0x12].contains(kind) { first = min(first, offset) }
                }
            }
            for command in list where command.kind == encryption64 { first = min(first, Int(try u32(data, command.offset + 8))) }
            let start = base + 32 + used
            guard first != Int.max, start + size <= base + first else {
                throw VioletError("This app has no room for tweaks in its executable.")
            }
            guard data[start..<start + size].allSatisfy({ $0 == 0 }) else {
                throw VioletError("This app’s executable layout doesn’t support tweaks.")
            }
            put(loadDylib, &data, start)
            put(UInt32(size), &data, start + 4)
            put(24, &data, start + 8)
            put(2, &data, start + 12)
            put(0x10000, &data, start + 16)
            put(0x10000, &data, start + 20)
            data.replaceSubrange(start + 24..<start + 24 + text.count, with: text)
            put(UInt32(list.count + 1), &data, base + 16)
            put(UInt32(used + size), &data, base + 20)
        }
    }
}

/// Reads tweaks from .dylib and .deb files.
enum VioletTweaks {
    struct Payload {
        var libraries = [(name: String, data: Data)]()
        var resources = [(path: String, data: Data)]()
    }

    static func read(_ url: URL) throws -> Payload {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 200_000_000 else { throw VioletError("Choose a tweak smaller than 200 MB.") }
        let data = try Data(contentsOf: url)
        switch url.pathExtension.lowercased() {
        case "dylib":
            guard try VioletMachO.isDylib(data) else { throw VioletError("\(url.lastPathComponent) isn’t a dylib.") }
            return Payload(libraries: [(url.lastPathComponent, data)])
        case "deb":
            return try deb(data, name: url.lastPathComponent)
        default: throw VioletError("Choose .dylib or .deb tweaks.")
        }
    }

    private static func deb(_ data: Data, name: String) throws -> Payload {
        guard data.starts(with: Data("!<arch>\n".utf8)) else { throw VioletError("\(name) isn’t a valid .deb.") }
        var offset = 8
        while offset + 60 <= data.count {
            let member = String(decoding: data[offset..<offset + 16], as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " /"))
            let length = String(decoding: data[offset + 48..<offset + 58], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard let size = Int(length), size >= 0, offset + 60 + size <= data.count else { break }
            if member.hasPrefix("data.tar") {
                return try tar(try expand(data.subdata(in: offset + 60..<offset + 60 + size), member), name: name)
            }
            offset += 60 + size + size % 2
        }
        throw VioletError("\(name) has no tweak files inside.")
    }

    private static func expand(_ data: Data, _ member: String) throws -> Data {
        let output: Data
        if member.hasSuffix(".gz") { output = try gunzip(data) }
        else if member.hasSuffix(".xz") { output = try (data as NSData).decompressed(using: .lzma) as Data }
        else if member == "data.tar" { output = data }
        else { throw VioletError("This .deb uses a compression Violet can’t read. Extract its .dylib and choose that instead.") }
        guard output.count <= 400_000_000 else { throw VioletError("This tweak is too large.") }
        return output
    }

    private static func gunzip(_ data: Data) throws -> Data {
        guard data.count > 18, data[0] == 0x1f, data[1] == 0x8b else { throw VioletError("Damaged .deb file.") }
        let flags = data[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(data[10]) + Int(data[11]) << 8 }
        for flag in [UInt8(8), 16] where flags & flag != 0 {
            guard start < data.count, let end = data[start...].firstIndex(of: 0) else { throw VioletError("Damaged .deb file.") }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        guard start < data.count - 8 else { throw VioletError("Damaged .deb file.") }
        return try (data.subdata(in: start..<data.count - 8) as NSData).decompressed(using: .zlib) as Data
    }

    private static func tar(_ data: Data, name: String) throws -> Payload {
        func text(_ from: Int, _ count: Int) -> String {
            String(decoding: data[from..<from + count].prefix { $0 != 0 }, as: UTF8.self)
        }
        var payload = Payload(), offset = 0, longName: String?
        while offset + 512 <= data.count, data[offset] != 0 {
            let digits = text(offset + 124, 12).trimmingCharacters(in: .whitespaces)
            guard let size = Int(digits.isEmpty ? "0" : digits, radix: 8), size >= 0, offset + 512 + size <= data.count else {
                throw VioletError("Damaged .deb file.")
            }
            let kind = data[offset + 156]
            let body = data.subdata(in: offset + 512..<offset + 512 + size)
            let prefix = text(offset + 257, 5) == "ustar" ? text(offset + 345, 155) : ""
            let path = longName ?? (prefix.isEmpty ? "" : prefix + "/") + text(offset, 100)
            longName = nil
            offset += 512 + (size + 511) / 512 * 512
            if kind == 0x4c { longName = String(decoding: body.prefix { $0 != 0 }, as: UTF8.self); continue }
            guard kind == 0 || kind == 0x30 else { continue }
            let parts = path.split(separator: "/").map(String.init).filter { $0 != "." }
            guard let last = parts.last, !parts.contains("..") else { continue }
            if let index = parts.firstIndex(where: { $0.hasSuffix(".bundle") }) {
                payload.resources.append((parts[index...].joined(separator: "/"), body))
            } else if last.hasSuffix(".dylib"), try VioletMachO.isDylib(body) {
                payload.libraries.append((last, body))
            }
        }
        guard !payload.libraries.isEmpty else { throw VioletError("\(name) has no .dylib inside.") }
        return payload
    }

    private static let hooks = ["substrate", "ellekit", "substitute", "libhooker"]

    /// Copies tweaks into the unpacked app and links them to its executable.
    static func install(_ files: [URL], into app: URL, executable: URL) throws {
        guard !files.isEmpty else { return }
        let fm = FileManager.default
        let folder = app.appendingPathComponent("Frameworks")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var payloads = Payload()
        for file in files {
            let next = try read(file)
            payloads.libraries += next.libraries
            payloads.resources += next.resources
        }
        var binary = try Data(contentsOf: executable)
        let cpus = try VioletMachO.cpuTypes(binary)
        let names = Set(payloads.libraries.map(\.name))
        guard names.count == payloads.libraries.count else { throw VioletError("Two tweaks have the same file name.") }
        let hook = names.first { name in hooks.contains { name.lowercased().contains($0) } }
        let ordered = payloads.libraries
        for item in ordered {
            var data = item.data
            guard try !VioletMachO.cpuTypes(data).isDisjoint(with: cpus) else {
                throw VioletError("\(item.name) wasn’t built for this app’s processor type.")
            }
            var missing: String?
            try VioletMachO.redirect(&data) { path in
                let last = (path as NSString).lastPathComponent
                if names.contains(last), last != item.name, !path.hasPrefix("@loader_path/") { return "@loader_path/" + last }
                guard hooks.contains(where: { last.lowercased().contains($0) }), last != item.name else {
                    if path.hasPrefix("/Library/") || path.hasPrefix("/var/") { missing = last }
                    return nil
                }
                if let hook { return "@loader_path/" + hook }
                missing = last
                return nil
            }
            if let missing {
                throw VioletError("\(item.name) needs \(missing). Add that file too. For most tweaks, that’s ellekit.dylib.")
            }
            let target = folder.appendingPathComponent(item.name)
            guard !fm.fileExists(atPath: target.path) else { throw VioletError("The app already contains \(item.name).") }
            try data.write(to: target)
            // Tweaks load their hooking library themselves, which saves scarce header space.
            if item.name != hook || ordered.count == 1 {
                try VioletMachO.inject("@executable_path/Frameworks/" + item.name, into: &binary)
            }
        }
        for item in payloads.resources {
            let target = app.appendingPathComponent(item.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try item.data.write(to: target)
        }
        let mode = try fm.attributesOfItem(atPath: executable.path)[.posixPermissions]
        try binary.write(to: executable)
        if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: executable.path) }
    }
}
