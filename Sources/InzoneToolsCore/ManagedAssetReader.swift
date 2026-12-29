import Foundation
import InzoneCore

/// Reads the Sony EQ tables and preset gains directly from `inzonehub.dll` metadata and IL,
/// replacing the former ILSpy decompilation step. Nothing in the assembly is executed.
enum ManagedAssetReader {
    static let equalizerTypeNamespace = "PCWidget.ViewModel"
    static let equalizerTypeName = "ApoFileCommunication"
    static let equalizerTableTypeName = "EqParamTable"
    static let presetTypeNamespace = "PCWidget.ViewModel"
    static let presetTypeName = "SoundQualitySettingsViewModel"
    static let presetEnumNamespace = "PCWidget.Model"
    static let presetEnumName = "EQ_PRESET"

    /// `System.Decimal` constant as encoded by its `(lo, mid, hi, negative, scale)` constructor.
    struct DecimalConstant: Equatable {
        var magnitude: [UInt32]  // lo, mid, hi
        var negative: Bool
        var scale: Int

        static func integer(_ value: Int64) -> DecimalConstant {
            let magnitude = value.magnitude
            return DecimalConstant(magnitude: [UInt32(truncatingIfNeeded: magnitude), UInt32(truncatingIfNeeded: magnitude >> 32), 0],
                                   negative: value < 0, scale: 0)
        }

        /// Exact decimal text, parsed the same way as the former decompiled-source path.
        var text: String {
            var words = magnitude
            var digits = [Character]()
            repeat {
                var remainder: UInt64 = 0
                for index in words.indices.reversed() {
                    let current = remainder << 32 | UInt64(words[index])
                    words[index] = UInt32(current / 10)
                    remainder = current % 10
                }
                digits.append(Character(String(remainder)))
            } while words.contains(where: { $0 != 0 })
            while digits.count <= scale { digits.append("0") }
            var result = String(digits.reversed())
            if scale > 0 { result.insert(".", at: result.index(result.endIndex, offsetBy: -scale)) }
            return (negative ? "-" : "") + result
        }

        var doubleValue: Double? { Double(text).flatMap { $0.isFinite ? $0 : nil } }
    }

    // MARK: - EQ tables

    /// Returns `Table*` fields of `ApoFileCommunication/EqParamTable` keyed by their suffix (e.g. `31_5`).
    static func equalizerTables(_ assembly: ManagedAssembly) throws -> [String: [[Double]]] {
        let outer = try assembly.typeDef(namespace: equalizerTypeNamespace, name: equalizerTypeName)
        let type = try assembly.typeDef(namespace: "", name: equalizerTableTypeName, enclosing: outer)
        guard let initializer = try assembly.methods(of: type).first(where: { try assembly.methodName($0) == ".cctor" }) else {
            throw InzoneError.message("Missing Sony EQ table initializer.")
        }

        var stack = [Value]()
        var arrays = [(rows: Int, columns: Int, values: [DecimalConstant?])]()
        var assignments = [String: Int]()
        func pop() -> Value { stack.popLast() ?? .unknown }

        for instruction in try assembly.instructions(ofMethod: initializer) {
            if let value = instruction.integerConstant {
                stack.append(.integer(value))
                continue
            }
            switch instruction.opcode {
            case 0x25:  // dup
                stack.append(stack.last ?? .unknown)
            case 0x73:  // newobj
                let member = try assembly.member(instruction.token!)
                let parameters = try parameterTypes(member.signature)
                if member.owner == "System.Decimal", member.name == ".ctor" {
                    let arguments = (0..<parameters.count).map { _ in pop() }.reversed().map { $0 }
                    stack.append(decimal(parameters, arguments).map(Value.decimal) ?? .unknown)
                } else if member.owner == "[]", member.name == ".ctor", parameters == [0x08, 0x08],
                          case .integer(let columns) = pop(), case .integer(let rows) = pop(),
                          (1...64).contains(rows), (1...64).contains(columns) {
                    arrays.append((Int(rows), Int(columns), Array(repeating: nil, count: Int(rows * columns))))
                    stack.append(.array(arrays.count - 1))
                } else {
                    stack.removeAll()
                }
            case 0x7E:  // ldsfld
                let member = try assembly.member(instruction.token!)
                let known: [String: Int64] = ["Zero": 0, "One": 1, "MinusOne": -1]
                if member.owner == "System.Decimal", let value = known[member.name] {
                    stack.append(.decimal(.integer(value)))
                } else {
                    stack.removeAll()
                }
            case 0x28:  // call
                let member = try assembly.member(instruction.token!)
                if member.owner == "[]", member.name == "Set", stack.count >= 4,
                   case .decimal(let value) = pop(), case .integer(let column) = pop(),
                   case .integer(let row) = pop(), case .array(let index) = pop(),
                   row >= 0, column >= 0, row < arrays[index].rows, column < arrays[index].columns {
                    arrays[index].values[Int(row) * arrays[index].columns + Int(column)] = value
                } else {
                    stack.removeAll()
                }
            case 0x80:  // stsfld
                let member = try assembly.member(instruction.token!)
                if case .array(let index) = pop(), member.name.hasPrefix("Table") {
                    guard assignments.updateValue(index, forKey: String(member.name.dropFirst(5))) == nil else {
                        throw InzoneError.message("Unexpected duplicate Sony EQ table: \(TerminalOutput.escaped(member.name)).")
                    }
                }
                stack.removeAll()
            default:
                stack.removeAll()
            }
        }

        var tables = [String: [[Double]]]()
        for (name, index) in assignments {
            let array = arrays[index]
            // C# omits zero-valued elements from array initializers; they keep the default value.
            let rows = try (0..<array.rows).map { row in
                try (0..<array.columns).map { column -> Double in
                    guard let value = array.values[row * array.columns + column] else { return 0 }
                    guard let number = value.doubleValue else {
                        throw InzoneError.message(
                            "Unexpected Sony EQ table: invalid coefficient in \(TerminalOutput.escaped(name))."
                        )
                    }
                    return number
                }
            }
            tables[name] = rows
        }
        return tables
    }

