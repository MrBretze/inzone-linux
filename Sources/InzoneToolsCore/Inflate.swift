import InzoneCore

/// Raw DEFLATE (RFC 1951) decoder used for MSZIP cabinet blocks.
///
/// Output is appended to a caller-owned buffer so back-references can reach the history
/// of earlier blocks, as MSZIP requires. Malformed input throws; it never reads or writes
/// outside the given buffers.
enum Inflate {
    /// Decodes one DEFLATE stream from `input`, appending at most `limit` bytes to `output`.
    /// Decoding stops after the final block or once `limit` bytes were produced.
    /// Returns the number of bytes appended.
    @discardableResult
    static func decode(_ input: UnsafeBufferPointer<UInt8>, into output: inout [UInt8], limit: Int) throws -> Int {
        var reader = BitReader(input)
        let start = output.count
        let end = start + limit
        while output.count < end {
            let final = try reader.bits(1) == 1
            switch try reader.bits(2) {
            case 0:
                try reader.alignToByte()
                let length = try reader.bits(16)
                guard try reader.bits(16) == length ^ 0xFFFF else { throw invalid("stored block length mismatch") }
                guard output.count + length <= end else { throw invalid("stored block exceeds its frame") }
                try reader.copyBytes(length, into: &output)
            case 1:
                try codes(&reader, Self.fixedLiteral, Self.fixedDistance, &output, end)
            case 2:
                let (literal, distance) = try dynamicTables(&reader)
                try codes(&reader, literal, distance, &output, end)
            default:
                throw invalid("reserved block type")
            }
            if final { break }
        }
        return output.count - start
    }

    private static func codes(_ reader: inout BitReader, _ literal: Huffman, _ distance: Huffman,
                              _ output: inout [UInt8], _ end: Int) throws {
        while true {
            let symbol = try literal.decode(&reader)
            if symbol < 256 {
                guard output.count < end else { throw invalid("block exceeds its frame") }
                output.append(UInt8(symbol))
                continue
            }
            if symbol == 256 { return }
            let lengthIndex = symbol - 257
            guard lengthIndex < lengthBase.count else { throw invalid("invalid length symbol") }
            let length = lengthBase[lengthIndex] + (try reader.bits(lengthExtra[lengthIndex]))
            let distanceSymbol = try distance.decode(&reader)
            guard distanceSymbol < distanceBase.count else { throw invalid("invalid distance symbol") }
            let offset = distanceBase[distanceSymbol] + (try reader.bits(distanceExtra[distanceSymbol]))
            guard offset <= output.count else { throw invalid("distance before the start of the window") }
            guard output.count + length <= end else { throw invalid("match exceeds its frame") }
            var source = output.count - offset
            for _ in 0..<length {
                output.append(output[source])
                source += 1
            }
        }
    }

