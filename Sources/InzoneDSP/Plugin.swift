import CLADSPA

private enum PluginKind: Int {
    case spatial, dynamicRange, automaticLevel, microphone, biquad, equalizerBiquad
    case firStandard, firPersonal, firDownmix

    var firBank: FIRBank? {
        switch self {
        case .firStandard: return .standard
        case .firPersonal: return .personal
        case .firDownmix: return .downmix
        default: return nil
        }
    }
}

private struct DSPDebugState {
    var file: Int32 = -1
    var journalEnabled = false
    var runCalls: UInt64 = 0
    var processedFrames: UInt64 = 0
    var invalidControls: UInt64 = 0
    var nonfiniteInputs: UInt64 = 0
    var biquadRecoveries: UInt64 = 0
    var missingPortRuns: UInt64 = 0

    mutating func open(kind: PluginKind) {
        guard let path = inzone_dsp_getenv(staticCString("INZONE_DSP_DEBUG_LOG")) else { return }
        journalEnabled = true
        file = inzone_dsp_debug_open(path)
        write(staticCString("inzone-dsp event=instantiate plugin="), count: 36)
        writeUnsigned(UInt64(kind.rawValue))
        write(staticCString("\n"), count: 1)
        #if INZONE_AVX2_VARIANT
        writeMetric("inzone-dsp simd_avx2=", 1)
        #else
        writeMetric("inzone-dsp simd_avx2=", 0)
        #endif
    }

    mutating func close() {
        guard journalEnabled else { return }
        writeMetric("inzone-dsp run_calls=", runCalls)
        writeMetric("inzone-dsp processed_frames=", processedFrames)
        writeMetric("inzone-dsp invalid_controls=", invalidControls)
        writeMetric("inzone-dsp nonfinite_inputs=", nonfiniteInputs)
        writeMetric("inzone-dsp biquad_recoveries=", biquadRecoveries)
        writeMetric("inzone-dsp missing_port_runs=", missingPortRuns)
        write(staticCString("inzone-dsp event=cleanup\n"), count: 25)
        if file >= 0 { _ = inzone_dsp_close(file) }
        file = -1
        journalEnabled = false
    }

    private func writeMetric(_ name: StaticString, _ value: UInt64) {
        write(staticCString(name), count: name.utf8CodeUnitCount)
        writeUnsigned(value)
        write(staticCString("\n"), count: 1)
    }

    private func writeUnsigned(_ value: UInt64) {
        var digits: InlineArray<20, CChar> = .init(repeating: 0)
        var value = value
        var count = 0
        repeat {
            digits[count] = CChar(value % 10) + 48
            value /= 10
            count += 1
        } while value != 0
        var output: InlineArray<20, CChar> = .init(repeating: 0)
        for index in 0..<count { output[index] = digits[count - index - 1] }
        withUnsafePointer(to: output) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: count) { write($0, count: count) }
        }
    }

    private func write(_ message: UnsafePointer<CChar>, count: Int) {
        if file >= 0 { inzone_dsp_debug_write(file, message, count) }
        if journalEnabled, file != STDERR_FILENO {
            inzone_dsp_debug_write(STDERR_FILENO, message, count)
        }
    }
}

private struct PluginState {
    var kind: PluginKind = .spatial
    var rate = 48_000
    var position = 0
    var ports: InlineArray<11, UnsafeMutablePointer<Float>?> = .init(repeating: nil)
    var controls: InlineArray<5, Float> = .init(repeating: 0)
    var block: InlineArray<16, Float> = .init(repeating: 0)
    var ready: InlineArray<16, Float> = .init(repeating: 0)
    var history: InlineArray<4, Double> = .init(repeating: 0)
    var spatial = SpatialALCState()
    var dynamicRange = DRCState()
    var automaticLevel = ALCState()
    var fir = FIRState()
    var debug = DSPDebugState()

    @_noLocks
    mutating func control(_ port: Int, fallback: Float, lower: Float, upper: Float) -> Float {
        let value = ports[port]?.pointee ?? fallback
        guard value.isFinite else {
            debug.invalidControls &+= 1
            return fallback
        }
        return dspMaximumFloat(lower, dspMinimumFloat(upper, value))
    }

