import Foundation
import InzoneCore

/// Minimal read-only ECMA-335 reader for the pinned INZONE Hub managed assembly.
///
/// It parses the PE image, the CLI metadata tables, and IL method bodies so asset
/// preparation can read constant initializers without decompiling or executing any
/// Windows code. Only the features needed by `AssetExport` are implemented; anything
/// unexpected is rejected rather than guessed.
struct ManagedAssembly {
    enum Table: Int {
        case module = 0x00, typeRef = 0x01, typeDef = 0x02, field = 0x04, methodDef = 0x06
        case memberRef = 0x0A, constant = 0x0B, typeSpec = 0x1B, nestedClass = 0x29
    }

    struct Instruction {
        enum Operand {
            case none
            case integer(Int64)
            case token(UInt32)
            case branch(Int)
            case switchTargets([Int])
        }

        let offset: Int
        let opcode: UInt16
        let operand: Operand
        let nextOffset: Int

        var integerConstant: Int64? {
            switch opcode {
            case 0x15: return -1
            case 0x16...0x1E: return Int64(opcode) - 0x16
            case 0x1F, 0x20, 0x21:
                if case .integer(let value) = operand { return value }
                return nil
            default: return nil
            }
        }

        var token: UInt32? {
            if case .token(let token) = operand { return token }
            return nil
        }
    }

    /// Resolved reference to a field or method, enough to identify well-known members.
    struct MemberName: Equatable {
        let owner: String
        let name: String
        let signature: [UInt8]
    }

    private let bytes: [UInt8]
    private let sections: [(virtualAddress: Int, virtualSize: Int, rawOffset: Int, rawSize: Int)]
    private let stringsHeap: Range<Int>
    private let blobHeap: Range<Int>
    private let rowCounts: [Int]
    private let tableOffsets: [Int]
    private let rowSizes: [Int]
    private let columnLayouts: [[(offset: Int, width: Int)]]

    init(contentsOf url: URL) throws {
        try self.init(bytes: [UInt8](Data(contentsOf: url)))
    }

