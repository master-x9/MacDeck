import AudioToolbox
import CoreAudio
import Synchronization

// This callback runs on the device's real-time audio thread. No locks or allocations.
nonisolated final class MixerGain: Sendable {
    let percent: Atomic<Int>
    let formatChanged = Atomic(false)

    init(_ level: Int) { percent = Atomic(level) }

    private func stopRendering(_ output: UnsafeMutablePointer<AudioBufferList>) {
        for buffer in UnsafeMutableAudioBufferListPointer(output) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        formatChanged.store(true, ordering: .relaxed)
    }

    func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        guard input.pointee.mNumberBuffers == 1, output.pointee.mNumberBuffers == 1 else {
            return stopRendering(output)
        }
        let source = input.pointee.mBuffers
        let destination = output.pointee.mBuffers
        guard source.mNumberChannels == 2, destination.mNumberChannels == 2,
              source.mDataByteSize == destination.mDataByteSize, source.mDataByteSize % 8 == 0 else {
            return stopRendering(output)
        }
        guard let outData = destination.mData else { return }
        let level = percent.load(ordering: .relaxed)
        guard level > 0, let inData = source.mData else {
            memset(outData, 0, Int(destination.mDataByteSize))
            return
        }
        let scale = Float(level) / 100
        let samples = inData.assumingMemoryBound(to: Float.self)
        let result = outData.assumingMemoryBound(to: Float.self)
        for i in 0..<Int(source.mDataByteSize) / 4 { result[i] = samples[i] * scale }
    }
}

// A private aggregate routes only this application's tap to the current output.
// Stop the tap before tearing down the route so the app returns to ordinary playback.
nonisolated private final class AppRoute {
    let device: AudioObjectID
    let processes: Set<AudioObjectID>
    let gain: MixerGain
    private var tap: AudioHardwareTap?
    private var route: AudioHardwareAggregateDevice?
    private var callback: AudioDeviceIOProcID?

    init(output: AudioHardwareDevice, processes: Set<AudioObjectID>, level: Int) throws {
        device = output.id
        self.processes = processes
        gain = MixerGain(level)
        do {
            let system = AudioHardwareSystem.shared
            let uid = try output.uid
            let description = CATapDescription(processes: Array(processes), deviceUID: uid, stream: 0)
            description.name = "MacDeck Mixer"
            description.isPrivate = true
            description.isExclusive = false
            description.muteBehavior = .mutedWhenTapped
            tap = try system.makeProcessTap(description: description)
            guard tap != nil else { throw DeckError("Allow MacDeck to capture system audio for the mixer.") }
            let configuration: [String: Any] = [
                kAudioAggregateDeviceNameKey: "MacDeck Mixer",
                kAudioAggregateDeviceUIDKey: "com.macdeck.mix.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid, kAudioSubDeviceInputChannelsKey: 0]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                     kAudioSubTapDriftCompensationKey: true]],
                kAudioAggregateDeviceTapAutoStartKey: true
            ]
            route = try system.makeAggregateDevice(description: configuration)
            guard let route else { throw DeckError("Can’t create an audio route for this output.") }
            // Reject extra inputs, non-interleaved or mismatched streams before muting anything.
            let streams = try route.streams
            let inputs = try streams.filter { try $0.direction == .input }
            let outputs = try streams.filter { try $0.direction == .output }
            guard inputs.count == 1, outputs.count == 1,
                  try Self.compatible(inputs[0].virtualFormat, outputs[0].virtualFormat) else {
                throw DeckError("The mixer needs a single stereo output. Try the built-in speakers.")
            }
            let render: AudioDeviceIOBlock = { [gain] _, input, _, output, _ in gain.render(input, output) }
            guard AudioDeviceCreateIOProcIDWithBlock(&callback, route.id, nil, render) == noErr,
                  let callback, AudioDeviceStart(route.id, callback) == noErr else {
                throw DeckError("Couldn’t start the mixer. Check System Audio Recording permission.")
            }
        } catch {
            stop()
            throw error
        }
    }

    private static func compatible(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
        a.mSampleRate == b.mSampleRate && a.mChannelsPerFrame == b.mChannelsPerFrame &&
        [a,b].allSatisfy {
            $0.mFormatID == kAudioFormatLinearPCM && $0.mFormatFlags & kAudioFormatFlagIsFloat != 0 &&
            $0.mBitsPerChannel == 32 && $0.mChannelsPerFrame == 2 && $0.mBytesPerFrame == 8
        }
    }

    func stop() {
        if let route {
            if let callback {
                AudioDeviceStop(route.id, callback)
                AudioDeviceDestroyIOProcID(route.id, callback)
                self.callback = nil
            }
            try? AudioHardwareSystem.shared.destroyAggregateDevice(route)
            self.route = nil
        }
        if let tap {
            try? AudioHardwareSystem.shared.destroyProcessTap(tap)
            self.tap = nil
        }
    }

    deinit { stop() }
}