    @_noLocks
    mutating func configure(force: Bool) {
        var next: InlineArray<5, Float> = .init(repeating: 0)
        switch kind {
        case .firStandard, .firPersonal, .firDownmix:
            break
        case .spatial:
            next[0] = dspRoundFloat(control(4, fallback: 1, lower: 0, upper: 1))
        case .dynamicRange:
            next[0] = dspRoundFloat(control(4, fallback: 0, lower: 0, upper: 2))
        case .microphone:
            next[0] = dspRoundFloat(control(2, fallback: 1, lower: 0, upper: 1))
        case .biquad, .equalizerBiquad:
            for index in 0..<5 {
                next[index] = control(index + 2, fallback: index == 0 ? 1 : 0, lower: -64, upper: 64)
            }
        case .automaticLevel:
            next[0] = dspRoundFloat(control(4, fallback: 1, lower: 0, upper: 1))
            next[1] = control(5, fallback: -18, lower: -60, upper: 0)
            next[2] = control(6, fallback: 1_000, lower: 1, upper: 1_000)
            next[3] = control(7, fallback: 0.001, lower: 0.0001, upper: 2)
            next[4] = control(8, fallback: 1, lower: 0.0001, upper: 10)
        }

        // Bitwise comparison preserves resets caused by signed-zero control changes.
        var unchanged = true
        for index in 0..<5 where next[index].bitPattern != controls[index].bitPattern {
            unchanged = false
        }
        if !force && unchanged { return }
        controls = next

        switch kind {
        case .firStandard, .firPersonal, .firDownmix:
            fir.reset()
        case .spatial:
            spatial.reset(boost: Int(next[0]))
            position = 0
            block = .init(repeating: 0)
            ready = .init(repeating: 0)
        case .biquad, .equalizerBiquad:
            history = .init(repeating: 0)
        case .automaticLevel:
            automaticLevel.configure(
                channels: 2, rate: rate,
                parameters: ALCParameters(enable: next[0] != 0, threshold: next[1],
                                          ratio: next[2], attack: next[3], release: next[4])
            )
        case .dynamicRange, .microphone:
            let mode = kind == .microphone ? (next[0] != 0 ? 3 : 0) : Int(next[0])
            dynamicRange.configure(channels: kind == .microphone ? 1 : 2, rate: rate,
                                   parameters: DRCParameters.preset(mode))
        }
    }

    // The descriptors have different rounding points. Specialize once per block and keep the delay line local.
    @inline(__always) @_noLocks
    mutating func processBiquad<Sample: BinaryFloatingPoint>(
        input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>, count: Int,
        precision: Sample.Type
    ) {
        let b0 = Sample(controls[0]), b1 = Sample(controls[1]), b2 = Sample(controls[2])
        let a1 = Sample(controls[3]), a2 = Sample(controls[4])
        var x1 = Sample(history[0]), x2 = Sample(history[1])
        var y1 = Sample(history[2]), y2 = Sample(history[3])
        for frame in 0..<count {
            var sample = input[frame]
            if !sample.isFinite {
                debug.nonfiniteInputs &+= 1
                sample = 0
            }
            let x = Sample(sample)
            var value: Sample
            if precision == Float.self {
                value = b0 * x + b1 * x1
                value += b2 * x2
                value -= a1 * y1
                value -= a2 * y2
            } else {
                value = b1 * x1 + b2 * x2
                value += b0 * x
                value -= a2 * y2
                value -= a1 * y1
            }
            let result = Float(value)
            // Narrowing to Float also catches nonfinite Double results and finite overflow.
            guard result.isFinite else {
                debug.biquadRecoveries &+= 1
                x1 = 0
                x2 = 0
                y1 = 0
                y2 = 0
                output[frame] = 0
                continue
            }
            x2 = x1
            x1 = x
            y2 = y1
            y1 = value
            output[frame] = result
        }
        history = [Double(x1), Double(x2), Double(y1), Double(y2)]
    }

    @_noLocks
    mutating func processSpatial(left: inout Float, right: inout Float) {
        let offset = 2 * position
        block[offset] = left
        block[offset + 1] = right
        left = ready[offset]
        right = ready[offset + 1]
        position += 1
        if position == 8 {
            withUnsafePointer(to: &block) { input in
                input.withMemoryRebound(to: Float.self, capacity: 16) { samples in
                    withUnsafeMutablePointer(to: &ready) { output in
                        output.withMemoryRebound(to: Float.self, capacity: 16) { result in
                            spatial.process(input: samples, output: result)
                        }
                    }
                }
            }
            position = 0
        }
    }
}