    init(bytes: [UInt8]) throws {
        self.bytes = bytes
        func u16(_ offset: Int) throws -> Int { try Self.read(bytes, offset, width: 2) }
        func u32(_ offset: Int) throws -> Int { try Self.read(bytes, offset, width: 4) }

        guard try u16(0) == 0x5A4D else { throw Self.invalid("missing MZ header") }
        let pe = try u32(0x3C)
        guard try u32(pe) == 0x0000_4550 else { throw Self.invalid("missing PE signature") }
        let coff = pe + 4
        let sectionCount = try u16(coff + 2)
        let optionalSize = try u16(coff + 16)
        let optional = coff + 20
        let directories: Int
        switch try u16(optional) {
        case 0x10B: directories = optional + 96
        case 0x20B: directories = optional + 112
        default: throw Self.invalid("unknown optional header")
        }
        // NumberOfRvaAndSizes precedes the data directories; entry 14 is the CLI header.
        guard try u32(directories - 4) >= 15, directories + 15 * 8 <= optional + optionalSize else {
            throw Self.invalid("missing CLI header directory")
        }
        let cliRVA = try u32(directories + 14 * 8)
        guard cliRVA != 0 else { throw Self.invalid("not a managed assembly") }
        var sections = [(virtualAddress: Int, virtualSize: Int, rawOffset: Int, rawSize: Int)]()
        for index in 0..<sectionCount {
            let header = optional + optionalSize + index * 40
            sections.append((try u32(header + 12), try u32(header + 8), try u32(header + 20), try u32(header + 16)))
        }
        self.sections = sections
        func offset(_ rva: Int) throws -> Int { try Self.fileOffset(rva, sections: sections, count: bytes.count) }

        let cli = try offset(cliRVA)
        let metadata = try offset(try u32(cli + 8))
        guard try u32(metadata) == 0x424A_5342 else { throw Self.invalid("missing metadata signature") }
        var cursor = metadata + 16 + (try u32(metadata + 12))
        let streamCount = try u16(cursor + 2)
        cursor += 4
        var streams = [String: Range<Int>]()
        for _ in 0..<streamCount {
            let start = metadata + (try u32(cursor))
            let size = try u32(cursor + 4)
            cursor += 8
            guard cursor < bytes.count, let terminator = bytes[cursor...].prefix(32).firstIndex(of: 0) else {
                throw Self.invalid("unterminated stream name")
            }
            let name = String(decoding: bytes[cursor..<terminator], as: UTF8.self)
            cursor = (terminator + 4) & ~3
            guard start + size <= bytes.count else { throw Self.invalid("stream outside the image") }
            streams[name] = start..<(start + size)
        }
        guard streams["#-"] == nil else { throw Self.invalid("uncompressed metadata is not supported") }
        guard let tables = streams["#~"], let strings = streams["#Strings"], let blob = streams["#Blob"] else {
            throw Self.invalid("missing metadata streams")
        }
        stringsHeap = strings
        blobHeap = blob

        // The #~ header is 24 bytes: reserved, versions, HeapSizes, reserved, Valid, Sorted.
        guard tables.count >= 24 else { throw Self.invalid("metadata table stream is too short") }
        let heapSizes = bytes[tables.lowerBound + 6]
        let valid = try Self.read(bytes, tables.lowerBound + 8, width: 8)
        guard valid >> Self.schemas.count == 0 else { throw Self.invalid("unsupported metadata table") }
        var counts = [Int](repeating: 0, count: Self.schemas.count)
        cursor = tables.lowerBound + 24
        for index in counts.indices where valid & (1 << index) != 0 {
            guard cursor + 4 <= tables.upperBound else { throw Self.invalid("metadata row counts exceed their stream") }
            counts[index] = try u32(cursor)
            cursor += 4
        }
        if heapSizes & 0x40 != 0 { cursor += 4 }
        rowCounts = counts

        let stringWidth = heapSizes & 0x01 != 0 ? 4 : 2
        let guidWidth = heapSizes & 0x02 != 0 ? 4 : 2
        let blobWidth = heapSizes & 0x04 != 0 ? 4 : 2
        func width(_ column: Column) -> Int {
            switch column {
            case .u8: return 1
            case .u16: return 2
            case .u32: return 4
            case .string: return stringWidth
            case .guid: return guidWidth
            case .blob: return blobWidth
            case .table(let table): return counts[table] < 0x1_0000 ? 2 : 4
            case .coded(let coded):
                let maximum = coded.tables.map { $0 < 0 ? 0 : counts[$0] }.max() ?? 0
                return maximum < (1 << (16 - coded.tagBits)) ? 2 : 4
            }
        }
        var layouts = [[(offset: Int, width: Int)]]()
        var sizes = [Int]()
        var offsets = [Int]()
        for schema in Self.schemas {
            var position = 0
            var layout = [(offset: Int, width: Int)]()
            for column in schema {
                let size = width(column)
                layout.append((position, size))
                position += size
            }
            layouts.append(layout)
            sizes.append(position)
        }
        for index in counts.indices {
            offsets.append(cursor)
            cursor += counts[index] * sizes[index]
        }
        guard cursor <= tables.upperBound else { throw Self.invalid("metadata tables exceed their stream") }
        columnLayouts = layouts
        rowSizes = sizes
        tableOffsets = offsets
    }

    // MARK: - Metadata queries

    func rows(_ table: Table) -> Int { rowCounts[table.rawValue] }

    func cell(_ table: Table, _ row: Int, _ column: Int) throws -> Int {
        guard row >= 1, row <= rowCounts[table.rawValue] else { throw Self.invalid("row outside table \(table)") }
        let layout = columnLayouts[table.rawValue][column]
        return try Self.read(bytes, tableOffsets[table.rawValue] + (row - 1) * rowSizes[table.rawValue] + layout.offset,
                             width: layout.width)
    }

