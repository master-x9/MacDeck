import Foundation
import IOKit.ps
import AVFAudio

actor DeckMonitor {
    private var previousCPU: (busy: UInt32, idle: UInt32)?
    private var traffic: (stamp: TimeInterval, devices: [String: (UInt32, UInt32)])?

    nonisolated static func percent(_ used: UInt64, _ total: UInt64) -> String {
        guard total > 0 else { return "—" }
        return "\(min(100, Int((Double(used) / Double(total) * 100).rounded())))%"
    }

    nonisolated static func rate(_ bytes: UInt64, elapsed: TimeInterval) -> String {
        guard elapsed > 0 else { return "—" }
        let value = Double(bytes) / 1024 / elapsed
        if value >= 1024 { return String(format: "%.1f MB/s", value / 1024) }
        return String(format: "%.0f KB/s", value)
    }

    func snapshot(_ metrics: Set<DeckTool.Metric>) -> [String: String] {
        var result: [String: String] = [:]
        var rates: (String, String)?
        for metric in metrics {
            let text: String
            switch metric {
            case .cpu: text = cpu()
            case .memory: text = memory()
            case .battery: text = battery()
            case .clock: text = Date().formatted(date: .omitted, time: .shortened)
            case .download, .upload:
                if rates == nil { rates = network() }
                text = (metric == .download ? rates?.0 : rates?.1) ?? "—"
            }
            result[metric.rawValue] = text
        }
        return result
    }

    private func cpu() -> String {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return "—" }
        let ticks = info.cpu_ticks
        let busy = ticks.0 &+ ticks.1 &+ ticks.3
        defer { previousCPU = (busy, ticks.2) }
        guard let old = previousCPU else { return "…" }
        let work = UInt64(busy &- old.busy)
        return Self.percent(work, work + UInt64(ticks.2 &- old.idle))
    }

    private func memory() -> String {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return "—" }
        let pages = UInt64(info.active_count) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        return Self.percent(pages * UInt64(getpagesize()), ProcessInfo.processInfo.physicalMemory)
    }

    private func battery() -> String {
        guard let source = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let devices = IOPSCopyPowerSourcesList(source)?.takeRetainedValue() as? [CFTypeRef] else { return "No battery" }
        for item in devices {
            guard let info = IOPSGetPowerSourceDescription(source, item)?.takeUnretainedValue() as? [String: Any],
                  let current = info[kIOPSCurrentCapacityKey] as? UInt64,
                  let total = info[kIOPSMaxCapacityKey] as? UInt64 else { continue }
            let charging = (info[kIOPSIsChargingKey] as? Bool) == true
            return (charging ? "↑ " : "") + Self.percent(current, total)
        }
        return "No battery"
    }

    private func network() -> (String, String) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return ("—", "—") }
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
        guard let traffic else { return ("…", "…") }
        return (Self.rate(input, elapsed: now - traffic.stamp), Self.rate(output, elapsed: now - traffic.stamp))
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