// Swift supplies the C thunks when these private callbacks are assigned to the LADSPA descriptor.
private func instantiate(_ descriptor: UnsafePointer<LADSPA_Descriptor>?,
                         _ rate: CUnsignedLong) -> LADSPA_Handle? {
    guard rate == 48_000, let descriptor,
          let kind = PluginKind(rawValue: Int(bitPattern: descriptor.pointee.ImplementationData)),
          let memory = calloc(1, MemoryLayout<PluginState>.stride) else { return nil }
    let state = memory.bindMemory(to: PluginState.self, capacity: 1)
    state.initialize(to: PluginState())
    state.pointee.kind = kind
    state.pointee.rate = Int(rate)
    state.pointee.debug.open(kind: kind)
    if let bank = kind.firBank, !state.pointee.fir.initialize(bank: bank) {
        state.pointee.debug.close()
        state.deinitialize(count: 1)
        free(memory)
        return nil
    }
    state.pointee.configure(force: true)
    return memory
}

@_noLocks
private func connect(_ handle: LADSPA_Handle?, _ port: CUnsignedLong,
                     _ data: UnsafeMutablePointer<LADSPA_Data>?) {
    guard port < 11, let handle else { return }
    handle.assumingMemoryBound(to: PluginState.self).pointee.ports[Int(port)] = data
}

@_noLocks
private func activate(_ handle: LADSPA_Handle?) {
    guard let handle else { return }
    handle.assumingMemoryBound(to: PluginState.self).pointee.configure(force: true)
}

@_noLocks
private func run(_ handle: LADSPA_Handle?, _ frames: CUnsignedLong) {
    guard let handle, frames <= CUnsignedLong(Int.max) else { return }
    let state = handle.assumingMemoryBound(to: PluginState.self)
    state.pointee.debug.runCalls &+= 1
    state.pointee.debug.processedFrames &+= UInt64(frames)
    state.pointee.configure(force: false)
    if state.pointee.kind.firBank != nil {
        if let latency = state.pointee.ports[10] { latency.pointee = 0 }
        guard frames > 0, let outputLeft = state.pointee.ports[8],
              let outputRight = state.pointee.ports[9] else {
            state.pointee.debug.missingPortRuns &+= 1
            return
        }
        state.pointee.fir.process(ports: state.pointee.ports, frames: Int(frames),
                                  outputLeft: outputLeft, outputRight: outputRight)
        return
    }
    if state.pointee.kind == .spatial, let latency = state.pointee.ports[5] {
        latency.pointee = 32
    }
    let mono = state.pointee.kind == .microphone || state.pointee.kind == .biquad
        || state.pointee.kind == .equalizerBiquad
    guard frames > 0, let inputLeft = state.pointee.ports[0],
          let outputLeft = state.pointee.ports[mono ? 1 : 2] else {
        state.pointee.debug.missingPortRuns &+= 1
        return
    }
    switch state.pointee.kind {
    case .biquad:
        state.pointee.processBiquad(
            input: inputLeft, output: outputLeft, count: Int(frames), precision: Double.self
        )
        return
    case .equalizerBiquad:
        state.pointee.processBiquad(
            input: inputLeft, output: outputLeft, count: Int(frames), precision: Float.self
        )
        return
    default:
        break
    }
    let inputRight = state.pointee.ports[1]
    let outputRight = state.pointee.ports[3]
    if !mono && (inputRight == nil || outputRight == nil) {
        state.pointee.debug.missingPortRuns &+= 1
        return
    }

    for frame in 0..<Int(frames) {
        // Both channels are read before either output is written for in-place hosts.
        var left = inputLeft[frame]
        var right: Float = mono ? 0 : inputRight![frame]
        if !left.isFinite {
            state.pointee.debug.nonfiniteInputs &+= 1
            left = 0
        }
        if !right.isFinite {
            state.pointee.debug.nonfiniteInputs &+= 1
            right = 0
        }
        switch state.pointee.kind {
        case .firStandard, .firPersonal, .firDownmix, .biquad, .equalizerBiquad:
            break
        case .spatial:
            state.pointee.processSpatial(left: &left, right: &right)
        case .automaticLevel:
            state.pointee.automaticLevel.process(left: &left, right: &right)
        case .dynamicRange, .microphone:
            state.pointee.dynamicRange.process(left: &left, right: &right)
        }
        outputLeft[frame] = left
        if !mono { outputRight![frame] = right }
    }
}

private func cleanup(_ handle: LADSPA_Handle?) {
    guard let handle else { return }
    let state = handle.assumingMemoryBound(to: PluginState.self)
    state.pointee.debug.close()
    state.pointee.fir.release()
    state.deinitialize(count: 1)
    free(handle)
}