    func string(_ index: Int) throws -> String {
        let start = stringsHeap.lowerBound + index
        guard start < stringsHeap.upperBound,
              let end = bytes[start..<stringsHeap.upperBound].firstIndex(of: 0) else {
            throw Self.invalid("string outside heap")
        }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    func blob(_ index: Int) throws -> [UInt8] {
        var position = blobHeap.lowerBound + index
        let length = try Self.compressedInteger(bytes, &position, limit: blobHeap.upperBound)
        guard position + length <= blobHeap.upperBound else { throw Self.invalid("blob outside heap") }
        return Array(bytes[position..<(position + length)])
    }

    /// Finds a top-level type, or a nested type when `enclosing` is given.
    func typeDef(namespace: String, name: String, enclosing: Int? = nil) throws -> Int {
        var nested = Set<Int>()
        for row in stride(from: 1, through: rows(.nestedClass), by: 1) {
            let parent = try cell(.nestedClass, row, 1)
            if enclosing == nil || parent == enclosing {
                nested.insert(try cell(.nestedClass, row, 0))
            }
        }
        var found = [Int]()
        for row in stride(from: 1, through: rows(.typeDef), by: 1) {
            let typeName = try string(cell(.typeDef, row, 1))
            let typeNamespace = try string(cell(.typeDef, row, 2))
            // Generic types carry their arity in metadata, e.g. CustomEnumConverter`1.
            let arity = typeName.hasPrefix(name + "`") ? typeName.dropFirst(name.count + 1) : nil
            guard typeName == name || (arity.map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } ?? false),
                  typeNamespace == namespace else { continue }
            if enclosing == nil ? !nested.contains(row) : nested.contains(row) { found.append(row) }
        }
        guard found.count == 1 else {
            throw InzoneError.message("Managed type not found exactly once: "
                + TerminalOutput.escaped(namespace + "." + name))
        }
        return found[0]
    }

    private func memberRange(_ type: Int, column: Int, table: Table) throws -> Range<Int> {
        let start = try cell(.typeDef, type, column)
        let end = type < rows(.typeDef) ? try cell(.typeDef, type + 1, column) : rows(table) + 1
        guard start >= 1, start <= end, end <= rows(table) + 1 else { throw Self.invalid("member list out of order") }
        return start..<end
    }

    func fields(of type: Int) throws -> Range<Int> { try memberRange(type, column: 4, table: .field) }
    func methods(of type: Int) throws -> Range<Int> { try memberRange(type, column: 5, table: .methodDef) }
    func fieldName(_ row: Int) throws -> String { try string(cell(.field, row, 1)) }
    func methodName(_ row: Int) throws -> String { try string(cell(.methodDef, row, 3)) }

    /// Integer constants of an enum's literal fields, keyed by value.
    func enumConstants(of type: Int) throws -> [Int64: String] {
        let members = try fields(of: type)
        var result = [Int64: String]()
        for row in stride(from: 1, through: rows(.constant), by: 1) {
            let parent = try cell(.constant, row, 1)
            guard parent & 0x3 == 0, members.contains(parent >> 2) else { continue }
            let value = try blob(cell(.constant, row, 2))
            let elementType = try cell(.constant, row, 0) & 0xFF
            guard [0x04, 0x05, 0x06, 0x07, 0x08, 0x09].contains(elementType), [1, 2, 4].contains(value.count) else {
                throw Self.invalid("unsupported enum constant")
            }
            var number = Int64(0)
            for (index, byte) in value.enumerated() { number |= Int64(byte) << (8 * index) }
            let signed = [0x04, 0x06, 0x08].contains(elementType)
            if signed, value.last! & 0x80 != 0 { number -= Int64(1) << (8 * value.count) }
            result[number] = try fieldName(parent >> 2)
        }
        return result
    }

    /// `Namespace.Name` of a type definition; nested types have no namespace.
    func typeName(_ row: Int) throws -> String {
        let namespace = try string(cell(.typeDef, row, 2))
        let name = try string(cell(.typeDef, row, 1))
        return namespace.isEmpty ? name : namespace + "." + name
    }