    private static func dynamicTables(_ reader: inout BitReader) throws -> (Huffman, Huffman) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw invalid("too many codes") }
        var codeLengths = [UInt8](repeating: 0, count: 19)
        for index in 0..<codeLengthCount { codeLengths[codeLengthOrder[index]] = UInt8(try reader.bits(3)) }
        let codeLengthCode = try Huffman(lengths: codeLengths)
        var lengths = [UInt8]()
        lengths.reserveCapacity(literalCount + distanceCount)
        while lengths.count < literalCount + distanceCount {
            let symbol = try codeLengthCode.decode(&reader)
            switch symbol {
            case 0...15:
                lengths.append(UInt8(symbol))
            case 16:
                guard let previous = lengths.last else { throw invalid("repeat without a previous length") }
                lengths.append(contentsOf: repeatElement(previous, count: 3 + (try reader.bits(2))))
            case 17:
                lengths.append(contentsOf: repeatElement(0, count: 3 + (try reader.bits(3))))
            default:
                lengths.append(contentsOf: repeatElement(0, count: 11 + (try reader.bits(7))))
            }
        }
        guard lengths.count == literalCount + distanceCount else { throw invalid("code lengths overflow") }
        guard lengths[256] != 0 else { throw invalid("missing end-of-block code") }
        return (try Huffman(lengths: lengths[0..<literalCount]),
                try Huffman(lengths: lengths[literalCount...]))
    }

    // MARK: - Tables

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                       257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                       8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static let fixedLiteral: Huffman = {
        var lengths = [UInt8](repeating: 8, count: 288)
        for index in 144..<256 { lengths[index] = 9 }
        for index in 256..<280 { lengths[index] = 7 }
        return try! Huffman(lengths: lengths)
    }()
    private static let fixedDistance = try! Huffman(lengths: [UInt8](repeating: 5, count: 30))

    static func invalid(_ detail: String) -> InzoneError {
        InzoneError.message("Invalid compressed cabinet data: \(detail).")
    }

    // MARK: - Bit reader

    struct BitReader {
        private let input: UnsafeBufferPointer<UInt8>
        private var position = 0
        private var buffer: UInt64 = 0
        private var count = 0

        init(_ input: UnsafeBufferPointer<UInt8>) { self.input = input }

        @inline(__always)
        mutating func refill() {
            while count <= 56, position < input.count {
                buffer |= UInt64(input[position]) << UInt64(count)
                position += 1
                count += 8
            }
        }

        @inline(__always)
        mutating func peek(_ width: Int) -> (value: Int, available: Int) {
            if count < width { refill() }
            return (Int(truncatingIfNeeded: buffer & ((1 << UInt64(width)) - 1)), count)
        }

        @inline(__always)
        mutating func consume(_ width: Int) {
            buffer >>= UInt64(width)
            count -= width
        }

        @inline(__always)
        mutating func bits(_ width: Int) throws -> Int {
            guard width > 0 else { return 0 }
            let (value, available) = peek(width)
            guard available >= width else { throw Inflate.invalid("unexpected end of block") }
            consume(width)
            return value
        }

        mutating func alignToByte() throws {
            consume(count % 8)
        }

        mutating func copyBytes(_ length: Int, into output: inout [UInt8]) throws {
            var remaining = length
            while remaining > 0, count >= 8 {
                output.append(UInt8(truncatingIfNeeded: buffer))
                consume(8)
                remaining -= 1
            }
            guard position + remaining <= input.count else { throw Inflate.invalid("stored block truncated") }
            output.append(contentsOf: input[position..<(position + remaining)])
            position += remaining
        }
    }

    // MARK: - Canonical Huffman decoding

    struct Huffman {
        static let fastBits = 10
        /// `symbol << 4 | length` for codes up to `fastBits` long, indexed by bit-reversed code; 0 when absent.
        private var fast = [UInt16](repeating: 0, count: 1 << fastBits)
        private var counts = [Int](repeating: 0, count: 16)
        private var symbols = [Int]()

        init<Lengths: Collection>(lengths: Lengths) throws where Lengths.Element == UInt8 {
            for length in lengths { counts[Int(length)] += 1 }
            counts[0] = 0
            var left = 1
            for length in 1...15 {
                left = left << 1 - counts[length]
                guard left >= 0 else { throw Inflate.invalid("over-subscribed Huffman code") }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for length in 1..<15 { offsets[length + 1] = offsets[length] + counts[length] }
            symbols = [Int](repeating: 0, count: offsets[15] + counts[15])
            var nextCode = [Int](repeating: 0, count: 16)
            var code = 0
            for length in 1...15 {
                code = (code + counts[length - 1]) << 1
                nextCode[length] = code
            }
            for (symbol, rawLength) in lengths.enumerated() where rawLength != 0 {
                let length = Int(rawLength)
                symbols[offsets[length]] = symbol
                offsets[length] += 1
                let code = nextCode[length]
                nextCode[length] += 1
                guard length <= Self.fastBits else { continue }
                var reversed = 0
                for bit in 0..<length where code & (1 << bit) != 0 { reversed |= 1 << (length - 1 - bit) }
                for index in stride(from: reversed, to: 1 << Self.fastBits, by: 1 << length) {
                    fast[index] = UInt16(symbol << 4 | length)
                }
            }
        }

        @inline(__always)
        func decode(_ reader: inout BitReader) throws -> Int {
            let (value, available) = reader.peek(Self.fastBits)
            let entry = Int(fast[value])
            if entry != 0, entry & 0xF <= available {
                reader.consume(entry & 0xF)
                return entry >> 4
            }
            // Slow path for codes longer than `fastBits` (or near the end of input).
            var code = 0, first = 0, index = 0
            for length in 1...15 {
                code |= try reader.bits(1)
                let count = counts[length]
                if code - first < count { return symbols[index + code - first] }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw Inflate.invalid("invalid Huffman code")
        }
    }
}
