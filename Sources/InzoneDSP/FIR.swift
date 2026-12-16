import CLADSPA

enum FIRBank: Int {
    case standard, personal, downmix
}

struct FIRState {
    private static let channels = 8
    private static let taps = 512
    private static let ears = 2
    private static let coefficientCount = channels * taps * ears
    // The FIR reduction order is FC, FL, FR, SL, SR, RL, RR, LFE.
    private static var internalToPublic: InlineArray<8, Int> { [2, 0, 1, 6, 7, 4, 5, 3] }
    // On AVX2 the two eight-frame halves share coefficient broadcasts without changing the tap order.
    private typealias Frames = SIMD16<Float>
    // One extra group keeps the window aligned to 16 frames. Its mirror makes tap loads contiguous across wraps.
    private static var window: Int { taps + Frames.scalarCount }
    private static var historyStride: Int { 2 * window }
    private static var historyCount: Int { channels * historyStride }
    private static let denormalThreshold = Float(bitPattern: 0x2f80_0000)

    private var bank: FIRBank = .standard
    private var coefficients: UnsafeMutablePointer<Float>?
    private var history: UnsafeMutablePointer<Float>?
    private var position = 0
    private var nonfiniteTail = 0

    mutating func initialize(bank: FIRBank) -> Bool {
        release()
        guard let coefficients = calloc(Self.coefficientCount, MemoryLayout<Float>.stride) else { return false }
        guard let history = calloc(Self.historyCount, MemoryLayout<Float>.stride) else {
            free(coefficients)
            return false
        }
        self.bank = bank
        self.coefficients = coefficients.bindMemory(to: Float.self, capacity: Self.coefficientCount)
        self.history = history.bindMemory(to: Float.self, capacity: Self.historyCount)
        guard loadCoefficientBank() else {
            release()
            return false
        }
        reset()
        return true
    }

    mutating func release() {
        if let coefficients { free(coefficients) }
        if let history { free(history) }
        coefficients = nil
        history = nil
        position = 0
        nonfiniteTail = 0
    }

    @_noLocks
    mutating func reset() {
        guard let history else { return }
        for index in 0..<Self.historyCount { history[index] = 0 }
        position = 0
        nonfiniteTail = 0
    }

    @_noLocks
    mutating func process(
        ports: borrowing InlineArray<11, UnsafeMutablePointer<Float>?>, frames: Int,
        outputLeft: UnsafeMutablePointer<Float>, outputRight: UnsafeMutablePointer<Float>
    ) {
        guard let coefficients, let history else { return }
        var offset = 0
        while offset < frames {
            let count = min(Frames.scalarCount, frames - offset)
            // Capture every channel before writing either output because LADSPA buffers may alias.
            if count == Frames.scalarCount && position + count <= Self.window {
                for channel in 0..<Self.channels {
                    let input = ports[Self.internalToPublic[channel]].map {
                        UnsafeRawPointer($0 + offset).loadUnaligned(as: Frames.self)
                    } ?? .zero
                    // Mask the sign only for comparisons, preserving NaN payloads and the exact cutoff.
                    let bits = unsafeBitCast(input, to: SIMD16<UInt32>.self)
                    let magnitude = unsafeBitCast(bits & 0x7fff_ffff, to: Frames.self)
                    let samples = input.replacing(with: Frames.zero, where: magnitude .< Self.denormalThreshold)
                    if bank == .downmix && !all(magnitude .< Float.infinity) {
                        // Conservatively keep all taps until even the last lane has left the history.
                        nonfiniteTail = Self.taps + count - 1
                    }
                    let start = history + channel * Self.historyStride + position
                    UnsafeMutableRawPointer(start).storeBytes(of: samples, as: Frames.self)
                    UnsafeMutableRawPointer(start + Self.window).storeBytes(of: samples, as: Frames.self)
                }
            } else {
                for lane in 0..<count {
                    let cursor = (position + lane) % Self.window
                    for channel in 0..<Self.channels {
                        let input = ports[Self.internalToPublic[channel]]?[offset + lane] ?? 0
                        let sample: Float = dspAbsoluteFloat(input) < Self.denormalThreshold ? 0 : input
                        if !sample.isFinite { nonfiniteTail = Self.taps + lane }
                        let index = channel * Self.historyStride + cursor
                        history[index] = sample
                        history[index + Self.window] = sample
                    }
                }
            }
            // Samples run forward. Select the copy with enough preceding samples for the oldest tap.
            let first = position < Self.taps - 1 ? position + Self.window : position
            position = (position + count) % Self.window
            // The validated downmix has only a direct tap. Zero taps still propagate NaNs and infinities.
            let direct = bank == .downmix && nonfiniteTail == 0
            for ear in 0..<Self.ears {
                let output = ear == 0 ? outputLeft : outputRight
                let values = Self.convolve(
                    history: history + first, coefficients: coefficients + ear * Self.channels * Self.taps,
                    direct: direct
                )
                if count == Frames.scalarCount {
                    UnsafeMutableRawPointer(output + offset).storeBytes(of: values, as: Frames.self)
                } else {
                    for lane in 0..<count { output[offset + lane] = values[lane] }
                }
            }
            nonfiniteTail = max(0, nonfiniteTail - count)
            offset += count
        }
    }

