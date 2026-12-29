import Foundation
import Glibc
import InzoneCore

/// Read-only Microsoft Cabinet ([MS-CAB]) extractor for uncompressed and MSZIP folders.
///
/// Every file is written into a new directory with exclusive creation; names that are not
/// plain file names are rejected. Block checksums are verified when present, and the file
/// count, total size and file ranges are checked before anything is written. Integrity of the
/// files the project uses is enforced afterwards by their pinned SHA-256 digests.
enum Cabinet {
    struct File: Equatable {
        let name: String
        let folder: Int
        let offset: Int
        let size: Int
    }

    struct Folder {
        let dataOffset: Int
        let blockCount: Int
        let compression: Int
    }

    private static let windowSize = 32768
    /// Sanity limits, far above the pinned INZONE Hub cabinet (568 files).
    static let maximumFileCount = 8192
    static let maximumTotalSize = 2 << 30

    /// Extracts every file of a single-volume cabinet into `directory`, which must not exist.
    static func extract(_ cabinet: URL, to directory: URL) throws {
        // Read into memory rather than mapped: a file truncated while mapped raises SIGBUS.
        let data = try Data(contentsOf: cabinet)
        let (folders, files, dataReserve) = try parse(data)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        for (index, folder) in folders.enumerated() {
            let members = files.filter { $0.folder == index }.sorted { $0.offset < $1.offset }
            guard !members.isEmpty else { continue }
            try extract(folder, members: members, from: data, dataReserve: dataReserve, to: directory)
        }
    }

