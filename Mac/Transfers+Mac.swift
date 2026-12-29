import SwiftUI

/// Uploads and downloads, in the toolbar: a ring while something moves, and the list in a popover.
struct TransfersButton: View {
    @Environment(DriveModel.self) private var drive
    @State private var showing = false

    var body: some View {
        if !drive.transfers.isEmpty {
            Button { showing.toggle() } label: {
                TransfersSummary(compact: true)
            }
            .help("Transfers")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                TransfersList().frame(width: 340).padding(.vertical, 8)
            }
        }
    }
}

/// One line about what's moving: a ring and a count, or what's waiting or failed.
struct TransfersSummary: View {
    @Environment(DriveModel.self) private var drive
    var compact = false

    var body: some View {
        let running = drive.transfers.filter { $0.state == .running }
        let waiting = drive.transfers.filter { $0.state == .waiting }.count
        let failed = drive.transfers.filter { if case .failed = $0.state { true } else { false } }.count
        HStack(spacing: 6) {
            if !running.isEmpty {
                let done = running.reduce(Int64(0)) { $0 + $1.done }, total = running.reduce(Int64(0)) { $0 + $1.total }
                ProgressView(value: total > 0 ? Double(done) / Double(total) : 0).progressViewStyle(.circular).controlSize(.small)
                Text(running.count == 1 ? (compact ? "1 transfer" : running[0].name) : "\(running.count) transfers").lineLimit(1)
            } else if waiting > 0 {
                Image(systemName: "wifi.slash")
                Text(waiting == 1 ? "1 upload waiting" : "\(waiting) uploads waiting")
            } else if failed > 0 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                Text(failed == 1 ? "1 failed" : "\(failed) failed")
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Done")
            }
        }
        .font(compact ? .callout : .body)
    }
}

/// Every transfer with its progress, a stop button, and Try Again and Clear.
struct TransfersList: View {
    @Environment(DriveModel.self) private var drive
    var limit = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(drive.transfers.suffix(limit)) { t in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: t.upload ? "arrow.up" : "arrow.down").foregroundStyle(.secondary).frame(width: 14)
                        Text(t.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if t.state == .running {
                            Button("Stop", systemImage: "xmark.circle.fill") { t.cancel.withLock { $0 = true } }
                                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                    }
                    switch t.state {
                    case .running:
                        ProgressView(value: t.fraction).controlSize(.small)
                        Text("\(t.done.bytes) of \(t.total.bytes)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    case .waiting: Text("Waiting for a connection").font(.caption).foregroundStyle(.secondary)
                    case .done: Text("Done").font(.caption).foregroundStyle(.secondary)
                    case .failed(let why): Text(why).font(.caption).foregroundStyle(Theme.danger)
                    }
                }
            }
            HStack {
                if drive.transfers.contains(where: { $0.state == .waiting }) { Button("Try Again") { drive.retryWaiting() } }
                Spacer()
                Button("Clear Finished") { drive.clearFinished() }
                    .disabled(!drive.transfers.contains { if case .failed = $0.state { true } else { $0.state == .done } })
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
    }
}