    @_noLocks
    private static func convolve(
        history: UnsafePointer<Float>, coefficients: UnsafePointer<Float>, direct: Bool
    ) -> Frames {
        // Parallelize independent frames while preserving the original reduction order within each ear.
        var accumulator = Frames.zero
        for tap in 0..<(direct ? 1 : taps) {
            @inline(__always)
            func product(_ channel: Int) -> Frames {
                let address = UnsafeRawPointer(history + channel * historyStride - tap)
                return address.loadUnaligned(as: Frames.self) * coefficients[tap * channels + channel]
            }
            // The reference groups eight taps independently of the number of frames processed together.
            let lane = tap & 7
            let first = product(0) + product(1)
            let second = product(2) + product(3)
            if lane == 0 {
                let last = (product(4) + product(5)) + (product(6) + product(7))
                accumulator = ((first + second) + last) + accumulator
            } else {
                accumulator += product(7)
                accumulator += product(6)
                accumulator += lane == 2 || lane == 7
                    ? product(5) + product(4) : product(4) + product(5)
                accumulator += lane == 1 || lane == 3 || lane == 6
                    ? first + second : second + first
            }
        }
        return accumulator
    }

    private mutating func loadCoefficientBank() -> Bool {
        guard coefficients != nil else { return false }
        if inzone_dsp_getenv(dspStaticCString("INZONE_DSP_DATA_DIR")) != nil {
            return loadCoefficientBank(root: .explicit)
        }
        return loadCoefficientBank(root: .home)
    }

    private enum CoefficientRoot {
        case explicit
        case home
    }