    static func parse(_ data: Data) throws -> (folders: [Folder], files: [File], dataReserve: Int) {
        guard data.count >= 36, data.prefix(4) == Data("MSCF".utf8) else { throw invalid("missing cabinet signature") }
        guard u32(data, 8) == data.count else { throw invalid("cabinet size mismatch") }
        guard data[data.startIndex + 25] == 1 else { throw invalid("unsupported cabinet version") }
        let flags = u16(data, 30)
        guard flags & 0x3 == 0 else { throw invalid("multi-volume cabinets are not supported") }
        var cursor = 36
        var folderReserve = 0
        var dataReserve = 0
        if flags & 0x4 != 0 {
            try require(data, cursor + 4)
            let headerReserve = u16(data, cursor)
            folderReserve = Int(data[data.startIndex + cursor + 2])
            dataReserve = Int(data[data.startIndex + cursor + 3])
            cursor += 4 + headerReserve
        }
        var folders = [Folder]()
        for _ in 0..<u16(data, 26) {
            try require(data, cursor + 8)
            folders.append(Folder(dataOffset: u32(data, cursor), blockCount: u16(data, cursor + 4),
                                  compression: u16(data, cursor + 6)))
            cursor += 8 + folderReserve
        }
        cursor = u32(data, 16)
        var files = [File]()
        var names = Set<String>()
        let fileCount = u16(data, 28)
        guard fileCount <= maximumFileCount else { throw invalid("too many files (\(fileCount))") }
        for _ in 0..<fileCount {
            try require(data, cursor + 16)
            let folder = u16(data, cursor + 8)
            let attributes = u16(data, cursor + 14)
            let nameStart = data.startIndex + cursor + 16
            guard let terminator = data[nameStart..<min(nameStart + 257, data.endIndex)].firstIndex(of: 0) else {
                throw invalid("unterminated file name")
            }
            let raw = data[nameStart..<terminator]
            guard attributes & 0x80 != 0 || raw.allSatisfy({ $0 < 0x80 }),
                  let name = String(data: raw, encoding: .utf8), isPlainName(name) else {
                throw invalid("unsafe file name")
            }
            guard folder < folders.count else {
                throw invalid("file \(TerminalOutput.escaped(name)) refers to a missing folder")
            }
            guard names.insert(name).inserted else { throw invalid("duplicate file name \(TerminalOutput.escaped(name))") }
            files.append(File(name: name, folder: folder, offset: u32(data, cursor + 4), size: u32(data, cursor)))
            cursor = terminator - data.startIndex + 1
        }
        guard files.reduce(0, { $0 + $1.size }) <= maximumTotalSize else { throw invalid("files exceed the size limit") }
        // Files of a folder must not overlap, so extraction writes one file at a time.
        for index in folders.indices {
            var end = 0
            for file in files.filter({ $0.folder == index && $0.size > 0 }).sorted(by: { $0.offset < $1.offset }) {
                guard file.offset >= end else { throw invalid("file \(TerminalOutput.escaped(file.name)) overlaps another file") }
                end = file.offset + file.size
            }
        }
        return (folders, files, dataReserve)
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func extract(_ folder: Folder, members allMembers: [File], from data: Data, dataReserve: Int,
                                to directory: URL) throws {
        guard folder.compression & 0xF <= 1 else {
            throw invalid("unsupported compression type \(folder.compression & 0xF)")
        }
        let compressed = folder.compression & 0xF == 1
        let members = allMembers.filter { $0.size > 0 }
        let end = members.map { $0.offset + $0.size }.max() ?? 0
        var window = [UInt8]()
        window.reserveCapacity(windowSize * 2 + 1024)
        var position = 0
        var cursor = folder.dataOffset
        var next = 0
        // Members are sorted and do not overlap (see parse), so at most one file is open.
        var current: (file: File, handle: FileHandle)?
        defer { try? current?.handle.close() }

        func open(_ file: File) throws -> FileHandle {
            let path = directory.appendingPathComponent(file.name).path
            let descriptor = Glibc.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard descriptor >= 0 else {
                throw InzoneError.message("Cannot create extracted file \(TerminalOutput.escaped(file.name)).")
            }
            return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }
        for file in allMembers where file.size == 0 { try open(file).close() }

        for _ in 0..<folder.blockCount where position < end {
            try require(data, cursor + 8 + dataReserve)
            let compressedSize = u16(data, cursor + 4)
            let uncompressedSize = u16(data, cursor + 6)
            let payload = data.startIndex + cursor + 8 + dataReserve
            try require(data, payload - data.startIndex + compressedSize)
            // CFDATA checksum over the data, then cbData and cbUncomp; zero means none was stored.
            let stored = UInt32(u32(data, cursor))
            if stored != 0 {
                let sum = checksum(data, payload..<(payload + compressedSize), seed: 0)
                let header = data.startIndex + cursor + 4
                guard checksum(data, header..<(header + 4), seed: sum) == stored else { throw invalid("block checksum mismatch") }
            }
            let history = window.count
            if compressed {
                guard uncompressedSize <= windowSize, compressedSize >= 2,
                      data[payload] == 0x43, data[payload + 1] == 0x4B else { throw invalid("invalid MSZIP block") }
                let produced = try data[(payload + 2)..<(payload + compressedSize)].withUnsafeBytes { raw in
                    try Inflate.decode(raw.bindMemory(to: UInt8.self), into: &window, limit: uncompressedSize)
                }
                guard produced == uncompressedSize else { throw invalid("MSZIP block size mismatch") }
            } else {
                guard compressedSize == uncompressedSize else { throw invalid("stored block size mismatch") }
                window.append(contentsOf: data[payload..<(payload + compressedSize)])
            }
            cursor = payload - data.startIndex + compressedSize

            let blockStart = position
            let blockEnd = position + uncompressedSize
            while true {
                if current == nil {
                    guard next < members.count, members[next].offset < blockEnd else { break }
                    current = (members[next], try open(members[next]))
                    next += 1
                }
                guard let entry = current else { break }
                let start = max(entry.file.offset, blockStart)
                let stop = min(entry.file.offset + entry.file.size, blockEnd)
                if start < stop {
                    try entry.handle.write(contentsOf: window[(history + start - blockStart)..<(history + stop - blockStart)])
                }
                // A file that continues past this block stays open for the next one.
                guard entry.file.offset + entry.file.size <= blockEnd else { break }
                try entry.handle.close()
                current = nil
            }
            position = blockEnd
            if window.count > windowSize { window.removeFirst(window.count - windowSize) }
        }
        guard position >= end, next == members.count, current == nil else { throw invalid("folder data is truncated") }
    }

    /// The [MS-CAB] CFDATA checksum: little-endian words XORed together, then the remaining bytes.
    static func checksum(_ data: Data, _ range: Range<Int>, seed: UInt32) -> UInt32 {
        var sum = seed
        var index = range.lowerBound
        while index + 4 <= range.upperBound {
            sum ^= UInt32(data[index]) | UInt32(data[index + 1]) << 8 | UInt32(data[index + 2]) << 16
                | UInt32(data[index + 3]) << 24
            index += 4
        }
        switch range.upperBound - index {
        case 3: sum ^= UInt32(data[index]) << 16 | UInt32(data[index + 1]) << 8 | UInt32(data[index + 2])
        case 2: sum ^= UInt32(data[index]) << 8 | UInt32(data[index + 1])
        case 1: sum ^= UInt32(data[index])
        default: break
        }
        return sum
    }

    // MARK: - Primitives

    private static func require(_ data: Data, _ end: Int) throws {
        guard end <= data.count else { throw invalid("structure outside the cabinet") }
    }

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        let start = data.startIndex + offset
        return Int(data[start]) | Int(data[start + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        u16(data, offset) | u16(data, offset + 2) << 16
    }

    private static func invalid(_ detail: String) -> InzoneError {
        InzoneError.message("Unexpected INZONE Hub cabinet: \(detail).")
    }
}
