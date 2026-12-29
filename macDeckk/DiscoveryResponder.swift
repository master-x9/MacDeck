import Darwin
import Foundation
import Network

/// Same port as the WebSocket, but UDP. Some Wi-Fi networks drop Bonjour multicast.
nonisolated enum DiscoveryResponder {
    static let size = 192

    static func reply(to query: Data, hostID: String, name: String) -> Data? {
        guard query.count == size, let text = String(data: query, encoding: .ascii) else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count == 2, parts[0] == "MACDECK/2?", UUID(uuidString: String(parts[1])) != nil else { return nil }
        let header = "MACDECK/2! \(parts[1]) \(hostID) "
        let label = name.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces)
        // A response must never be larger than the request.
        let fits = !label.isEmpty && header.utf8.count + label.utf8.count <= size
        return Data((header + (fits ? label : "MacDeck")).utf8)
    }

    static func start(port: UInt16, hostID: String, name: String, queue: DispatchQueue) -> DispatchSourceRead? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var endpoint = sockaddr_in()
        endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        endpoint.sin_family = sa_family_t(AF_INET)
        endpoint.sin_port = port.bigEndian
        let bound = withUnsafePointer(to: &endpoint) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t($0.pointee.sa_len)) }
        }
        guard bound == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            close(fd)
            return nil
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { close(fd) }
        source.setEventHandler {
            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            var bytes = [UInt8](repeating: 0, count: size + 1)
            let count = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &bytes, size + 1, 0, $0, &length)
                }
            }
            guard count == size, peer.sin_family == AF_INET, UInt16(bigEndian: peer.sin_port) >= 1024,
                  let ip = IPv4Address(Data(bytes: &peer.sin_addr, count: 4)),
                  DeckNetworkManager.isLocalAddress(ip.debugDescription),
                  let response = reply(to: Data(bytes.prefix(count)), hostID: hostID, name: name) else { return }
            response.withUnsafeBytes { buffer in
                withUnsafePointer(to: &peer) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = sendto(fd, buffer.baseAddress, buffer.count, 0, $0, length)
                    }
                }
            }
        }
        source.resume()
        return source
    }
}
