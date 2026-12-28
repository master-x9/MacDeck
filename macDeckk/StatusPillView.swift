import SwiftUI

struct StatusPillView: View {
    let status: DeckNetworkManager.ConnectionStatus
    let nearby: Int

    private var detail: (title: String, caption: String, tint: Color) {
        switch status {
        case .disconnected: ("Devices", "Service offline", .orange)
        case .waiting: ("Devices", nearby == 0 ? "Connect a phone" : "\(nearby) nearby", .secondary)
        case .connected(let name): (name, "Connected", .mint)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(detail.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(detail.title).font(.system(size: 13, weight: .semibold))
                Text(detail.caption).font(.system(size: 11)).foregroundStyle(detail.tint)
            }
            .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}