    /// The type definition whose field or method list contains `row`. ECMA-335 II.22.37 orders the
    /// lists: each type owns the rows from its start up to the next type's start.
    private func definingType(of row: Int, column: Int, table: Table) throws -> String {
        var low = 1
        var high = rows(.typeDef)
        var found: Int?
        while low <= high {
            let middle = (low + high) / 2
            if try cell(.typeDef, middle, column) <= row {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        guard let type = found, try memberRange(type, column: column, table: table).contains(row) else {
            throw Self.invalid("member without a defining type")
        }
        return try typeName(type)
    }

    /// Resolves a field or method token (`Field`, `MethodDef`, or `MemberRef`).
    func member(_ token: UInt32) throws -> MemberName {
        let row = Int(token & 0x00FF_FFFF)
        switch Int(token >> 24) {
        case Table.field.rawValue:
            return MemberName(owner: try definingType(of: row, column: 4, table: .field), name: try fieldName(row),
                              signature: try blob(cell(.field, row, 2)))
        case Table.methodDef.rawValue:
            return MemberName(owner: try definingType(of: row, column: 5, table: .methodDef), name: try methodName(row),
                              signature: try blob(cell(.methodDef, row, 4)))
        case Table.memberRef.rawValue:
            let parent = try cell(.memberRef, row, 0)
            let owner: String
            switch parent & 0x7 {
            case 0: owner = try typeName(parent >> 3)
            case 1:
                let reference = parent >> 3
                owner = try string(cell(.typeRef, reference, 2)) + "." + string(cell(.typeRef, reference, 1))
            case 4: owner = "[]"
            default: owner = "?"
            }
            return MemberName(owner: owner, name: try string(cell(.memberRef, row, 1)),
                              signature: try blob(cell(.memberRef, row, 2)))
        default:
            throw Self.invalid("unexpected member token")
        }
    }

    // MARK: - IL

    func instructions(ofMethod row: Int) throws -> [Instruction] {
        let rva = try cell(.methodDef, row, 0)
        guard rva != 0 else { throw Self.invalid("method has no body") }
        let header = try Self.fileOffset(rva, sections: sections, count: bytes.count)
        let code: Range<Int>
        switch bytes[header] & 0x3 {
        case 0x2:
            code = (header + 1)..<(header + 1 + Int(bytes[header] >> 2))
        case 0x3:
            // Fat header: flags and size (in dwords, at least 3), MaxStack, CodeSize, LocalVarSigTok.
            guard header + 12 <= bytes.count else { throw Self.invalid("method header outside the image") }
            let headerSize = Int(bytes[header + 1] >> 4) * 4
            guard headerSize >= 12 else { throw Self.invalid("invalid fat method header") }
            let size = try Self.read(bytes, header + 4, width: 4)
            code = (header + headerSize)..<(header + headerSize + size)
        default:
            throw Self.invalid("unknown method header")
        }
        guard code.upperBound <= bytes.count else { throw Self.invalid("method body outside the image") }
        return try Self.decode(Array(bytes[code]))
    }

    static func decode(_ code: [UInt8]) throws -> [Instruction] {
        var result = [Instruction]()
        var position = 0
        func signed(_ offset: Int, _ width: Int) throws -> Int64 {
            let raw = try read(code, offset, width: width)
            let bits = width * 8
            // An 8-byte read already holds the two's-complement bit pattern in Int.
            return bits == 64 ? Int64(raw) : Int64(raw) - (raw >= 1 << (bits - 1) ? Int64(1) << bits : 0)
        }
        while position < code.count {
            let start = position
            var opcode = UInt16(code[position])
            position += 1
            if opcode == 0xFE {
                guard position < code.count else { throw invalid("truncated two-byte opcode") }
                opcode = 0xFE00 | UInt16(code[position])
                position += 1
            }
            let operand: Instruction.Operand
            switch opcode {
            case 0x1F:
                operand = .integer(try signed(position, 1)); position += 1
            case 0x20:
                operand = .integer(try signed(position, 4)); position += 4
            case 0x21:
                operand = .integer(try signed(position, 8)); position += 8
            case 0x2B...0x37, 0xDE:
                let delta = try signed(position, 1); position += 1
                operand = .branch(position + Int(delta))
            case 0x38...0x44, 0xDD:
                let delta = try signed(position, 4); position += 4
                operand = .branch(position + Int(delta))
            case 0x45:
                let count = try read(code, position, width: 4)
                guard count <= code.count / 4 else { throw invalid("switch table too large") }
                position += 4
                let base = position + count * 4
                var targets = [Int]()
                for index in 0..<count { targets.append(base + Int(try signed(position + index * 4, 4))) }
                position = base
                operand = .switchTargets(targets)
            case 0x27, 0x28, 0x29, 0x6F...0x75, 0x79, 0x7B...0x81, 0x8C, 0x8D, 0x8F, 0xA3, 0xA4, 0xA5, 0xC2, 0xC6, 0xD0,
                 0xFE06, 0xFE07, 0xFE15, 0xFE16, 0xFE1C:
                operand = .token(UInt32(try read(code, position, width: 4))); position += 4
            case 0x22:
                operand = .none; position += 4
            case 0x23:
                operand = .none; position += 8
            case 0x0E...0x13, 0xFE12, 0xFE19:
                operand = .integer(Int64(try read(code, position, width: 1))); position += 1
            case 0xFE09...0xFE0E:
                operand = .integer(Int64(try read(code, position, width: 2))); position += 2
            case 0x00...0x0D, 0x14...0x1E, 0x25, 0x26, 0x2A, 0x46...0x6E, 0x76, 0x7A, 0x82...0x8B, 0x8E, 0x90...0xA2,
                 0xB3...0xBA, 0xC3, 0xD1...0xDC, 0xDF, 0xE0,
                 0xFE00...0xFE05, 0xFE0F, 0xFE11, 0xFE13, 0xFE14, 0xFE17, 0xFE18, 0xFE1A, 0xFE1D, 0xFE1E:
                operand = .none
            default:
                throw invalid(String(format: "unknown IL opcode 0x%X at IL_%04x", opcode, start))
            }
            guard position <= code.count else { throw invalid("truncated IL operand") }
            result.append(Instruction(offset: start, opcode: opcode, operand: operand, nextOffset: position))
        }
        return result
    }

    // MARK: - Primitives

    /// File offset of an RVA, inside a section's virtual or raw extent and inside the file.
    private static func fileOffset(
        _ rva: Int, sections: [(virtualAddress: Int, virtualSize: Int, rawOffset: Int, rawSize: Int)], count: Int
    ) throws -> Int {
        for section in sections where rva >= section.virtualAddress
            && rva < section.virtualAddress + max(section.virtualSize, section.rawSize) {
            let result = section.rawOffset + (rva - section.virtualAddress)
            guard result < count else { break }
            return result
        }
        throw invalid("RVA outside the image")
    }

    private static func read(_ bytes: [UInt8], _ offset: Int, width: Int) throws -> Int {
        guard offset >= 0, offset + width <= bytes.count else { throw invalid("read outside the image") }
        var value = 0
        for index in (0..<width).reversed() { value = value << 8 | Int(bytes[offset + index]) }
        return value
    }

    static func compressedInteger(_ bytes: [UInt8], _ position: inout Int, limit: Int) throws -> Int {
        guard position < limit else { throw invalid("compressed integer outside heap") }
        let first = Int(bytes[position])
        let length = first & 0x80 == 0 ? 1 : (first & 0xC0 == 0x80 ? 2 : (first & 0xE0 == 0xC0 ? 4 : 0))
        guard length > 0, position + length <= limit else { throw invalid("invalid compressed integer") }
        var value = first & (length == 1 ? 0x7F : (length == 2 ? 0x3F : 0x1F))
        for index in 1..<max(length, 1) where length > 1 { value = value << 8 | Int(bytes[position + index]) }
        position += length
        return value
    }

    private static func invalid(_ detail: String) -> InzoneError {
        InzoneError.message("Unexpected INZONE Hub managed assembly: \(detail).")
    }

    // MARK: - ECMA-335 II.22 table schemas

    private struct Coded {
        let tables: [Int]
        var tagBits: Int {
            var bits = 0
            while 1 << bits < tables.count { bits += 1 }
            return bits
        }
    }

    private enum Column {
        case u8, u16, u32, string, guid, blob
        case table(Int)
        case coded(Coded)
    }

    private static let typeDefOrRef = Coded(tables: [0x02, 0x01, 0x1B])
    private static let hasConstant = Coded(tables: [0x04, 0x08, 0x17])
    private static let hasCustomAttribute = Coded(tables: [
        0x06, 0x04, 0x01, 0x02, 0x08, 0x09, 0x0A, 0x00, 0x0E, 0x17, 0x14,
        0x11, 0x1A, 0x1B, 0x20, 0x23, 0x26, 0x27, 0x28, 0x2A, 0x2C, 0x2B,
    ])
    private static let hasFieldMarshal = Coded(tables: [0x04, 0x08])
    private static let hasDeclSecurity = Coded(tables: [0x02, 0x06, 0x20])
    private static let memberRefParent = Coded(tables: [0x02, 0x01, 0x1A, 0x06, 0x1B])
    private static let hasSemantics = Coded(tables: [0x14, 0x17])
    private static let methodDefOrRef = Coded(tables: [0x06, 0x0A])
    private static let memberForwarded = Coded(tables: [0x04, 0x06])
    private static let implementation = Coded(tables: [0x26, 0x23, 0x27])
    private static let customAttributeType = Coded(tables: [-1, -1, 0x06, 0x0A, -1])
    private static let resolutionScope = Coded(tables: [0x00, 0x1A, 0x23, 0x01])
    private static let typeOrMethodDef = Coded(tables: [0x02, 0x06])

    private static let schemas: [[Column]] = [
        /* 0x00 Module */ [.u16, .string, .guid, .guid, .guid],
        /* 0x01 TypeRef */ [.coded(resolutionScope), .string, .string],
        /* 0x02 TypeDef */ [.u32, .string, .string, .coded(typeDefOrRef), .table(0x04), .table(0x06)],
        /* 0x03 FieldPtr */ [.table(0x04)],
        /* 0x04 Field */ [.u16, .string, .blob],
        /* 0x05 MethodPtr */ [.table(0x06)],
        /* 0x06 MethodDef */ [.u32, .u16, .u16, .string, .blob, .table(0x08)],
        /* 0x07 ParamPtr */ [.table(0x08)],
        /* 0x08 Param */ [.u16, .u16, .string],
        /* 0x09 InterfaceImpl */ [.table(0x02), .coded(typeDefOrRef)],
        /* 0x0A MemberRef */ [.coded(memberRefParent), .string, .blob],
        /* 0x0B Constant */ [.u16, .coded(hasConstant), .blob],
        /* 0x0C CustomAttribute */ [.coded(hasCustomAttribute), .coded(customAttributeType), .blob],
        /* 0x0D FieldMarshal */ [.coded(hasFieldMarshal), .blob],
        /* 0x0E DeclSecurity */ [.u16, .coded(hasDeclSecurity), .blob],
        /* 0x0F ClassLayout */ [.u16, .u32, .table(0x02)],
        /* 0x10 FieldLayout */ [.u32, .table(0x04)],
        /* 0x11 StandAloneSig */ [.blob],
        /* 0x12 EventMap */ [.table(0x02), .table(0x14)],
        /* 0x13 EventPtr */ [.table(0x14)],
        /* 0x14 Event */ [.u16, .string, .coded(typeDefOrRef)],
        /* 0x15 PropertyMap */ [.table(0x02), .table(0x17)],
        /* 0x16 PropertyPtr */ [.table(0x17)],
        /* 0x17 Property */ [.u16, .string, .blob],
        /* 0x18 MethodSemantics */ [.u16, .table(0x06), .coded(hasSemantics)],
        /* 0x19 MethodImpl */ [.table(0x02), .coded(methodDefOrRef), .coded(methodDefOrRef)],
        /* 0x1A ModuleRef */ [.string],
        /* 0x1B TypeSpec */ [.blob],
        /* 0x1C ImplMap */ [.u16, .coded(memberForwarded), .string, .table(0x1A)],
        /* 0x1D FieldRVA */ [.u32, .table(0x04)],
        /* 0x1E EncLog */ [.u32, .u32],
        /* 0x1F EncMap */ [.u32],
        /* 0x20 Assembly */ [.u32, .u16, .u16, .u16, .u16, .u32, .blob, .string, .string],
        /* 0x21 AssemblyProcessor */ [.u32],
        /* 0x22 AssemblyOS */ [.u32, .u32, .u32],
        /* 0x23 AssemblyRef */ [.u16, .u16, .u16, .u16, .u32, .blob, .string, .string, .blob],
        /* 0x24 AssemblyRefProcessor */ [.u32, .table(0x23)],
        /* 0x25 AssemblyRefOS */ [.u32, .u32, .u32, .table(0x23)],
        /* 0x26 File */ [.u32, .string, .blob],
        /* 0x27 ExportedType */ [.u32, .u32, .string, .string, .coded(implementation)],
        /* 0x28 ManifestResource */ [.u32, .u32, .string, .coded(implementation)],
        /* 0x29 NestedClass */ [.table(0x02), .table(0x02)],
        /* 0x2A GenericParam */ [.u16, .u16, .coded(typeOrMethodDef), .string],
        /* 0x2B MethodSpec */ [.coded(methodDefOrRef), .blob],
        /* 0x2C GenericParamConstraint */ [.table(0x2A), .coded(typeDefOrRef)],
    ]
}