    private mutating func loadCoefficientBank(root: CoefficientRoot) -> Bool {
        guard let coefficients else { return false }
        return withCoefficientRoot(root: root) { path in
            let directory = inzone_dsp_open(path, Int32(INZONE_DSP_DIRECTORY_FLAGS))
            guard directory >= 0 else { return false }
            defer { _ = inzone_dsp_close(directory) }

            var manifest: InlineArray<264, UInt8> = .init(repeating: 0)
            let manifestLoaded = withUnsafeMutablePointer(to: &manifest) { pointer in
                pointer.withMemoryRebound(to: UInt8.self, capacity: 264) {
                    readRegularFile(directory: directory, name: dspStaticCString("fir-bank.bin"),
                                    destination: $0, count: 264)
                }
            }
            guard manifestLoaded, manifest[0] == 0x49, manifest[1] == 0x5a,
                  manifest[2] == 0x46, manifest[3] == 0x42,
                  unsigned32(manifest, 4) == 1 else { return false }

            for internalChannel in 0..<Self.channels {
                let publicChannel = Self.internalToPublic[internalChannel]
                var wave: InlineArray<4152, UInt8> = .init(repeating: 0)
                let loaded = withUnsafeMutablePointer(to: &wave) { pointer in
                    pointer.withMemoryRebound(to: UInt8.self, capacity: 4152) { bytes in
                        guard readRegularFile(directory: directory, name: channelFilename(publicChannel),
                                              destination: bytes, count: 4152),
                              validWaveHeader(bytes) else { return false }
                        let digest = dspSHA256(bytes, count: 4152)
                        for index in 0..<32 where digest[index] != manifest[8 + publicChannel * 32 + index] {
                            return false
                        }
                        return loadWave(bytes: bytes, internalChannel: internalChannel, coefficients: coefficients)
                    }
                }
                guard loaded else { return false }
            }
            return bank != .downmix || validateDownmix(coefficients)
        }
    }

    private func withCoefficientRoot(
        root: CoefficientRoot, _ body: (UnsafePointer<CChar>) -> Bool
    ) -> Bool {
        var path: InlineArray<4096, CChar> = .init(repeating: 0)
        return withUnsafeMutablePointer(to: &path) { storage in
            storage.withMemoryRebound(to: CChar.self, capacity: 4096) { destination in
                var position = 0
                switch root {
                case .explicit:
                    guard let dataRoot = inzone_dsp_getenv(dspStaticCString("INZONE_DSP_DATA_DIR")),
                          appendCString(UnsafePointer(dataRoot), to: destination, position: &position) else {
                        return false
                    }
                case .home:
                    guard let home = inzone_dsp_getenv(dspStaticCString("HOME")),
                          appendCString(UnsafePointer(home), to: destination, position: &position) else { return false }
                }
                guard appendCString(rootSuffix(root: root), to: destination, position: &position) else { return false }
                destination[position] = 0
                return body(UnsafePointer(destination))
            }
        }
    }

    private func rootSuffix(root: CoefficientRoot) -> UnsafePointer<CChar> {
        switch (bank, root) {
        case (.standard, .home): return dspStaticCString("/.local/share/inzone-linux/assets")
        case (.standard, .explicit): return dspStaticCString("/assets")
        case (.personal, .home): return dspStaticCString("/.local/share/inzone-linux/personal")
        case (.personal, .explicit): return dspStaticCString("/personal")
        case (.downmix, .home): return dspStaticCString("/.local/share/inzone-linux/assets/downmix")
        case (.downmix, .explicit): return dspStaticCString("/assets/downmix")
        }
    }

    private func channelFilename(_ publicChannel: Int) -> UnsafePointer<CChar> {
        switch publicChannel {
        case 0: return dspStaticCString("FL.wav")
        case 1: return dspStaticCString("FR.wav")
        case 2: return dspStaticCString("FC.wav")
        case 3: return dspStaticCString("LFE.wav")
        case 4: return dspStaticCString("RL.wav")
        case 5: return dspStaticCString("RR.wav")
        case 6: return dspStaticCString("SL.wav")
        default: return dspStaticCString("SR.wav")
        }
    }

    private func appendCString(
        _ source: UnsafePointer<CChar>, to destination: UnsafeMutablePointer<CChar>, position: inout Int
    ) -> Bool {
        var source = source
        while source.pointee != 0 {
            guard position < 4095 else { return false }
            destination[position] = source.pointee
            position += 1
            source += 1
        }
        return true
    }