    private static func decimal(_ parameters: [UInt8], _ arguments: [Value]) -> DecimalConstant? {
        func integer(_ value: Value) -> Int64? { if case .integer(let number) = value { return number }; return nil }
        switch parameters {
        case [0x08], [0x0A]:  // int32, int64
            return integer(arguments[0]).map(DecimalConstant.integer)
        case [0x09]:  // uint32
            return integer(arguments[0]).map { DecimalConstant.integer(Int64(UInt32(truncatingIfNeeded: $0))) }
        case [0x08, 0x08, 0x08, 0x02, 0x05]:  // lo, mid, hi, isNegative, scale
            guard let lo = integer(arguments[0]), let mid = integer(arguments[1]), let hi = integer(arguments[2]),
                  let negative = integer(arguments[3]), let scale = integer(arguments[4]), (0...28).contains(scale) else {
                return nil
            }
            return DecimalConstant(magnitude: [lo, mid, hi].map { UInt32(truncatingIfNeeded: $0) },
                                   negative: negative != 0, scale: Int(scale))
        default:
            return nil
        }
    }

    private enum Value { case integer(Int64), decimal(DecimalConstant), array(Int), unknown }

    /// Primitive parameter element types of a method signature; non-primitive parameters reject the signature.
    static func parameterTypes(_ signature: [UInt8]) throws -> [UInt8] {
        guard signature.count >= 3 else { return [] }
        var position = 1
        let count = try ManagedAssembly.compressedInteger(signature, &position, limit: signature.count)
        guard position < signature.count else { return [] }
        position += 1  // primitive return type (void for constructors and setters)
        guard position + count <= signature.count else { return [] }
        return Array(signature[position..<(position + count)])
    }

    // MARK: - Presets

    /// Layout assumption: each `EQ_PRESET` case of the pinned assembly assigns its gains within this many
    /// instructions of its switch target, before the case branches away. Scanning stops there.
    static let presetCaseInstructionLimit = 512

    /// Returns the constant EQ gains assigned per `EQ_PRESET` case, keyed by preset name and band field.
    ///
    /// A gain is an integer constant followed by a call to a `set_EQGain_*` property setter of
    /// `SoundQualitySettingsViewModel` itself. Calls through `MethodSpec` tokens (generic methods) are
    /// skipped; any other token that does not resolve is an error.
    static func presetGains(_ assembly: ManagedAssembly) throws -> [String: [String: Int]] {
        let names = try assembly.enumConstants(of: assembly.typeDef(namespace: presetEnumNamespace, name: presetEnumName))
        let type = try assembly.typeDef(namespace: presetTypeNamespace, name: presetTypeName)
        let owner = presetTypeNamespace + "." + presetTypeName
        var result = [String: [String: Int]]()
        for method in try assembly.methods(of: type) {
            guard try assembly.cell(.methodDef, method, 0) != 0 else { continue }
            let code = try assembly.instructions(ofMethod: method)
            let index = Dictionary(uniqueKeysWithValues: code.enumerated().map { ($1.offset, $0) })
            for (position, instruction) in code.enumerated() {
                guard case .switchTargets(let targets) = instruction.operand else { continue }
                var base: Int64 = 0
                if position >= 2, code[position - 1].opcode == 0x59, let offset = code[position - 2].integerConstant {
                    base = offset
                }
                for (caseIndex, target) in targets.enumerated() {
                    let (value, overflow) = base.addingReportingOverflow(Int64(caseIndex))
                    guard !overflow, let name = names[value], var cursor = index[target] else { continue }
                    var gains = [String: Int]()
                    while cursor < code.count, cursor - index[target]! < presetCaseInstructionLimit {
                        let current = code[cursor]
                        if [0x28, 0x6F].contains(current.opcode), let token = current.token, token >> 24 != 0x2B {
                            let member = try assembly.member(token)
                            if member.owner == owner, member.name.hasPrefix("set_EQGain_"),
                               cursor > 0, let gain = code[cursor - 1].integerConstant,
                               let value = Int(exactly: gain) {
                                gains[String(member.name.dropFirst(4))] = value
                            }
                        }
                        if [0x2A, 0x38, 0x2B, 0xDD, 0xDE, 0x45].contains(current.opcode), cursor != index[target] { break }
                        cursor += 1
                    }
                    guard !gains.isEmpty else { continue }
                    if let existing = result[name], existing != gains {
                        throw InzoneError.message("Conflicting Sony preset definitions: \(TerminalOutput.escaped(name)).")
                    }
                    result[name] = gains
                }
            }
        }
        return result
    }
}
