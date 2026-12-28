import Foundation
import IOKit.ps
import AVFAudio

actor DeckMonitor {
    private var previousCPU: (busy: UInt32, idle: UInt32)?
    private var traffic: (stamp: TimeInterval, devices: [String: (UInt32, UInt32)])?

    private var history: [DeckTool.Metric: [Double]] = [:]
    private var lastSample: TimeInterval = 0

    private func reading(_ metric: DeckTool.Metric, _ text: String, value: Double) -> KeyState {
        var series = history[metric] ?? []
        if series.count == 30 { series.removeFirst() }
        series.append(value)
        history[metric] = series
        let peak = metric == .download || metric == .upload ? max(1024, series.max() ?? 0) : 100
        return KeyState(detail: text, samples: series.map { Int((min(1, max(0, $0 / peak)) * 100).rounded()) })
    }

    private func rate(_ metric: DeckTool.Metric, bytes: UInt64, elapsed: TimeInterval) -> KeyState {
        guard elapsed > 0 else { return KeyState(detail: "—") }
        let value = Double(bytes) / elapsed
        let text = value >= 1048576 ? String(format: "%.1f MB/s", value / 1048576)
                                    : String(format: "%.0f KB/s", value / 1024)
        return reading(metric, text, value: value)
    }

    func snapshot(_ metrics: Set<DeckTool.Metric>) -> [String: KeyState] {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSample > 3 {
            history.removeAll()
            previousCPU = nil
            traffic = nil
        }
        lastSample = now
        history = history.filter { metrics.contains($0.key) }
        if !metrics.contains(.cpu) { previousCPU = nil }
        let wantsTraffic = !metrics.isDisjoint(with: [.download, .upload])
        if !wantsTraffic { traffic = nil }
        var result: [String: KeyState] = [:]
        let speeds = wantsTraffic ? network() : nil
        for metric in metrics {
            let state: KeyState
            switch metric {
            case .cpu: state = cpu()
            case .memory: state = memory()
            case .battery: state = battery()
            case .clock: state = KeyState(detail: Date().formatted(date: .omitted, time: .shortened))
            case .download, .upload:
                if let speeds {
                    state = rate(metric, bytes: metric == .download ? speeds.input : speeds.output, elapsed: speeds.elapsed)
                } else { state = KeyState(detail: "…") }
            }
            result[metric.rawValue] = state
        }
        return result
    }

    private func cpu() -> KeyState {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return KeyState(detail: "—") }
        let ticks = info.cpu_ticks
        let busy = ticks.0 &+ ticks.1 &+ ticks.3
        defer { previousCPU = (busy, ticks.2) }
        guard let old = previousCPU else { return KeyState(detail: "…") }
        let work = UInt64(busy &- old.busy)
        let total = work + UInt64(ticks.2 &- old.idle)
        guard total > 0 else { return KeyState(detail: "…") }
        let value = Double(work) / Double(total) * 100
        return reading(.cpu, String(format: "%.0f%%", value), value: value)
    }

    private func memory() -> KeyState {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return KeyState(detail: "—") }
        // Wired + compressed + non-purgeable anonymous memory excludes reclaimable file cache.
        let anonymous = info.internal_page_count - min(info.internal_page_count, info.purgeable_count)
        let pages = UInt64(anonymous) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        return memory(used: pages * UInt64(getpagesize()), total: ProcessInfo.processInfo.physicalMemory)
    }

    func memory(used: UInt64, total: UInt64) -> KeyState {
        guard total > 0 else { return KeyState(detail: "—") }
        let used = min(used, total)
        let gib = 1073741824.0
        let text = String(format: "%.1f GB used\n%.1f GB left", Double(used) / gib, Double(total - used) / gib)
        return reading(.memory, text, value: Double(used) / Double(total) * 100)
    }

    private func battery() -> KeyState {
        guard let source = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let devices = IOPSCopyPowerSourcesList(source)?.takeRetainedValue() as? [CFTypeRef] else { return KeyState(detail: "No battery") }
        for item in devices {
            guard let info = IOPSGetPowerSourceDescription(source, item)?.takeUnretainedValue() as? [String: Any],
                  let current = info[kIOPSCurrentCapacityKey] as? UInt64,
                  let total = info[kIOPSMaxCapacityKey] as? UInt64, total > 0 else { continue }
            let charging = (info[kIOPSIsChargingKey] as? Bool) == true
            let value = min(100, Double(current) / Double(total) * 100)
            return reading(.battery, (charging ? "↑ " : "") + String(format: "%.0f%%", value), value: value)
        }
        return KeyState(detail: "No battery")
    }

    private func network() -> (input: UInt64, output: UInt64, elapsed: TimeInterval)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        let now = ProcessInfo.processInfo.systemUptime
        var devices: [String: (UInt32, UInt32)] = [:]
        var input: UInt64 = 0, output: UInt64 = 0
        var pointer = head
        while let item = pointer?.pointee {
            pointer = item.ifa_next
            guard item.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = item.ifa_data,
                  item.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            devices[name] = (stats.ifi_ibytes, stats.ifi_obytes)
            if let old = traffic?.devices[name] {
                input += UInt64(stats.ifi_ibytes &- old.0)
                output += UInt64(stats.ifi_obytes &- old.1)
            }
        }
        defer { traffic = (now, devices) }
        guard let traffic else { return nil }
        return (input, output, now - traffic.stamp)
    }
}

@MainActor
final class Soundboard: NSObject, AVAudioPlayerDelegate {
    private var sounds: [String: AVAudioPlayer] = [:]
    var onChange: (() -> Void)?
    func playing(_ path: String) -> Bool { sounds[path]?.isPlaying == true }

    func press(_ tool: DeckTool) throws {
        guard tool.kind == .sound, tool.isValid else { throw DeckError("Select a valid local audio file.") }
        if tool.option == "stop" {
            for player in sounds.values { player.stop() }
            sounds.removeAll()
        } else if let player = sounds[tool.target], player.isPlaying, tool.option == "toggle" {
            player.stop()
            sounds[tool.target] = nil
        } else {
            let url = URL(fileURLWithPath: tool.target)
            guard let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  properties.isRegularFile == true, let bytes = properties.fileSize, bytes > 0, bytes <= 100 * 1024 * 1024,
                  let player = try? AVAudioPlayer(contentsOf: url) else {
                throw DeckError("Choose a readable audio file up to 100 MB.")
            }
            player.delegate = self
            guard player.play() else { throw DeckError("Couldn’t play this sound.") }
            sounds[tool.target]?.stop()
            sounds[tool.target] = player
        }
        onChange?()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self else { return }
            sounds = sounds.filter { ObjectIdentifier($0.value) != id }
            onChange?()
        }
    }
}