actor AudioMixer {
    static let shared = AudioMixer()
    private var routes = [String: AppRoute]()
    private var previous = [String: Int]()
    private var watching = false
    private let system = AudioHardwareSystem.shared

    private func sources() -> [(String, AudioObjectID)] {
        let own = Bundle.main.bundleIdentifier
        return ((try? system.processes) ?? []).compactMap { process in
            guard let id = try? process.bundleID, !id.isEmpty, own != id,
                  (try? process.pid) != getpid() else { return nil }
            return (id, process.id)
        }
    }

    nonisolated static func matching(_ target: String, in sources: [(String, AudioObjectID)]) -> Set<AudioObjectID> {
        let helper = target.lowercased() + ".helper"
        return Set(sources.compactMap { id, process in
            let bundle = id.lowercased()
            return id == target || bundle == helper || bundle.hasPrefix(helper + ".") ? process : nil
        })
    }

    // Check playback only when attaching. Keep an existing mute or level through pauses.
    nonisolated static func playing(_ ids: Set<AudioObjectID>, on device: AudioObjectID) -> Bool {
        ids.contains { id in
            guard (try? AudioHardwareProcess(id: id).isRunningOutput) == true else { return false }
            // AudioHardwareProcess.devices uses global scope, which can be empty during playback.
            var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices,
                mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
            let stride = MemoryLayout<AudioObjectID>.stride
            guard Int(size).isMultiple(of: stride) else { return false }
            var devices = [AudioObjectID](repeating: 0, count: Int(size) / stride)
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &devices) == noErr &&
                devices.contains(device)
        }
    }

    private func volume(_ output: AudioHardwareDevice, set: Int? = nil) throws -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value = Float(set ?? 0) / 100
        var size = UInt32(MemoryLayout<Float>.size)
        if let set, AudioObjectSetPropertyData(output.id, &address, 0, nil, size, &value) != noErr {
            throw DeckError("This output doesn’t support setting volume to \(set)%.")
        }
        guard AudioObjectGetPropertyData(output.id, &address, 0, nil, &size, &value) == noErr,
              (0...1).contains(value) else { throw DeckError("Volume unavailable on this output.") }
        return Int((value * 100).rounded())
    }

    private func muted(_ output: AudioHardwareDevice, set: Bool? = nil) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = set == true ? 1 : 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if set != nil && AudioObjectSetPropertyData(output.id, &address, 0, nil, size, &value) != noErr { return nil }
        guard AudioObjectGetPropertyData(output.id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private func state(_ level: Int, muted: Bool = false) -> KeyState {
        KeyState(detail: muted || level == 0 ? "Muted" : "\(level)%", active: muted || level == 0, level: level)
    }

    func retainChannels(_ configured: Set<String>) {
        routes = routes.filter { configured.contains($0.key) }
    }

    // A route can outlive the page displaying its fader, including while the phone is disconnected.
    private func watchRoutes() {
        guard !watching else { return }
        watching = true
        Task {
            defer { watching = false }
            while !routes.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                if !routes.isEmpty { _ = snapshot([]) }
            }
        }
    }

    func snapshot(_ targets: Set<String>) -> [String: KeyState] {
        guard !Task.isCancelled else { return [:] }
        guard let output = try? system.defaultOutputDevice else { routes.removeAll(); return [:] }
        let apps = targets.subtracting(["system"])
        let processes = apps.isEmpty && routes.isEmpty ? [] : sources()
        routes = routes.filter { id, route in
            route.device == output.id && !route.gain.formatChanged.load(ordering: .relaxed) &&
                route.processes == Self.matching(id, in: processes)
        }
        var states = [String: KeyState]()
        if targets.contains("system"), let level = try? volume(output) {
            states["system"] = state(level, muted: muted(output) ?? false)
        }
        for app in apps {
            if let route = routes[app] {
                states[app] = state(route.gain.percent.load(ordering: .relaxed))
            } else if Self.playing(Self.matching(app, in: processes), on: output.id) {
                states[app] = state(100)
            }
        }
        return states
    }

    func change(_ target: String, level: Int?) throws -> KeyState {
        try Task.checkCancellation()
        guard let output = try system.defaultOutputDevice,
              level.map({ (0...100).contains($0) }) != false else { throw DeckError("No audio output available.") }
        if target == "system" {
            let current = try volume(output)
            let channel = "system:\(output.id)"
            if current > 0 { previous[channel] = current }
            if level == nil, current > 0, let before = muted(output), let result = muted(output, set: !before) {
                return state(current, muted: result)
            }
            let next = level ?? (current > 0 ? 0 : previous[channel] ?? 25)
            let updated = try volume(output, set: next)
            if next > 0 && muted(output) == true { _ = muted(output, set: false) }
            return state(updated, muted: muted(output) ?? false)
        }
        let ids = Self.matching(target, in: sources())
        guard !ids.isEmpty else { throw DeckError("Start playback in the selected app first.") }
        if let current = routes[target], current.device != output.id || current.processes != ids ||
            current.gain.formatChanged.load(ordering: .relaxed) { routes[target] = nil }
        guard routes[target] != nil || Self.playing(ids, on: output.id) else {
            throw DeckError("Start playback on the current output in the selected app first.")
        }
        let current = routes[target]?.gain.percent.load(ordering: .relaxed) ?? 100
        if current > 0 { previous[target] = current }
        let next = level ?? (current == 0 ? previous[target] ?? 100 : 0)
        if next == 100 {
            routes[target] = nil
        } else if let route = routes[target] {
            route.gain.percent.store(next, ordering: .relaxed)
        } else {
            guard !routes.values.contains(where: { !$0.processes.isDisjoint(with: ids) }) else {
                throw DeckError("This app already belongs to another mixer channel.")
            }
            let route: AppRoute
            do { route = try AppRoute(output: output, processes: ids, level: next) }
            catch let error as DeckError { throw error }
            catch { throw DeckError("Audio mixer unavailable. Check the output and System Audio Recording permission.") }
            try Task.checkCancellation()
            routes[target] = route
            watchRoutes()
        }
        return state(next)
    }
}
