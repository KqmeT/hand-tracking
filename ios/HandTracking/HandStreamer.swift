import Foundation
import CoreGraphics

/// What the app sends to the PC.
enum StreamMode: String, CaseIterable, Identifiable {
    case osc   // generic OSC: for Unreal Engine's OSC plugin, TouchDesigner, etc.
    case vmt   // Virtual Motion Tracker driver: shows up in SteamVR as Index-style hands

    var id: String { rawValue }
    var title: String {
        switch self {
        case .osc: return "OSC（UE など）"
        case .vmt: return "SteamVR（VMT）"
        }
    }
    var defaultPort: UInt16 { self == .osc ? 9000 : 39570 }
}

/// How the packets reach the PC.
enum StreamTransport: String, CaseIterable, Identifiable {
    case usb   // cable: PC runs pc/usb_bridge.py
    case wifi  // UDP to the PC's IP address
    var id: String { rawValue }
    var title: String { self == .usb ? "USBケーブル" : "Wi-Fi" }
}

/// Turns tracked hands into OSC packets.
///
/// Generic OSC, per detected hand (side = "left" or "right"):
///   /hand/<side>/landmarks  63 floats: x0 y0 z0 … x20 y20 z20 (x, y in 0…1 from the image's top-left; z is 0)
///   /hand/<side>/curl       5 floats: thumb, index, middle, ring, little (0 = straight, 1 = fully bent)
///   /hand/<side>/present    int 1 while seen; a single 0 when it is lost
///
/// VMT: left hand = index 1 (Left Controller, Index compatible), right hand = index 2.
/// The wrist follows the headset (/VMT/Follow/Unity … "HMD") at arm's length, and each finger
/// is driven with /VMT/Skeleton/Scalar from its curl, then /VMT/Skeleton/Apply.
final class HandStreamer {
    private let udp = OSCSender()
    private let usb = USBServer()
    private var transport: StreamTransport = .usb
    private var lastSeen: [String: Bool] = [:]

    /// Only one transport is live at a time.
    func update(enabled: Bool, transport: StreamTransport, host: String, port: UInt16) {
        self.transport = transport
        if enabled && transport == .wifi && !host.isEmpty { udp.configure(host: host, port: port) } else { udp.stop() }
        if enabled && transport == .usb { usb.start() } else { usb.stop() }
    }

    var isActive: Bool { transport == .usb ? usb.isRunning : !udp.host.isEmpty }

    private var sender: (Data) -> Void {
        transport == .usb ? usb.send : udp.send
    }

    func send(hands: [TrackedHand], mode: StreamMode) {
        var seen: Set<String> = []
        for hand in hands {
            guard let isLeft = hand.isLeft else { continue }
            let side = isLeft ? "left" : "right"
            guard !seen.contains(side) else { continue } // one hand per side per frame
            seen.insert(side)
            let curls = fingerCurls(hand.points)
            switch mode {
            case .osc: sender(oscBundle(genericMessages(side: side, hand: hand, curls: curls)))
            case .vmt: sender(oscBundle(vmtMessages(isLeft: isLeft, hand: hand, curls: curls)))
            }
        }
        for side in ["left", "right"] {
            let now = seen.contains(side)
            if lastSeen[side] == true && !now {
                switch mode {
                case .osc:
                    sender(OSCMessage(address: "/hand/\(side)/present", args: [.i(0)]).data)
                case .vmt:
                    // Leave the controller registered but stop moving it; open the hand.
                    let idx: Int32 = side == "left" ? 1 : 2
                    var msgs = (0..<6).map { OSCMessage(address: "/VMT/Skeleton/Scalar", args: [.i(idx), .i(Int32($0)), .f(1), .i(0), .i(0)]) }
                    msgs.append(OSCMessage(address: "/VMT/Skeleton/Apply", args: [.i(idx), .f(0)]))
                    sender(oscBundle(msgs))
                }
            }
            lastSeen[side] = now
        }
    }

    private func genericMessages(side: String, hand: TrackedHand, curls: [Float]) -> [OSCMessage] {
        var coords: [OSCArg] = []
        for p in hand.points {
            coords.append(.f(Float(p?.x ?? -1)))
            coords.append(.f(Float(p?.y ?? -1)))
            coords.append(.f(0))
        }
        return [
            OSCMessage(address: "/hand/\(side)/landmarks", args: coords),
            OSCMessage(address: "/hand/\(side)/curl", args: curls.map { .f($0) }),
            OSCMessage(address: "/hand/\(side)/present", args: [.i(1)]),
        ]
    }

    private func vmtMessages(isLeft: Bool, hand: TrackedHand, curls: [Float]) -> [OSCMessage] {
        let idx: Int32 = isLeft ? 1 : 2
        let enable: Int32 = isLeft ? 5 : 6
        var msgs: [OSCMessage] = []
        if let w = hand.points[0] {
            // Image plane mapped to a 60 x 40 cm window, 40 cm in front of the headset.
            let x = Float(w.x - 0.5) * 0.6
            let y = Float(0.5 - w.y) * 0.4 - 0.15
            msgs.append(OSCMessage(address: "/VMT/Follow/Unity",
                                   args: [.i(idx), .i(enable), .f(0), .f(x), .f(y), .f(0.4), .f(0), .f(0), .f(0), .f(1), .s("HMD")]))
        }
        // Bone sets: 0 root/wrist, 1 thumb … 5 little. Scalar value: 0 = fist, 1 = open hand.
        msgs.append(OSCMessage(address: "/VMT/Skeleton/Scalar", args: [.i(idx), .i(0), .f(1), .i(0), .i(0)]))
        for (k, c) in curls.enumerated() {
            msgs.append(OSCMessage(address: "/VMT/Skeleton/Scalar", args: [.i(idx), .i(Int32(k + 1)), .f(1 - c), .i(0), .i(0)]))
        }
        msgs.append(OSCMessage(address: "/VMT/Skeleton/Apply", args: [.i(idx), .f(0)]))
        return msgs
    }
}

/// Finger bend from 2D landmarks: how much shorter the wrist→tip reach is than the finger's
/// straightened length. Rough (no depth), but stable for open / half / fist.
func fingerCurls(_ pts: [CGPoint?]) -> [Float] {
    let chains = [[0, 1, 2, 3, 4], [0, 5, 6, 7, 8], [0, 9, 10, 11, 12], [0, 13, 14, 15, 16], [0, 17, 18, 19, 20]]
    return chains.enumerated().map { (k, chain) in
        let p = chain.map { pts[$0] }
        guard p.allSatisfy({ $0 != nil }) else { return 0 }
        let q = p.map { $0! }
        var length: CGFloat = 0
        for i in 1..<q.count { length += hypot(q[i].x - q[i - 1].x, q[i].y - q[i - 1].y) }
        guard length > 0 else { return 0 }
        let reach = hypot(q.last!.x - q[0].x, q.last!.y - q[0].y) / length
        // Straight ≈ 0.95; fully bent ≈ 0.45 (thumb bends less: ≈ 0.7).
        let bent: CGFloat = k == 0 ? 0.7 : 0.45
        let c = (0.95 - reach) / (0.95 - bent)
        return Float(min(max(c, 0), 1))
    }
}
