import Foundation
import Network

/// Minimal OSC 1.0 encoder (int32 / float32 / string arguments) sent over UDP.
enum OSCArg {
    case i(Int32)
    case f(Float)
    case s(String)
}

struct OSCMessage {
    let address: String
    let args: [OSCArg]

    var data: Data {
        var d = Data()
        d.appendOSCString(address)
        d.appendOSCString("," + args.map { arg -> String in
            switch arg { case .i: return "i"; case .f: return "f"; case .s: return "s" }
        }.joined())
        for arg in args {
            switch arg {
            case .i(let v): d.appendBigEndian(UInt32(bitPattern: v))
            case .f(let v): d.appendBigEndian(v.bitPattern)
            case .s(let v): d.appendOSCString(v)
            }
        }
        return d
    }
}

/// An OSC bundle lets one UDP packet carry a whole hand, so a frame is never half-applied.
func oscBundle(_ messages: [OSCMessage]) -> Data {
    var d = Data()
    d.appendOSCString("#bundle")
    d.appendBigEndian(UInt32(0)); d.appendBigEndian(UInt32(1)) // timetag: immediately
    for m in messages {
        let md = m.data
        d.appendBigEndian(UInt32(md.count))
        d.append(md)
    }
    return d
}

private extension Data {
    mutating func appendOSCString(_ s: String) {
        append(contentsOf: Array(s.utf8))
        let pad = 4 - (s.utf8.count % 4) // always at least one NUL
        append(contentsOf: [UInt8](repeating: 0, count: pad))
    }
    mutating func appendBigEndian(_ v: UInt32) {
        var be = v.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}

final class OSCSender {
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "osc.send")
    private(set) var host = ""
    private(set) var port: UInt16 = 0

    func configure(host: String, port: UInt16) {
        guard host != self.host || port != self.port else { return }
        connection?.cancel()
        connection = nil
        self.host = host
        self.port = port
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: port) else { return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        c.start(queue: queue)
        connection = c
    }

    func send(_ data: Data) {
        connection?.send(content: data, completion: .idempotent)
    }

    func stop() {
        connection?.cancel()
        connection = nil
        host = ""
        port = 0
    }
}