    private func loadWave(
        bytes: UnsafePointer<UInt8>, internalChannel: Int, coefficients: UnsafeMutablePointer<Float>
    ) -> Bool {
        for tap in 0..<Self.taps {
            let offset = 56 + tap * 8
            let left = Float(bitPattern: unsigned32(bytes, offset))
            let right = Float(bitPattern: unsigned32(bytes, offset + 4))
            guard left.isFinite, right.isFinite else { return false }
            // Keep each tap's eight weights adjacent so both vector halves can reuse the same cache line.
            let index = tap * Self.channels + internalChannel
            coefficients[index] = left
            coefficients[Self.taps * Self.channels + index] = right
        }
        return true
    }

    private func readRegularFile(
        directory: Int32, name: UnsafePointer<CChar>, destination: UnsafeMutablePointer<UInt8>, count: Int
    ) -> Bool {
        let file = inzone_dsp_openat(directory, name, Int32(INZONE_DSP_FILE_FLAGS))
        guard file >= 0 else { return false }
        defer { _ = inzone_dsp_close(file) }
        var status = stat()
        guard inzone_dsp_fstat(file, &status) == 0,
              (status.st_mode & UInt32(INZONE_DSP_FILE_TYPE_MASK)) == UInt32(INZONE_DSP_REGULAR_FILE),
              status.st_size == count else { return false }
        var offset = 0
        while offset < count {
            let result = inzone_dsp_read(file, destination + offset, count - offset)
            if result > 0 {
                offset += result
            } else if result < 0, inzone_dsp_errno_location().pointee == INZONE_DSP_INTERRUPTED {
                continue
            } else {
                return false
            }
        }
        return true
    }

    private func validWaveHeader(_ header: UnsafePointer<UInt8>) -> Bool {
        return header[0] == 0x52 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x46
            && unsigned32(header, 4) == 4144
            && header[8] == 0x57 && header[9] == 0x41 && header[10] == 0x56 && header[11] == 0x45
            && header[12] == 0x66 && header[13] == 0x6d && header[14] == 0x74 && header[15] == 0x20
            && unsigned32(header, 16) == 16 && unsigned16(header, 20) == 3 && unsigned16(header, 22) == 2
            && unsigned32(header, 24) == 48_000 && unsigned32(header, 28) == 384_000
            && unsigned16(header, 32) == 8 && unsigned16(header, 34) == 32
            && header[36] == 0x66 && header[37] == 0x61 && header[38] == 0x63 && header[39] == 0x74
            && unsigned32(header, 40) == 4 && unsigned32(header, 44) == 512
            && header[48] == 0x64 && header[49] == 0x61 && header[50] == 0x74 && header[51] == 0x61
            && unsigned32(header, 52) == 4096
    }

