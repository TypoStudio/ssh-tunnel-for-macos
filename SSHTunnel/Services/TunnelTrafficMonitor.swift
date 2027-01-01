import Foundation

struct TunnelSpeed: Equatable {
    var upload: Double
    var download: Double

    static func format(_ bytesPerSecond: Double) -> String {
        var value = bytesPerSecond
        for unit in ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"] {
            if value < 999.5 || unit == "TB/s" {
                let number = String(format: unit != "B/s" && value < 9.95 ? "%.1f" : "%.0f", value)
                return "\(number) \(unit)"
            }
            value /= 1000
        }
        return "—"
    }
}

enum SSHTransport: Equatable {
    case direct(port: UInt16, address: String?)
    case proxy

    init(port: UInt16, log: String) {
        // With ProxyJump/ProxyCommand a separate child owns the encrypted socket.
        var address: String?
        for line in log.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("debug1: Executing proxy command:") {
                self = .proxy
                return
            }
            if line.hasPrefix("debug1: Connection established.") { break }
            if line.hasPrefix("debug1: Connecting to "),
               let start = line.lastIndex(of: "["), let end = line.lastIndex(of: "]"), start < end {
                address = String(line[line.index(after: start)..<end])
            }
        }
        self = .direct(port: port, address: address)
    }

    func matches(_ socket: Substring) -> Bool {
        guard case let .direct(port, address) = self,
              let peer = socket.components(separatedBy: "<->").last,
              let separator = peer.lastIndex(where: { $0 == ":" || $0 == "." }),
              UInt16(peer[peer.index(after: separator)...]) == port else { return false }
        guard let address else { return true }
        return peer[..<separator] == address
    }
}

// nettop -L emits a header, then a summary and socket rows for each PID.
// Subtract the encrypted SSH leg from each cumulative summary. This also
// retains transfers on forwarded connections that closed between samples.
struct TunnelTrafficSampler {
    private let sources: [Int32: SSHTransport]

    private struct Bytes {
        var received: UInt64
        var sent: UInt64
    }

    private var current: (pid: Int32, total: Bytes)?
    private var forwarded: [Int32: Bytes] = [:]
    private var previous: [Int32: Bytes] = [:]
    private var sampleTime: TimeInterval?
    private var lastTime: TimeInterval?

    init(sources: [Int32: SSHTransport]) {
        self.sources = sources
    }

    mutating func consume(_ line: String, now: TimeInterval) -> TunnelSpeed? {
        if line.hasPrefix(",bytes_in,bytes_out") {
            // Finish an incomplete sample too, so one missing PID cannot freeze the display.
            let speed = finishSample()
            current = nil
            sampleTime = now
            return speed
        }
        guard sampleTime != nil else { return nil }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 3 else { return nil }
        let name = fields[0]
        let isSocket = name.hasPrefix("tcp4 ") || name.hasPrefix("tcp6 ")
        if !isSocket { current = nil }
        guard let received = UInt64(fields[1]), let sent = UInt64(fields[2]) else { return nil }

        if isSocket {
            guard let (pid, total) = current, sources[pid]?.matches(name) == true,
                  total.received >= received, total.sent >= sent else { return nil }
            forwarded[pid] = Bytes(received: total.received - received, sent: total.sent - sent)
            current = nil
        } else {
            guard name.hasPrefix("ssh."), let pid = Int32(name.dropFirst(4)),
                  let transport = sources[pid] else { return nil }
            let total = Bytes(received: received, sent: sent)
            if transport == .proxy {
                forwarded[pid] = total
            } else {
                current = (pid, total)
            }
        }
        return forwarded.count == sources.count ? finishSample() : nil
    }

    private mutating func finishSample() -> TunnelSpeed? {
        guard let time = sampleTime else { return nil }
        defer {
            previous = forwarded
            forwarded.removeAll(keepingCapacity: true)
            lastTime = time
            sampleTime = nil
        }
        guard let lastTime, time > lastTime else { return nil }
        var speed = TunnelSpeed(upload: 0, download: 0)
        for (id, bytes) in forwarded {
            guard let old = previous[id], bytes.received >= old.received, bytes.sent >= old.sent else { continue }
            // Local clients send uploads to ssh and receive downloads from ssh.
            speed.upload += Double(bytes.received - old.received) / (time - lastTime)
            speed.download += Double(bytes.sent - old.sent) / (time - lastTime)
        }
        return speed
    }
}

@MainActor @Observable
final class TunnelTrafficMonitor {
    private(set) var speed: TunnelSpeed?
    private var process: Process?

    func update(sources: [Int32: SSHTransport]) {
        if let process, process.isRunning { process.terminate() }
        process = nil
        speed = nil
        guard !sources.isEmpty else { return }

        let nettop = Process()
        nettop.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        nettop.arguments = ["-n", "-x", "-m", "tcp", "-L", "0", "-J", "bytes_in,bytes_out"]
            + sources.keys.sorted().flatMap { ["-p", String($0)] }
        // Otherwise CSV output to a pipe is block-buffered for many samples.
        nettop.environment = ["NSUnbufferedIO": "YES", "LC_ALL": "C"]
        let pipe = Pipe()
        nettop.standardOutput = pipe
        do {
            try nettop.run()
        } catch {
            return
        }
        process = nettop

        Task { [weak self] in
            var sampler = TunnelTrafficSampler(sources: sources)
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard self?.process === nettop else { break }
                    if let speed = sampler.consume(line, now: ProcessInfo.processInfo.systemUptime) {
                        self?.speed = speed
                    }
                }
            } catch {
                if nettop.isRunning { nettop.terminate() }
            }
            if self?.process === nettop {
                self?.process = nil
                self?.speed = nil
            }
        }
    }
}