private struct DescriptorStorage: @unchecked Sendable {
    let descriptors: UnsafeMutablePointer<LADSPA_Descriptor>
    let ports: UnsafeMutablePointer<LADSPA_PortDescriptor>
    let names: UnsafeMutablePointer<UnsafePointer<CChar>?>
    let hints: UnsafeMutablePointer<LADSPA_PortRangeHint>

    init() {
        descriptors = .allocate(capacity: 9)
        ports = .allocate(capacity: 99)
        names = .allocate(capacity: 99)
        hints = .allocate(capacity: 99)
        descriptors.initialize(repeating: LADSPA_Descriptor(), count: 9)
        ports.initialize(repeating: 0, count: 99)
        names.initialize(repeating: nil, count: 99)
        hints.initialize(repeating: LADSPA_PortRangeHint(), count: 99)
    }

    func release() {
        descriptors.deinitialize(count: 9)
        ports.deinitialize(count: 99)
        names.deinitialize(count: 99)
        hints.deinitialize(count: 99)
        descriptors.deallocate()
        ports.deallocate()
        names.deallocate()
        hints.deallocate()
    }

    func define(_ kind: PluginKind, label: StaticString, title: StaticString,
                portDescriptors: [LADSPA_PortDescriptor], portNames: [StaticString],
                portHints: [LADSPA_PortRangeHint]) {
        let index = kind.rawValue
        let offset = index * 11
        for port in portDescriptors.indices {
            ports[offset + port] = portDescriptors[port]
            names[offset + port] = staticCString(portNames[port])
            hints[offset + port] = portHints[port]
        }
        var descriptor = LADSPA_Descriptor()
        descriptor.UniqueID = CUnsignedLong(59_870 + index)
        descriptor.Label = staticCString(label)
        descriptor.Properties = LADSPA_PROPERTY_HARD_RT_CAPABLE
        descriptor.Name = staticCString(title)
        descriptor.Maker = staticCString("inzone-linux")
        descriptor.Copyright = staticCString("Local interoperability implementation")
        descriptor.PortCount = CUnsignedLong(portDescriptors.count)
        descriptor.PortDescriptors = UnsafePointer(ports + offset)
        descriptor.PortNames = UnsafePointer(names + offset)
        descriptor.PortRangeHints = UnsafePointer(hints + offset)
        descriptor.ImplementationData = UnsafeMutableRawPointer(bitPattern: index)
        descriptor.instantiate = instantiate
        descriptor.connect_port = connect
        descriptor.activate = activate
        descriptor.run = run
        descriptor.cleanup = cleanup
        descriptors[index] = descriptor
    }
}

private func staticCString(_ string: StaticString) -> UnsafePointer<CChar> {
    UnsafeRawPointer(string.utf8Start).assumingMemoryBound(to: CChar.self)
}

private func hint(_ descriptor: LADSPA_PortRangeHintDescriptor = 0,
                  _ lower: Float = 0, _ upper: Float = 0) -> LADSPA_PortRangeHint {
    LADSPA_PortRangeHint(HintDescriptor: descriptor, LowerBound: lower, UpperBound: upper)
}

// This POD pointer record lets the ELF finalizer release metadata without initializing it.
nonisolated(unsafe) private var storageToRelease: DescriptorStorage?