    private func unsigned16(_ bytes: UnsafePointer<UInt8>, _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private func unsigned32(_ bytes: UnsafePointer<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private func unsigned32(_ bytes: InlineArray<264, UInt8>, _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private func validateDownmix(_ coefficients: UnsafeMutablePointer<Float>) -> Bool {
        let gain = Float(bitPattern: 0x3f35_04f3)
        for ear in 0..<Self.ears {
            for channel in 0..<Self.channels {
                let expected: Float
                switch (ear, channel) {
                case (_, 0): expected = gain
                case (0, 1): expected = 1
                case (1, 2): expected = 1
                case (0, 3), (1, 4), (0, 5), (1, 6): expected = gain
                default: expected = 0
                }
                let base = ear * Self.channels * Self.taps + channel
                guard coefficients[base].bitPattern == expected.bitPattern else { return false }
                for tap in 1..<Self.taps where coefficients[base + tap * Self.channels].bitPattern != 0 {
                    return false
                }
            }
        }
        return true
    }
}

private func dspStaticCString(_ value: StaticString) -> UnsafePointer<CChar> {
    UnsafeRawPointer(value.utf8Start).assumingMemoryBound(to: CChar.self)
}

private let dspSHA256Constants: [UInt32] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]

private func dspSHA256(_ bytes: UnsafePointer<UInt8>, count: Int) -> InlineArray<32, UInt8> {
    var state: InlineArray<8, UInt32> = .init(repeating: 0)
    state[0] = 0x6a09e667
    state[1] = 0xbb67ae85
    state[2] = 0x3c6ef372
    state[3] = 0xa54ff53a
    state[4] = 0x510e527f
    state[5] = 0x9b05688c
    state[6] = 0x1f83d9ab
    state[7] = 0x5be0cd19

    var offset = 0
    while offset + 64 <= count {
        dspSHA256Block(bytes + offset, state: &state)
        offset += 64
    }
    let remainder = count - offset
    var tail: InlineArray<128, UInt8> = .init(repeating: 0)
    for index in 0..<remainder { tail[index] = bytes[offset + index] }
    tail[remainder] = 0x80
    let tailCount = remainder < 56 ? 64 : 128
    let bitCount = UInt64(count) &* 8
    for index in 0..<8 {
        tail[tailCount - 1 - index] = UInt8(truncatingIfNeeded: bitCount >> (index * 8))
    }
    withUnsafePointer(to: &tail) { pointer in
        pointer.withMemoryRebound(to: UInt8.self, capacity: 128) { data in
            dspSHA256Block(data, state: &state)
            if tailCount == 128 { dspSHA256Block(data + 64, state: &state) }
        }
    }

    var digest: InlineArray<32, UInt8> = .init(repeating: 0)
    for index in 0..<8 {
        let value = state[index]
        digest[index * 4] = UInt8(truncatingIfNeeded: value >> 24)
        digest[index * 4 + 1] = UInt8(truncatingIfNeeded: value >> 16)
        digest[index * 4 + 2] = UInt8(truncatingIfNeeded: value >> 8)
        digest[index * 4 + 3] = UInt8(truncatingIfNeeded: value)
    }
    return digest
}

private func dspSHA256Block(_ block: UnsafePointer<UInt8>, state: inout InlineArray<8, UInt32>) {
    var schedule: InlineArray<64, UInt32> = .init(repeating: 0)
    for index in 0..<16 {
        let offset = index * 4
        schedule[index] = UInt32(block[offset]) << 24 | UInt32(block[offset + 1]) << 16
            | UInt32(block[offset + 2]) << 8 | UInt32(block[offset + 3])
    }
    for index in 16..<64 {
        let first = dspRotateRight(schedule[index - 15], 7) ^ dspRotateRight(schedule[index - 15], 18)
            ^ (schedule[index - 15] >> 3)
        let second = dspRotateRight(schedule[index - 2], 17) ^ dspRotateRight(schedule[index - 2], 19)
            ^ (schedule[index - 2] >> 10)
        schedule[index] = schedule[index - 16] &+ first &+ schedule[index - 7] &+ second
    }

    var a = state[0]
    var b = state[1]
    var c = state[2]
    var d = state[3]
    var e = state[4]
    var f = state[5]
    var g = state[6]
    var h = state[7]
    for index in 0..<64 {
        let first = dspRotateRight(e, 6) ^ dspRotateRight(e, 11) ^ dspRotateRight(e, 25)
        let choice = (e & f) ^ (~e & g)
        let temporaryOne = h &+ first &+ choice &+ dspSHA256Constants[index] &+ schedule[index]
        let second = dspRotateRight(a, 2) ^ dspRotateRight(a, 13) ^ dspRotateRight(a, 22)
        let majority = (a & b) ^ (a & c) ^ (b & c)
        let temporaryTwo = second &+ majority
        h = g
        g = f
        f = e
        e = d &+ temporaryOne
        d = c
        c = b
        b = a
        a = temporaryOne &+ temporaryTwo
    }
    state[0] &+= a
    state[1] &+= b
    state[2] &+= c
    state[3] &+= d
    state[4] &+= e
    state[5] &+= f
    state[6] &+= g
    state[7] &+= h
}

@inline(__always)
private func dspRotateRight(_ value: UInt32, _ count: UInt32) -> UInt32 {
    (value >> count) | (value << (32 - count))
}
