import Foundation
import Network

/// Serves hand data to a PC connected by USB cable.
///
/// The iPhone listens on a TCP port; the PC reaches it through Apple's USB multiplexer
/// (usbmuxd, installed with iTunes / Apple Devices on Windows, built into macOS) using
/// pc/usb_bridge.py, which turns the stream back into OSC/UDP on the PC.
/// Each OSC packet is framed with a 4-byte big-endian length (OSC 1.0 stream framing).
final class USBServer {
    static let port: UInt16 = 9100

    private let queue = DispatchQueue(label: "usb.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]

    var isRunning: Bool { listener != nil }

    func start() {
        queue.async {
            guard self.listener == nil,
                  let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: USBServer.port)!) else { return }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.queue.async { self?.listener?.cancel(); self?.listener = nil } }
            }
            l.start(queue: self.queue)
            self.listener = l
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.clients.values.forEach { $0.cancel() }
            self.clients.removeAll()
        }
    }

    func send(_ packet: Data) {
        queue.async {
            guard !self.clients.isEmpty else { return }
            var framed = Data()
            var len = UInt32(packet.count).bigEndian
            withUnsafeBytes(of: &len) { framed.append(contentsOf: $0) }
            framed.append(packet)
            for c in self.clients.values {
                c.send(content: framed, completion: .contentProcessed { _ in })
            }
        }
    }

    private func accept(_ c: NWConnection) {
        let key = ObjectIdentifier(c)
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.queue.async { self?.clients[key] = nil }
            default: break
            }
        }
        clients[key] = c
        c.start(queue: queue)
        receiveUntilClosed(c)
    }

    /// The PC never sends anything; reading just notices when it disconnects.
    private func receiveUntilClosed(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            if done || error != nil { c.cancel(); return }
            self?.receiveUntilClosed(c)
        }
    }
}