private let descriptorStorage: DescriptorStorage = {
    let storage = DescriptorStorage()
    let audioInput = LADSPA_PORT_AUDIO | LADSPA_PORT_INPUT
    let audioOutput = LADSPA_PORT_AUDIO | LADSPA_PORT_OUTPUT
    let controlInput = LADSPA_PORT_CONTROL | LADSPA_PORT_INPUT
    let controlOutput = LADSPA_PORT_CONTROL | LADSPA_PORT_OUTPUT
    let bounded = LADSPA_HINT_BOUNDED_BELOW | LADSPA_HINT_BOUNDED_ABOVE
    let defaultZero = LADSPA_HINT_DEFAULT_0
    let defaultOne = LADSPA_HINT_DEFAULT_1
    let integer = LADSPA_HINT_INTEGER
    let stereoPorts = [audioInput, audioInput, audioOutput, audioOutput]
    let firPorts = Array(repeating: audioInput, count: 8) + [audioOutput, audioOutput, controlOutput]
    let firNames: [StaticString] = [
        "Input FL", "Input FR", "Input FC", "Input LFE", "Input RL", "Input RR", "Input SL", "Input SR",
        "Output L", "Output R", "latency",
    ]
    let firHints = Array(repeating: hint(), count: 10) + [hint(bounded, 0, 0)]

    storage.define(.spatial, label: "inzone_spatial_alc",
                   title: "INZONE spatial automatic level control",
                   portDescriptors: stereoPorts + [controlInput, controlOutput],
                   portNames: ["Input L", "Input R", "Output L", "Output R", "Boost", "latency"],
                   portHints: [hint(), hint(), hint(), hint(),
                               hint(bounded | integer | defaultOne, 0, 1), hint(bounded, 32, 32)])
    storage.define(.dynamicRange, label: "inzone_drc",
                   title: "INZONE game dynamic range control",
                   portDescriptors: stereoPorts + [controlInput],
                   portNames: ["Input L", "Input R", "Output L", "Output R", "Mode"],
                   portHints: [hint(), hint(), hint(), hint(), hint(bounded | integer | defaultZero, 0, 2)])
    storage.define(.automaticLevel, label: "inzone_alc", title: "INZONE automatic level control",
                   portDescriptors: stereoPorts + [controlInput, controlInput, controlInput, controlInput, controlInput],
                   portNames: ["Input L", "Input R", "Output L", "Output R", "Enable", "Threshold", "Ratio", "Attack", "Release"],
                   portHints: [hint(), hint(), hint(), hint(),
                               hint(bounded | integer | defaultOne, 0, 1),
                               hint(bounded | LADSPA_HINT_DEFAULT_HIGH, -60, 0),
                               hint(bounded | LADSPA_HINT_DEFAULT_MAXIMUM, 1, 1_000),
                               hint(bounded | LADSPA_HINT_LOGARITHMIC | LADSPA_HINT_DEFAULT_LOW, 0.0001, 2),
                               hint(bounded | defaultOne, 0.0001, 10)])
    storage.define(.microphone, label: "inzone_mic_agc", title: "INZONE microphone automatic gain",
                   portDescriptors: [audioInput, audioOutput, controlInput],
                   portNames: ["Input", "Output", "Enable"],
                   portHints: [hint(), hint(), hint(bounded | integer | defaultOne, 0, 1)])

    let biquadPorts = [audioInput, audioOutput, controlInput, controlInput, controlInput, controlInput, controlInput]
    let biquadNames: [StaticString] = ["Input", "Output", "b0", "b1", "b2", "a1", "a2"]
    let biquadHints = [hint(), hint(), hint(bounded | defaultOne, -64, 64),
                       hint(bounded | defaultZero, -64, 64), hint(bounded | defaultZero, -64, 64),
                       hint(bounded | defaultZero, -64, 64), hint(bounded | defaultZero, -64, 64)]
    storage.define(.biquad, label: "inzone_biquad", title: "INZONE model biquad (double state)",
                   portDescriptors: biquadPorts, portNames: biquadNames, portHints: biquadHints)
    storage.define(.equalizerBiquad, label: "inzone_eq_biquad", title: "INZONE user EQ biquad (float state)",
                   portDescriptors: biquadPorts, portNames: biquadNames, portHints: biquadHints)
    storage.define(.firStandard, label: "inzone_fir_standard", title: "INZONE standard 7.1 FIR",
                   portDescriptors: firPorts, portNames: firNames, portHints: firHints)
    storage.define(.firPersonal, label: "inzone_fir_personal", title: "INZONE personalized 7.1 FIR",
                   portDescriptors: firPorts, portNames: firNames, portHints: firHints)
    storage.define(.firDownmix, label: "inzone_fir_downmix", title: "INZONE disabled-surround downmix FIR",
                   portDescriptors: firPorts, portNames: firNames, portHints: firHints)
    storageToRelease = storage
    return storage
}()

// Choose a complete descriptor before instantiation. Its callbacks always use the same state layout.
#if INZONE_AVX2_VARIANT
@c(inzone_dsp_avx2_descriptor)
#else
@c(ladspa_descriptor)
#endif
public func descriptorAt(_ index: CUnsignedLong) -> UnsafePointer<LADSPA_Descriptor>? {
    #if INZONE_AVX2_DISPATCH
    if inzone_dsp_supports_avx2() { return inzone_dsp_avx2_descriptor(index) }
    #endif
    guard index < 9 else { return nil }
    return UnsafePointer(descriptorStorage.descriptors + Int(index))
}

// The linker registers this function as DT_FINI so dlclose releases all metadata storage.
#if INZONE_AVX2_VARIANT
@c(inzone_dsp_avx2_finalize)
#else
@c(inzone_dsp_finalize)
#endif
public func finalizeDescriptors() {
    #if INZONE_AVX2_DISPATCH
    if inzone_dsp_supports_avx2() {
        inzone_dsp_avx2_finalize()
        return
    }
    #endif
    storageToRelease?.release()
    storageToRelease = nil
}
