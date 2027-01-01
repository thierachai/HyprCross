#!/bin/bash
# Builds HyprCross 4.0: a live, interruptible camera over the OmniWM cross.
#
# 4.0: talks to OmniWM over its socket instead of starting omniwmctl for every step.
#      Gestures follow each finger separately, so a flickering finger no longer causes jumps.
#      Catch a running slide and it stops under your fingers. Dead ends give a soft rubber band.
#      Better direction detection and speed measurement, and a screenshot taken one step early.
#      Survives OmniWM restarts, trackpads being reconnected and apps that hang.
#      Menu bar: status, Start at Login, Reconnect Trackpad. Rolls back if the new build won't start.
# Keys and gestures are unchanged from 3.9:
#      Option + A S D W moves, with Shift it takes the window along. Option + T F E opens
#      Terminal, Finder or Safari. Option + Q closes. 4-finger swipe moves, 3-finger tap
#      raises floating windows.
# The "feel" settings are at the top of the Core.swift section below.
set -euo pipefail

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple Command Line Tools are missing. Run: xcode-select --install"
  exit 1
fi

SRC="$HOME/HyprCross"
WORK="$SRC/v2"
APP="$HOME/Applications/HyprCross.app"

# Which OmniWM workspace number sits where on the cross (1 is the middle, then left, right, up, down).
# Change them here, or run:  WS_CENTER=5 WS_LEFT=4 ... ./build-hyprcross-omniwm.sh
WS_CENTER="${WS_CENTER:-1}"; WS_LEFT="${WS_LEFT:-2}"; WS_RIGHT="${WS_RIGHT:-3}"
WS_UP="${WS_UP:-4}"; WS_DOWN="${WS_DOWN:-5}"
for n in "$WS_CENTER" "$WS_LEFT" "$WS_RIGHT" "$WS_UP" "$WS_DOWN"; do
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || { echo "Workspace numbers must be positive integers (got '$n')."; exit 1; }
done
if [ "$(printf '%s\n' "$WS_CENTER" "$WS_LEFT" "$WS_RIGHT" "$WS_UP" "$WS_DOWN" | sort -u | wc -l | tr -d ' ')" != 5 ]; then
  echo "The five workspace numbers must all be different."; exit 1
fi

# Find omniwmctl. An app started with "open" has almost no PATH, so the full path is baked in.
OMNI="$(command -v omniwmctl || true)"
for c in /opt/homebrew/bin/omniwmctl "$HOME/.local/bin/omniwmctl" /usr/local/bin/omniwmctl \
         "$HOME/bin/omniwmctl" /Applications/OmniWM.app/Contents/MacOS/omniwmctl; do
  [ -n "$OMNI" ] && break
  [ -x "$c" ] && OMNI="$c"
done
[ -n "$OMNI" ] || { echo "Could not find omniwmctl. Use OmniWM's menu: Install CLI to PATH."; exit 1; }
"$OMNI" ping >/dev/null 2>&1 || { echo "OmniWM is not answering. Is it running, with IPC enabled in its settings?"; exit 1; }
echo "Using $OMNI"
mkdir -p "$WORK"
rm -rf "$WORK/src"
mkdir -p "$WORK/src"

# ============================== Core.swift ==============================
cat > "$WORK/src/Core.swift" <<'SWIFT_EOF'
// Pure logic: the cross, the motion and the gesture. No AppKit here, so it can be tested on its own.
import Foundation

// MARK: - Feel (safe to tune)
enum Feel {
    static let swipeFingers = 4
    static let gain: CGFloat = 2.5          // 40% of the trackpad width = one full screen
    static let commitAt: CGFloat = 0.40     // how far the swipe must be "heading" to switch
    static let projection: CGFloat = 0.15   // seconds of finger speed added to that heading
    static let flickBack: CGFloat = 0.8     // moving back faster than this (screens/s) cancels
    static let dockRate: CGFloat = 60       // Apple's slide: 60 = 60 Hz timing, 120 = slower
    static let gap: CGFloat = 24            // dark seam between workspaces
    static let fadeTime = 0.12
    static let padAspect: CGFloat = 1.6     // trackpad width / height, to judge direction in millimetres
    static let axisSlop: CGFloat = 0.012    // movement (of pad width) before a direction is chosen
    static let axisRecheck: CGFloat = 0.10  // below this progress (screens) the direction may still change
    static let liftGrace = 0.035            // a finger may flicker off for this long without ending the swipe
    static let velocityWindow = 0.08        // seconds of movement used to measure finger speed
    static let tapTime = 0.30
    static let tapSlop: CGFloat = 0.03
}

// MARK: - The cross
enum Direction: String {
    case left, right, up, down
    var step: CGPoint {
        switch self {
        case .left: return CGPoint(x: -1, y: 0)
        case .right: return CGPoint(x: 1, y: 0)
        case .up: return CGPoint(x: 0, y: 1)
        case .down: return CGPoint(x: 0, y: -1)
        }
    }
}

enum Spot: String, CaseIterable {
    case center = "Center", left = "Left", right = "Right", up = "Up", down = "Down"

    var home: CGPoint {
        switch self {
        case .center: return CGPoint(x: 0, y: 0)
        case .left: return CGPoint(x: -1, y: 0)
        case .right: return CGPoint(x: 1, y: 0)
        case .up: return CGPoint(x: 0, y: 1)
        case .down: return CGPoint(x: 0, y: -1)
        }
    }

    func neighbor(_ direction: Direction) -> Spot? {
        let there = CGPoint(x: home.x + direction.step.x, y: home.y + direction.step.y)
        return Spot.allCases.first { $0.home == there }
    }

    static func nearest(to p: CGPoint) -> Spot {
        func distance(_ s: Spot) -> CGFloat { hypot(s.home.x - p.x, s.home.y - p.y) }
        return Spot.allCases.min { distance($0) < distance($1) }!
    }
}

// MARK: - The macOS Dock's own slide
// Formula as measured on macOS 27 by github.com/iruom/smooth-spaces. Each step:
//     v = v * 0.695 + 2 * (target - x);   x = x + v / rate
// It stops on arrival, so it never bounces. Frames in between are interpolated.
struct DockSpring {
    private var previous: CGFloat = 0, next: CGFloat = 0
    private var clock: CGFloat = 0
    private(set) var value: CGFloat = 0        // distance still to go, in screens
    private(set) var velocity: CGFloat = 0

    init(from x: CGFloat = 0, velocity v: CGFloat = 0) {
        next = x
        velocity = v
        advance()
        value = x
    }

    private mutating func advance() {
        previous = next
        velocity = velocity * 0.695 - 2 * next
        let moved = next + velocity / Feel.dockRate
        if moved * next < 0 { next = 0; velocity = 0 } else { next = moved }
    }

    mutating func step(_ dt: CGFloat) {
        clock += max(0, dt) * Feel.dockRate
        while clock >= 1 { advance(); clock -= 1 }
        value = previous + (next - previous) * clock
    }

    var atRest: Bool { abs(previous) < 0.001 && abs(next) < 0.001 && abs(velocity) < 0.02 }
}

// MARK: - Fingers
struct Finger {
    var id: Int32
    var x: CGFloat      // 0...1 across the pad
    var y: CGFloat      // 0...1 up the pad
}

// Turns raw touch frames into one clean movement. Each finger is followed by its own identifier,
// so a finger that lands, lifts or flickers never makes the picture jump.
struct SwipeTracker {
    enum Event: Equatable {
        case began
        case moved
        case ended(cancelled: Bool)
        case tap                      // three-finger tap
    }

    private(set) var tracking = false
    private(set) var translation = CGPoint.zero          // total movement, in pad units
    private var samples: [(t: Double, p: CGPoint)] = []
    private var last: [Int32: CGPoint] = [:]
    private var shortSince: Double?                      // when a finger went missing
    private var needsLift = false

    private var owner: Int?                              // the trackpad being used
    private var ownerSeen = 0.0

    private var touchStart: Double?
    private var maxFingers = 0
    private var tapTravel: CGFloat = 0
    private var previousFrame: [Int32: CGPoint] = [:]

    mutating func requireLift() { needsLift = true; tracking = false }

    mutating func reset() { self = SwipeTracker() }

    mutating func process(device: Int, fingers: [Finger], time: Double) -> [Event] {
        // A second trackpad must not interrupt the one in use.
        if let o = owner, o != device {
            if fingers.isEmpty || time - ownerSeen < 0.5 { return [] }
            previousFrame = [:]; touchStart = nil
        }
        owner = fingers.isEmpty ? nil : device
        ownerSeen = time

        var now: [Int32: CGPoint] = [:]
        for f in fingers { now[f.id] = CGPoint(x: f.x, y: f.y) }
        var events: [Event] = []

        trackTap(now, time: time, into: &events)
        previousFrame = now
        if now.count < 2 { needsLift = false }

        if tracking {
            if now.count == Feel.swipeFingers {
                shortSince = nil
                move(now, time: time)
                events.append(.moved)
            } else if now.count > Feel.swipeFingers {
                finish(cancelled: true, into: &events)
            } else if now.isEmpty {
                finish(cancelled: false, into: &events)
            } else {
                if shortSince == nil { shortSince = time }
                if time - shortSince! >= Feel.liftGrace { finish(cancelled: false, into: &events) }
            }
        } else if now.count == Feel.swipeFingers && !needsLift {
            tracking = true
            translation = .zero
            samples = [(time, .zero)]
            last = now
            shortSince = nil
            events.append(.began)
        }
        return events
    }

    private mutating func move(_ now: [Int32: CGPoint], time: Double) {
        var dx: CGFloat = 0, dy: CGFloat = 0, n: CGFloat = 0
        for (id, p) in now {
            if let old = last[id] { dx += p.x - old.x; dy += p.y - old.y; n += 1 }
        }
        last = now
        if n > 0 { translation.x += dx / n; translation.y += dy / n }
        samples.append((time, translation))
        while samples.count > 2 && time - samples[1].t > Feel.velocityWindow { samples.removeFirst() }
    }

    private mutating func finish(cancelled: Bool, into events: inout [Event]) {
        tracking = false
        needsLift = previousFrame.count >= 2
        shortSince = nil
        events.append(.ended(cancelled: cancelled))
    }

    // Finger speed in pad units per second: a straight-line fit over the last few frames,
    // which is far steadier than comparing just two of them.
    func velocity() -> CGPoint {
        guard let newest = samples.last else { return .zero }
        let recent = samples.filter { newest.t - $0.t <= Feel.velocityWindow }
        guard recent.count >= 2 else { return .zero }
        let n = CGFloat(recent.count)
        let mt = recent.reduce(0.0) { $0 + $1.t } / Double(n)
        let mx = recent.reduce(0) { $0 + $1.p.x } / n
        let my = recent.reduce(0) { $0 + $1.p.y } / n
        var tt: CGFloat = 0, tx: CGFloat = 0, ty: CGFloat = 0
        for s in recent {
            let dt = CGFloat(s.t - mt)
            tt += dt * dt; tx += dt * (s.p.x - mx); ty += dt * (s.p.y - my)
        }
        guard tt > 1e-6 else { return .zero }
        return CGPoint(x: tx / tt, y: ty / tt)
    }

    // Exactly 3 fingers, down and up quickly, without moving.
    private mutating func trackTap(_ now: [Int32: CGPoint], time: Double, into events: inout [Event]) {
        if !now.isEmpty && touchStart == nil { touchStart = time; maxFingers = 0; tapTravel = 0 }
        guard let start = touchStart else { return }
        maxFingers = max(maxFingers, now.count)
        if now.count == 3 {
            var moved: CGFloat = 0
            for (id, p) in now {
                if let old = previousFrame[id] { moved += hypot(p.x - old.x, p.y - old.y) / 3 }
            }
            tapTravel += moved
        }
        if now.isEmpty {
            if maxFingers == 3 && tapTravel <= Feel.tapSlop && time - start < Feel.tapTime { events.append(.tap) }
            touchStart = nil
        }
    }
}

// MARK: - From fingers to camera
// The camera is measured in screens: (0,0) is Center, (-1,0) is Left, and so on.
struct SwipeModel {
    let base: Spot               // the spot the swipe starts from (nearest one, if caught mid-slide)
    let start: CGPoint           // where the camera was when the fingers landed
    private(set) var horizontal: Bool?

    init(camera: CGPoint) {
        start = camera
        base = Spot.nearest(to: camera)
        // Caught in the middle of a slide: the direction is already decided.
        let dx = abs(camera.x - base.home.x), dy = abs(camera.y - base.home.y)
        if max(dx, dy) > 0.02 { horizontal = dx >= dy }
        midSlide = horizontal != nil
    }

    private let midSlide: Bool

    mutating func update(translation t: CGPoint) {
        if midSlide { return }
        let x = abs(t.x), y = abs(t.y) / Feel.padAspect      // compare real distances
        if horizontal == nil {
            if max(x, y) > Feel.axisSlop { horizontal = x >= y }
        } else if max(x, y) * Feel.gain < Feel.axisRecheck {
            // Still barely moved: forgive a crooked start.
            if horizontal == true && y > x * 1.5 { horizontal = false }
            else if horizontal == false && x > y * 1.5 { horizontal = true }
        }
    }

    private func limits(_ horizontal: Bool) -> (low: CGFloat, high: CGFloat) {
        let low: Direction = horizontal ? .left : .down
        let high: Direction = horizontal ? .right : .up
        return (base.neighbor(low) == nil ? 0 : -1, base.neighbor(high) == nil ? 0 : 1)
    }

    // Distance from `base` along the chosen axis, before any resistance.
    private func raw(_ t: CGPoint, _ horizontal: Bool) -> CGFloat {
        // The picture follows the fingers: swiping right moves the camera left.
        horizontal ? start.x - base.home.x - t.x * Feel.gain
                   : start.y - base.home.y - t.y * Feel.gain
    }

    // Past the end of the cross the picture resists, like scrolling past the end of a page.
    static func rubberBand(_ excess: CGFloat) -> CGFloat {
        let reach: CGFloat = 0.25
        return reach * (1 - 1 / (excess * 0.55 / reach + 1))
    }

    func along(translation t: CGPoint) -> CGFloat {
        guard let h = horizontal else { return 0 }
        let value = raw(t, h), (low, high) = limits(h)
        if value > high { return high + SwipeModel.rubberBand(value - high) }
        if value < low { return low - SwipeModel.rubberBand(low - value) }
        return value
    }

    func position(translation t: CGPoint) -> CGPoint {
        guard let h = horizontal else { return start }
        let a = along(translation: t)
        return h ? CGPoint(x: base.home.x + a, y: base.home.y) : CGPoint(x: base.home.x, y: base.home.y + a)
    }

    // Camera speed along the axis, in screens per second.
    func speed(fingerVelocity v: CGPoint) -> CGFloat {
        guard let h = horizontal else { return 0 }
        return max(-12, min(12, -(h ? v.x : v.y) * Feel.gain))
    }

    // Where the swipe ends up. `heading` is where the screen was already going.
    func destination(translation t: CGPoint, fingerVelocity v: CGPoint, cancelled: Bool, heading: Spot) -> Spot {
        // Touched but not really moved (even in mid-slide): carry on to where we were going.
        guard let h = horizontal, max(abs(t.x), abs(t.y)) > Feel.axisSlop else { return heading }
        if cancelled { return base }
        let a = along(translation: t), s = speed(fingerVelocity: v)
        let projected = a + s * Feel.projection
        let sign: CGFloat = projected > Feel.commitAt ? 1 : (projected < -Feel.commitAt ? -1 : 0)
        guard sign != 0, a * sign > 0.05, s * sign > -Feel.flickBack else { return base }
        let direction: Direction = h ? (sign > 0 ? .right : .left) : (sign > 0 ? .up : .down)
        return base.neighbor(direction) ?? base
    }
}
SWIFT_EOF

# ============================== OmniLink.swift ==============================
cat > "$WORK/src/OmniLink.swift" <<'SWIFT_EOF'
// Talks to OmniWM over its own socket, so a command costs about a millisecond instead of
// starting a new omniwmctl process each time. omniwmctl stays as a fallback.
import Foundation
#if canImport(Darwin)
import Darwin
private let streamType = SOCK_STREAM
#else
import Glibc
private let streamType = Int32(SOCK_STREAM.rawValue)
#endif

struct OmniReply {
    var ok = false
    var code = ""                          // OmniWM's error code, for example "ignored_overview"
    var payload: [String: Any] = [:]
    var done: Bool { ok || code == "no_change" }

    init(ok: Bool = false, code: String = "") { self.ok = ok; self.code = code }
    init(json: [String: Any]) {
        ok = json["ok"] as? Bool ?? false
        code = json["code"] as? String ?? ""
        payload = (json["result"] as? [String: Any])?["payload"] as? [String: Any] ?? [:]
    }
}

// One request, in both forms: the socket message and the equivalent omniwmctl arguments.
struct OmniRequest {
    let kind: String
    let payload: [String: Any]
    let cli: [String]

    static func command(_ name: String, workspace: Int? = nil) -> OmniRequest {
        var p: [String: Any] = ["name": name]
        var cli = ["command", name]
        if let n = workspace { p["arguments"] = ["workspaceNumber": n]; cli.append(String(n)) }
        return OmniRequest(kind: "command", payload: p, cli: cli)
    }

    static func moveWindow(_ id: String, to workspace: Int) -> OmniRequest {
        OmniRequest(kind: "window",
                    payload: ["name": "move-to-workspace", "windowId": id,
                              "workspaceTarget": ["kind": "raw-id", "value": String(workspace)]],
                    cli: ["window", "move-to-workspace", id, String(workspace)])
    }

    static func focusWindow(_ id: String) -> OmniRequest {
        OmniRequest(kind: "window", payload: ["name": "focus", "windowId": id], cli: ["window", "focus", id])
    }

    static func query(_ name: String, selectors: [String: Any] = [:], fields: [String] = []) -> OmniRequest {
        var cli = ["query", name]
        for key in selectors.keys.sorted() { cli.append("--\(key)") }
        if !fields.isEmpty { cli += ["--fields", fields.joined(separator: ",")] }
        return OmniRequest(kind: "query",
                           payload: ["name": name, "selectors": selectors, "fields": fields], cli: cli)
    }
}

// A blocking line-based connection. Use from one thread at a time.
final class OmniSocket {
    private var fd: Int32 = -1
    private var buffer = Data()
    private var token = ""
    private var version = 0
    let path: String

    static var defaultPath: String {
        if let p = ProcessInfo.processInfo.environment["OMNIWM_SOCKET"], !p.isEmpty { return p }
        return NSHomeDirectory() + "/Library/Application Support/com.barut.OmniWM/ipc.sock"
    }

    init(path: String = OmniSocket.defaultPath) { self.path = path }
    deinit { close() }

    var isOpen: Bool { fd >= 0 }

    func close() {
        if fd >= 0 {
            #if canImport(Darwin)
            Darwin.close(fd)
            #else
            Glibc.close(fd)
            #endif
        }
        fd = -1
        buffer = Data()
    }

    // Connects and learns which protocol version OmniWM speaks.
    // `timeout` is how long a read may wait; 0 waits for ever (used for events).
    func open(timeout: Double) -> Bool {
        close()
        guard let secret = try? String(contentsOfFile: path + ".secret", encoding: .utf8) else { return false }
        token = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { return false }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { close(); return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        guard result == 0 else { close(); return false }
        setTimeout(1.5)
        // "version" is the one request OmniWM answers whatever version we claim.
        guard write(line(kind: "version", payload: nil, version: 1)), let reply = readJSON(),
              let info = (reply["result"] as? [String: Any])?["payload"] as? [String: Any],
              let v = info["protocolVersion"] as? Int else { close(); return false }
        version = v
        setTimeout(timeout)
        return true
    }

    private func setTimeout(_ seconds: Double) {
        var tv = timeval()
        tv.tv_sec = .init(Int(seconds))
        tv.tv_usec = .init(Int((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private func line(kind: String, payload: [String: Any]?, version: Int) -> Data {
        var message: [String: Any] = ["version": version, "id": UUID().uuidString, "kind": kind,
                                      "authorizationToken": token]
        if let payload = payload { message["payload"] = payload }
        var data = (try? JSONSerialization.data(withJSONObject: message)) ?? Data()
        data.append(0x0A)
        return data
    }

    func send(kind: String, payload: [String: Any]) -> Bool {
        write(line(kind: kind, payload: payload, version: version))
    }

    private func write(_ data: Data) -> Bool {
        guard fd >= 0 else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            var sent = 0
            while sent < raw.count {
                #if canImport(Darwin)
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                #else
                let n = Glibc.send(fd, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
                #endif
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    // The next line as JSON, or nil when the connection ended or timed out.
    func readJSON() -> [String: Any]? {
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                return (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
            }
            if fd < 0 || buffer.count > 4 << 20 { return nil }
            let n = recv(fd, &chunk, chunk.count, 0)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

// Requests run one at a time, in the order they were made.
final class OmniLink: @unchecked Sendable {
    private let queue = DispatchQueue(label: "hyprcross.omni", qos: .userInteractive)
    private let socket: OmniSocket
    private let cliPath: String

    init(cliPath: String, socketPath: String = OmniSocket.defaultPath) {
        self.cliPath = cliPath
        socket = OmniSocket(path: socketPath)
    }

    func send(_ request: OmniRequest) async -> OmniReply {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: self.sendNow(request)) }
        }
    }

    private func sendNow(_ request: OmniRequest) -> OmniReply {
        // A second try covers a connection that went stale, for example after OmniWM restarted.
        for _ in 0..<2 {
            if !socket.isOpen && !socket.open(timeout: 1.5) { break }
            guard socket.send(kind: request.kind, payload: request.payload) else { socket.close(); continue }
            guard let json = socket.readJSON() else { socket.close(); continue }
            let reply = OmniReply(json: json)
            if ["unauthorized", "protocol_mismatch"].contains(reply.code) { socket.close(); continue }
            if reply.code == "invalid_request" { break }     // message shape changed: let omniwmctl do it
            return reply
        }
        return runCLI(request.cli)
    }

    private func runCLI(_ args: [String]) -> OmniReply {
        guard FileManager.default.isExecutableFile(atPath: cliPath) else { return OmniReply(code: "unreachable") }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return OmniReply(code: "unreachable") }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return OmniReply(json: json)
        }
        return OmniReply(ok: process.terminationStatus == 0)
    }
}

// Calls `onChange` whenever OmniWM reports that something changed, reconnecting as needed.
final class OmniEvents: @unchecked Sendable {
    private let path: String
    private let onChange: @Sendable (String) -> Void     // channel name, or "connected"

    init(socketPath: String = OmniSocket.defaultPath, onChange: @escaping @Sendable (String) -> Void) {
        path = socketPath
        self.onChange = onChange
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "hyprcross.events"
        thread.start()
    }

    private func run() {
        let socket = OmniSocket(path: path)
        var delay = 0.5
        while true {
            if socket.open(timeout: 0),
               socket.send(kind: "subscribe", payload: ["channels": ["active-workspace", "windows-changed", "display-changed"],
                                                        "allChannels": false, "sendInitial": false]),
               socket.readJSON()?["ok"] as? Bool == true {
                delay = 0.5
                onChange("connected")
                while let event = socket.readJSON() { onChange(event["channel"] as? String ?? "") }
            }
            socket.close()
            Thread.sleep(forTimeInterval: delay)
            delay = min(delay * 2, 5)
        }
    }
}
SWIFT_EOF

# ============================== Desktop.swift ==============================
cat > "$WORK/src/Desktop.swift" <<'SWIFT_EOF'
// What HyprCross knows about OmniWM, and what it asks OmniWM to do.
import Foundation
import CoreGraphics
import os

let logger = Logger(subsystem: "local.hyprcross", category: "app")

// If the workspace on the main screen is not part of the cross, a swipe takes its windows to Center.
let gatherStrayWindows = true

// These placeholders are filled in by the build script.
let omniPath: String = {
    let baked = "__OMNIWMCTL__"
    let home = NSHomeDirectory()
    let options = [baked, "/opt/homebrew/bin/omniwmctl", "/usr/local/bin/omniwmctl",
                   "\(home)/.local/bin/omniwmctl", "\(home)/bin/omniwmctl",
                   "/Applications/OmniWM.app/Contents/MacOS/omniwmctl"]
    return options.first { FileManager.default.isExecutableFile(atPath: $0) } ?? baked
}()

// Which OmniWM workspace number is which spot on the cross.
let workspaceNumber: [Spot: Int] = [
    .center: __WS_CENTER__, .left: __WS_LEFT__, .right: __WS_RIGHT__, .up: __WS_UP__, .down: __WS_DOWN__,
]
func spot(for number: Int) -> Spot? { workspaceNumber.first { $0.value == number }?.key }

let omniwm = OmniLink(cliPath: omniPath)

struct ManagedWindow {
    let id: String              // OmniWM's own id, used to act on the window
    let windowID: CGWindowID    // macOS id, used to picture it
    let workspace: Int?
    let focused: Bool
    let hiddenReason: String?
}

private func number(_ value: Any?) -> Int? { (value as? [String: Any])?["number"] as? Int }

// nil means OmniWM did not answer, which is different from "there are no windows".
func managedWindows() async -> [ManagedWindow]? {
    let reply = await omniwm.send(.query("windows", fields: ["id", "window-id", "workspace", "is-focused", "hidden-reason"]))
    guard reply.ok, let list = reply.payload["windows"] as? [[String: Any]] else { return nil }
    return list.compactMap { w in
        guard let id = w["id"] as? String, let raw = w["windowId"] as? Int, raw > 0 else { return nil }
        return ManagedWindow(id: id, windowID: CGWindowID(raw), workspace: number(w["workspace"]),
                             focused: w["isFocused"] as? Bool ?? false, hiddenReason: w["hiddenReason"] as? String)
    }
}

// The workspace showing on the main screen, even while you work on a second one.
func mainWorkspace() async -> Int? {
    let reply = await omniwm.send(.query("displays", selectors: ["main": true], fields: ["is-main", "active-workspace"]))
    let displays = reply.payload["displays"] as? [[String: Any]]
    return number(displays?.first?["activeWorkspace"])
}

// The workspace you are working on, on whichever screen.
func interactionWorkspace() async -> Int? {
    let reply = await omniwm.send(.query("active-workspace"))
    return number(reply.payload["workspace"])
}

enum CrossAction {
    case switchTo(Spot)                  // go to a spot on the cross
    case move(window: String, to: Spot)  // take that window there and follow it
}

func carryOut(_ action: CrossAction) async -> Bool {
    switch action {
    case .switchTo(let spot):
        let reply = await omniwm.send(.command("switch-workspace", workspace: workspaceNumber[spot]!))
        if !reply.done { logger.error("switch failed: \(reply.code, privacy: .public)") }
        return reply.done
    case .move(let window, let spot):
        let target = workspaceNumber[spot]!
        let moved = await omniwm.send(.moveWindow(window, to: target))
        if !moved.done { logger.error("move failed: \(moved.code, privacy: .public)"); return false }
        let switched = await omniwm.send(.command("switch-workspace", workspace: target))
        _ = await omniwm.send(.focusWindow(window))          // the window stays focused
        return switched.done
    }
}

// Takes windows left on a workspace outside the cross to Center, so nothing is stranded.
func comeHome() async -> Bool {
    guard gatherStrayWindows, let here = await mainWorkspace(), spot(for: here) == nil,
          let center = workspaceNumber[.center], let windows = await managedWindows() else { return false }
    for window in windows where window.workspace == here && window.hiddenReason != "scratchpad" {
        _ = await omniwm.send(.moveWindow(window.id, to: center))
    }
    return await omniwm.send(.command("switch-workspace", workspace: center)).done
}

func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
SWIFT_EOF

# ============================== Trackpad.swift ==============================
cat > "$WORK/src/Trackpad.swift" <<'SWIFT_EOF'
// Raw trackpad input, the scroll blocker, and noticing trackpads that come and go.
import AppKit
import IOKit

typealias ContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
private typealias CreateList = @convention(c) () -> UnsafeMutableRawPointer?
private typealias Register = @convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void
private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void

// Stops the app under the cursor from scrolling while you swipe.
// Shared between the trackpad thread and the event tap thread, hence the lock.
final class ScrollGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latched = Set<Int>()    // trackpads with 3+ fingers, until all are lifted
    private var latchedAt = 0.0         // never block if touch updates stop
    private var eatMomentum = false

    func touches(device: Int, arriving: Int) {
        lock.lock(); defer { lock.unlock() }
        if arriving >= 3 { latched.insert(device); eatMomentum = true }
        else if arriving == 0 { latched.remove(device) }
        if latched.contains(device) && arriving > 0 { latchedAt = CACurrentMediaTime() }
    }

    func shouldDrop(phase: Int64, momentum: Int64, continuous: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !continuous { return false }                          // a mouse wheel is never blocked
        if !latched.isEmpty && CACurrentMediaTime() - latchedAt < 0.3 {
            return !(phase == 4 || phase == 8)                   // let "gesture ended" through
        }
        if eatMomentum && momentum != 0 { return true }          // no coasting after a swipe
        if phase == 1 || phase == 128 { eatMomentum = false }
        return false
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        latched = []; eatMomentum = false
    }
}

let scrollGate = ScrollGate()
private var scrollTap: CFMachPort?

private let onScroll: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = scrollTap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    let drop = scrollGate.shouldDrop(
        phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
        momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
        continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0)
    return drop ? nil : Unmanaged.passUnretained(event)
}

// The tap runs on its own thread: if the app is ever busy, scrolling system-wide must not stall.
func startScrollBlock() -> Bool {
    if scrollTap != nil { return true }
    let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                      eventsOfInterest: mask, callback: onScroll, userInfo: nil) else { return false }
    scrollTap = tap
    let thread = Thread {
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        CFRunLoopRun()
    }
    thread.name = "hyprcross.scroll"
    thread.qualityOfService = .userInteractive
    thread.start()
    return true
}

func enableScrollBlock() {
    if let tap = scrollTap { CGEvent.tapEnable(tap: tap, enable: true) }
}

private let onContact: ContactCallback = { device, data, total, time, _ in
    var fingers: [Finger] = []
    var arriving = 0                                   // includes fingers just about to touch
    if let data = data {
        for i in 0..<Int(total) {
            let base = i * 96                          // size of one touch record
            let state = data.load(fromByteOffset: base + 20, as: Int32.self)
            if (1...4).contains(state) { arriving += 1 }
            if state == 3 || state == 4 {              // finger is on the pad
                fingers.append(Finger(id: data.load(fromByteOffset: base + 16, as: Int32.self),
                                      x: CGFloat(data.load(fromByteOffset: base + 32, as: Float.self)),
                                      y: CGFloat(data.load(fromByteOffset: base + 36, as: Float.self))))
            }
        }
    }
    let key = Int(bitPattern: device)
    scrollGate.touches(device: key, arriving: arriving)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { Controller.shared.touch(device: key, fingers: fingers, time: time) }
    }
    return 0
}

private let multitouchPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

final class Trackpads {
    private var devices: CFArray?
    private var retired: [CFArray] = []      // kept alive in case a late callback still uses them
    var count: Int { devices.map { CFArrayGetCount($0) } ?? 0 }

    @discardableResult
    func start() -> Bool {
        stop()
        guard let lib = dlopen(multitouchPath, RTLD_NOW),
              let c = dlsym(lib, "MTDeviceCreateList"),
              let r = dlsym(lib, "MTRegisterContactFrameCallback"),
              let s = dlsym(lib, "MTDeviceStart") else { return false }
        let create = unsafeBitCast(c, to: CreateList.self)
        let register = unsafeBitCast(r, to: Register.self)
        let begin = unsafeBitCast(s, to: Start.self)
        guard let raw = create() else { return false }
        let list = Unmanaged<CFArray>.fromOpaque(raw).takeRetainedValue()
        devices = list
        for i in 0..<CFArrayGetCount(list) {
            guard let item = CFArrayGetValueAtIndex(list, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: item)
            register(device, onContact)
            begin(device, 0)
        }
        return count > 0
    }

    func stop() {
        guard let list = devices,
              let lib = dlopen(multitouchPath, RTLD_NOW),
              let u = dlsym(lib, "MTUnregisterContactFrameCallback"),
              let s = dlsym(lib, "MTDeviceStop") else { return }
        let unregister = unsafeBitCast(u, to: Register.self)
        let halt = unsafeBitCast(s, to: Stop.self)
        for i in 0..<CFArrayGetCount(list) {
            guard let item = CFArrayGetValueAtIndex(list, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: item)
            unregister(device, onContact)
            halt(device)
        }
        retired.append(list)
        devices = nil
    }
}

private func drain(_ iterator: io_iterator_t) {
    while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
}

// Notices a Magic Trackpad being connected or disconnected.
func watchTrackpads() {
    guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
    IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
    for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
        var iterator: io_iterator_t = 0
        let result = IOServiceAddMatchingNotification(port, kind, IOServiceMatching("AppleMultitouchDevice"), { _, found in
            drain(found)
            DispatchQueue.main.async { MainActor.assumeIsolated { Controller.shared.woke() } }
        }, nil, &iterator)
        if result == KERN_SUCCESS { drain(iterator) }     // this also arms the notification
    }
}
SWIFT_EOF

# ============================== Pictures.swift ==============================
cat > "$WORK/src/Pictures.swift" <<'SWIFT_EOF'
// Screen, wallpaper and window pictures.
import AppKit
import ImageIO
import ScreenCaptureKit

// Gives up after `seconds`, so a capture that never returns cannot freeze anything.
@MainActor
func limited(_ seconds: Double, _ work: @escaping @MainActor () async -> CGImage?) async -> CGImage? {
    await withCheckedContinuation { (done: CheckedContinuation<CGImage?, Never>) in
        var finished = false
        let finish: @MainActor (CGImage?) -> Void = { image in
            if !finished { finished = true; done.resume(returning: image) }
        }
        Task { @MainActor in finish(await work()) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            finish(nil)
        }
    }
}

// Where windows are (instant, no screenshot needed)
struct Placement {
    var frame: CGRect   // global coordinates, origin at the top left
    var z: Int          // 0 is frontmost
}

func onScreenWindows() -> [CGWindowID: Placement] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [:] }
    var result: [CGWindowID: Placement] = [:]
    for (z, info) in list.enumerated() {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID,
              (info[kCGWindowLayer as String] as? Int) == 0,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
        result[id] = Placement(frame: frame, z: z)
    }
    return result
}

@MainActor
final class Shooter {
    private var windows: [CGWindowID: SCWindow] = [:]
    private var content: SCShareableContent?
    private var loading: Task<Void, Never>?

    private var screen: NSScreen? { NSScreen.screens.first }

    func reset() { content = nil; windows = [:]; loading = nil }

    // Listing the screen content is slow, so share one request between callers.
    func reload() async {
        // Without permission, asking again every few seconds would keep prompting.
        if !CGPreflightScreenCaptureAccess() { return }
        if let running = loading { await running.value; return }
        let task = Task { @MainActor in
            if let fresh = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) {
                self.content = fresh
                self.windows = Dictionary(fresh.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            }
            self.loading = nil
        }
        loading = task
        await task.value
    }

    private var display: SCDisplay? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let id = screen?.deviceDescription[key] as? CGDirectDisplayID
        return content?.displays.first { $0.displayID == id }
    }

    private func areaShot(_ filter: SCContentFilter, _ area: NSRect) async -> CGImage? {
        guard let screen = screen else { return nil }
        let full = screen.frame
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: area.minX - full.minX, y: full.maxY - area.maxY,
                                   width: area.width, height: area.height)
        config.width = Int(area.width * screen.backingScaleFactor)
        config.height = Int(area.height * screen.backingScaleFactor)
        config.showsCursor = false
        return await limited(0.8) {
            try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    // Exactly what is on screen now, without our own overlay.
    func screenPicture(_ area: NSRect) async -> CGImage? {
        if display == nil { await reload() }
        guard let display = display else { return nil }
        let mine = content?.windows.filter { $0.owningApplication?.processID == getpid() } ?? []
        let image = await areaShot(SCContentFilter(display: display, excludingWindows: mine), area)
        if image == nil { reset() }
        return image
    }

    // Only the wallpaper and desktop icons: they live below layer 0.
    func wallpaper(_ area: NSRect) async -> CGImage? {
        await reload()
        guard let display = display, let content = content else { return nil }
        let desktop = content.windows.filter { $0.windowLayer < 0 && $0.isOnScreen }
        if desktop.isEmpty { return nil }
        return await areaShot(SCContentFilter(display: display, including: desktop), area)
    }

    // One window, complete, even while OmniWM has it parked off screen.
    func windowPicture(_ id: CGWindowID, size: CGSize?) async -> CGImage? {
        if windows[id] == nil { await reload() }
        guard let window = windows[id], let screen = screen else { return nil }
        let points = size ?? window.frame.size
        let config = SCStreamConfiguration()
        config.width = max(1, Int(points.width * screen.backingScaleFactor))
        config.height = max(1, Int(points.height * screen.backingScaleFactor))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        return await limited(0.8) {
            try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }
}

// MARK: - Wallpaper memory
let wallpaperFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("HyprCross-wallpaper.jpg")

// Average lightness from 0 (black) to 1, used to spot a desktop that is still fading in.
func brightness(_ image: CGImage) -> CGFloat {
    var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
    pixels.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(data: buffer.baseAddress, width: 16, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
    }
    var total = 0
    for i in stride(from: 0, to: pixels.count, by: 4) {
        total += Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])
    }
    return CGFloat(total) / CGFloat(16 * 16 * 3 * 255)
}

// The picture saved last time, or else the wallpaper file macOS reports. Neither needs a screenshot.
@MainActor
func rememberedWallpaper() -> CGImage? {
    if let source = CGImageSourceCreateWithURL(wallpaperFile as CFURL, nil),
       let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
    guard let screen = NSScreen.screens.first,
          let url = NSWorkspace.shared.desktopImageURL(for: screen),
          let picture = NSImage(contentsOf: url) else { return nil }
    return picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

func saveWallpaper(_ image: CGImage) {
    DispatchQueue.global(qos: .utility).async {
        let data = NSBitmapImageRep(cgImage: image)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        try? data?.write(to: wallpaperFile, options: .atomic)
    }
}
SWIFT_EOF

# ============================== Stage.swift ==============================
cat > "$WORK/src/Stage.swift" <<'SWIFT_EOF'
// The picture you see while sliding: a small map of the cross that a camera moves over.
import AppKit

// MARK: - The stage: a small map of the cross that a camera moves over
@MainActor
final class Stage {
    let panel: NSPanel
    let root = CALayer()
    private var cards: [Spot: CALayer] = [:]
    private var corners: [(CGPoint, CALayer)] = []
    private(set) var windowLayers: [CGWindowID: CALayer] = [:]
    private var carried: CALayer?
    private var size = CGSize.zero

    init() {
        panel = NSPanel(contentRect: NSScreen.screens.first?.visibleFrame ?? .zero,
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        panel.contentView = view
        root.backgroundColor = NSColor.black.cgColor
        root.masksToBounds = true
        root.isHidden = true
        view.layer?.addSublayer(root)
        for spot in Spot.allCases {
            let card = CALayer()
            card.masksToBounds = true
            cards[spot] = card
            root.addSublayer(card)
        }
        // Plain wallpaper in the corners, so a diagonal glide never shows a hole.
        for x in [-1.0, 1.0] {
            for y in [-1.0, 1.0] {
                let card = CALayer()
                corners.append((CGPoint(x: x, y: y), card))
                root.addSublayer(card)
            }
        }
    }

    static func quietly(_ work: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        work()
        CATransaction.commit()
    }

    // Order the (still empty) window in, ready to be revealed.
    func prepare(area: NSRect) {
        Stage.quietly {
            size = area.size
            panel.setFrame(area, display: false)
            root.frame = CGRect(origin: .zero, size: size)
            root.isHidden = true
            root.opacity = 1
        }
        panel.orderFrontRegardless()
    }

    func build(_ spot: Spot, wallpaper: CGImage?, windows: [(CGWindowID, CGRect, Bool)],
               images: [CGWindowID: CGImage], snapshot: CGImage?) {
        guard let card = cards[spot] else { return }
        Stage.quietly {
            card.sublayers?.forEach { $0.removeFromSuperlayer() }
            card.bounds = CGRect(origin: .zero, size: size)
            card.backgroundColor = NSColor(white: 0.14, alpha: 1).cgColor
            card.contents = wallpaper
            card.contentsGravity = .resizeAspectFill
            for (id, frame, exact) in windows {          // back to front
                let layer = windowLayer(frame: frame, image: images[id])
                layer.contentsGravity = exact ? .resize : .resizeAspect
                windowLayers[id] = layer
                card.addSublayer(layer)
            }
            if let snapshot = snapshot {                 // pixel-exact copy on top
                let top = CALayer()
                top.frame = card.bounds
                top.contents = snapshot
                card.addSublayer(top)
            }
            for (_, corner) in corners {
                corner.bounds = card.bounds
                corner.contents = wallpaper
                corner.contentsGravity = .resizeAspectFill
                corner.masksToBounds = true
                corner.backgroundColor = card.backgroundColor
            }
        }
    }

    // Swap in a newer wallpaper, even in the middle of a slide.
    func setWallpaper(_ image: CGImage) {
        Stage.quietly {
            for card in cards.values { card.contents = image }
            for (_, corner) in corners { corner.contents = image }
        }
    }

    private func windowLayer(frame: CGRect, image: CGImage?) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.cornerRadius = 12
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: -8)
        layer.shadowPath = CGPath(roundedRect: layer.bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        layer.contents = image
        if image == nil { layer.backgroundColor = NSColor(white: 0.22, alpha: 1).cgColor }
        return layer
    }

    func update(_ id: CGWindowID, image: CGImage) {
        Stage.quietly {
            windowLayers[id]?.contents = image
            windowLayers[id]?.backgroundColor = nil
        }
    }

    // Camera position in "screens": (0,0) is Center, (-1,0) is Left, and so on.
    func aim(_ camera: CGPoint) {
        let stepX = size.width + Feel.gap, stepY = size.height + Feel.gap
        // Whole screen pixels only, so nothing shimmers while it moves slowly.
        let scale = max(panel.backingScaleFactor, 1)
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        func place(_ card: CALayer, _ home: CGPoint) {
            card.frame = CGRect(x: snap((home.x - camera.x) * stepX), y: snap((home.y - camera.y) * stepY),
                                width: size.width, height: size.height)
        }
        Stage.quietly {
            for (spot, card) in cards { place(card, spot.home) }
            for (home, card) in corners { place(card, home) }
        }
    }

    // A window being taken along stays still while the workspaces move beneath it.
    func carry(frame: CGRect, image: CGImage?) {
        Stage.quietly {
            carried?.removeFromSuperlayer()
            let layer = windowLayer(frame: frame, image: image)
            carried = layer
            root.addSublayer(layer)
        }
    }

    func dropCarried() {
        Stage.quietly { carried?.removeFromSuperlayer() }
        carried = nil
    }

    // Glide windows to where OmniWM really put them.
    func morph(_ targets: [CGWindowID: CGRect], carried carriedTarget: CGRect?) -> Bool {
        var changed = false
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.16)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        func move(_ layer: CALayer, to frame: CGRect) {
            let old = layer.frame
            if abs(old.minX - frame.minX) + abs(old.minY - frame.minY)
                + abs(old.width - frame.width) + abs(old.height - frame.height) < 2 { return }
            layer.frame = frame
            layer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size),
                                      cornerWidth: 12, cornerHeight: 12, transform: nil)
            changed = true
        }
        for (id, frame) in targets { if let layer = windowLayers[id] { move(layer, to: frame) } }
        if let layer = carried, let frame = carriedTarget { move(layer, to: frame) }
        CATransaction.commit()
        return changed
    }

    func reveal() {
        Stage.quietly {
            root.removeAllAnimations()
            root.opacity = 1
            root.isHidden = false
        }
        CATransaction.flush()      // on screen before OmniWM starts moving windows
    }

    func stopFade() {
        Stage.quietly { root.removeAllAnimations(); root.opacity = 1 }
    }

    func fade() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 0
        animation.duration = Feel.fadeTime
        Stage.quietly {
            root.opacity = 0
            root.add(animation, forKey: "fade")
        }
    }

    // Empty the window first, so an old picture can never flash next time.
    func clear() {
        dropCarried()
        Stage.quietly {
            root.isHidden = true
            root.removeAllAnimations()
            for card in cards.values {
                card.sublayers?.forEach { $0.removeFromSuperlayer() }
                card.contents = nil
            }
            for (_, corner) in corners { corner.contents = nil }
        }
        windowLayers = [:]
        CATransaction.flush()
    }
}

// MARK: - Menu bar indicator
// Five dots in a cross. The big one is where you are; all small means a workspace outside the cross.
func crossIcon(_ active: Spot?) -> NSImage {
    let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
        NSColor.black.setFill()
        for spot in Spot.allCases {
            let home = spot.home
            let d: CGFloat = spot == active ? 7 : 3.5
            NSBezierPath(ovalIn: NSRect(x: 10 + home.x * 6.5 - d / 2, y: 10 + home.y * 6.5 - d / 2,
                                        width: d, height: d)).fill()
        }
        return true
    }
    image.isTemplate = true        // macOS colours it to suit a light or dark menu bar
    return image
}

SWIFT_EOF

# ============================== Keys.swift ==============================
cat > "$WORK/src/Keys.swift" <<'SWIFT_EOF'
// Global hot keys, opening apps and closing windows.
import AppKit
import Carbon.HIToolbox

// MARK: - Global hot keys (instant: no shell or "open" in between)
// Option (alt) + A S D W moves, with Shift it takes the window along.
let hotKeyList: [(code: Int, direction: Direction, moveWindow: Bool)] = [
    (kVK_ANSI_A, .left, false), (kVK_ANSI_S, .down, false), (kVK_ANSI_D, .right, false), (kVK_ANSI_W, .up, false),
    (kVK_ANSI_A, .left, true), (kVK_ANSI_S, .down, true), (kVK_ANSI_D, .right, true), (kVK_ANSI_W, .up, true),
]

// Option + T / F / E opens a new window. Add or change apps here.
// With no window open, the app is opened the way Spotlight does it. Otherwise "window" adds one.
let launchList: [(code: Int, app: String, bundle: String, window: String)] = [
    (kVK_ANSI_T, "Terminal", "com.apple.Terminal", "do script \"\""),
    (kVK_ANSI_F, "Finder", "com.apple.finder", "make new Finder window to home"),
    (kVK_ANSI_E, "Safari", "com.apple.Safari", "make new document"),
]
let launchBase = 100      // hot key ids from here on are launchers

func hasWindow(_ bundle: String) -> Bool {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first(where: { !$0.isTerminated }),
          let windows = axValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement]
    else { return false }
    return windows.contains { axValue($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole }
}

@MainActor
func openNewWindow(_ item: (code: Int, app: String, bundle: String, window: String)) {
    if !hasWindow(item.bundle) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundle) else { return }
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: item.bundle)   // hand over focus if we hold it
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return
    }
    let script = """
    tell application "\(item.app)"
        \(item.window)
        activate
    end tell
    """
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    try? p.run()
}

// Option + Q closes the focused window. If it is the app's only window, the app quits.
let closeID = 200

func axValue(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

// OmniWM parks windows of other workspaces off screen. Those must never be closed by accident.
func isInView(_ window: AXUIElement) -> Bool {
    guard let position = axValue(window, kAXPositionAttribute), let extent = axValue(window, kAXSizeAttribute) else { return false }
    var origin = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &origin)
    AXValueGetValue(extent as! AXValue, .cgSize, &size)
    let frame = CGRect(origin: origin, size: size)
    return NSScreen.screens.contains { screen in
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let part = frame.intersection(CGDisplayBounds(id ?? CGMainDisplayID()))
        return !part.isNull && part.width * part.height > 0.3 * frame.width * frame.height
    }
}

@MainActor private var closing = false

@MainActor
func closeFocused() async {
    if closing { return }        // pressing Q twice quickly must not close two windows
    closing = true
    defer { closing = false }
    guard let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular,
          app.localizedName != "OmniWM" else { return }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    guard let windows = axValue(element, kAXWindowsAttribute) as? [AXUIElement] else { return }
    let standard = windows.filter { axValue($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole }
    let isFinder = app.bundleIdentifier == "com.apple.finder"      // Finder always keeps running
    guard let focused = axValue(element, kAXFocusedWindowAttribute) else {
        if standard.isEmpty && !isFinder { app.terminate() }
        return
    }
    let window = focused as! AXUIElement
    guard isInView(window) else { return }
    let quit = !isFinder && standard.count == 1 && CFEqual(standard[0], window)

    // Look up what else is on this workspace, then take focus away from the app before closing.
    let here = await interactionWorkspace()
    let next = await otherWindow(on: here)
    await Controller.shared.holdFocus()

    if quit {
        app.terminate()          // a normal Quit, so unsaved work still gets a prompt
    } else if let button = axValue(window, kAXCloseButtonAttribute) {
        AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    }

    for _ in 0..<30 {
        if quit ? app.isTerminated : axValue(window, kAXRoleAttribute) == nil {
            // Closed. Give focus to a window on this workspace, if there is one.
            if let next = next, await interactionWorkspace() == here { _ = await omniwm.send(.focusWindow(next)) }
            return
        }
        await pause(20)
    }
    app.activate()               // still open, so it is probably asking you something
}

// A window on this workspace other than the focused one.
func otherWindow(on number: Int?) async -> String? {
    await managedWindows()?.first { $0.workspace == number && !$0.focused && $0.hiddenReason == nil }?.id
}

// An invisible window that only exists to hold focus. It has no title bar or close button,
// OmniWM does not manage it, and it is present on every workspace.
final class HolderWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// Returns the keys that another app already holds.
func registerHotKeys() -> [String] {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
        var key = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        let index = Int(key.id)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if index == closeID { Task { @MainActor in await closeFocused() }; return }
                if index >= launchBase { openNewWindow(launchList[index - launchBase]); return }
                let item = hotKeyList[index]
                Controller.shared.hotKey(item.direction, moveWindow: item.moveWindow)
            }
        }
        return noErr
    }, 1, &spec, nil, nil)

    var taken: [String] = []
    func register(_ code: Int, _ modifiers: Int, id: Int, label: String) {
        var ref: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(code), UInt32(modifiers), EventHotKeyID(signature: OSType(0x48595052), id: UInt32(id)),
                               GetApplicationEventTarget(), 0, &ref) != noErr { taken.append(label) }
    }
    let letters = [kVK_ANSI_A: "A", kVK_ANSI_S: "S", kVK_ANSI_D: "D", kVK_ANSI_W: "W",
                   kVK_ANSI_T: "T", kVK_ANSI_F: "F", kVK_ANSI_E: "E"]
    for (index, item) in hotKeyList.enumerated() {
        register(item.code, item.moveWindow ? optionKey | shiftKey : optionKey, id: index,
                 label: (item.moveWindow ? "⌥⇧" : "⌥") + (letters[item.code] ?? "?"))
    }
    for (index, item) in launchList.enumerated() {
        register(item.code, optionKey, id: launchBase + index, label: "⌥" + (letters[item.code] ?? "?"))
    }
    register(kVK_ANSI_Q, optionKey, id: closeID, label: "⌥Q")
    return taken
}
SWIFT_EOF

# ============================== Controller.swift ==============================
cat > "$WORK/src/Controller.swift" <<'SWIFT_EOF'
// Ties it together: input comes in, the camera moves, OmniWM switches behind it.
import AppKit
import ServiceManagement

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let shared = Controller()
    private enum Phase { case idle, preparing, active }

    private var statusItem: NSStatusItem!
    private var stage: Stage!
    private let shooter = Shooter()
    private let trackpads = Trackpads()
    private var events: OmniEvents?

    // What we know about the workspaces
    private var members: [Spot: Set<CGWindowID>] = [:]
    private var tiled: [CGWindowID: Placement] = [:]      // last real position of each window
    private var images: [CGWindowID: CGImage] = [:]
    private var wallpaper: CGImage?
    private var wallpaperTaken = Date.distantPast
    private var wallpaperLevel: CGFloat = 0
    private var takingWallpaper = false
    private var warmFrom = Date()      // launch or wake: the desktop may still be fading in
    private var warming: Bool { Date().timeIntervalSince(warmFrom) < 30 }

    // The running transition
    private var phase = Phase.idle
    private var session = 0
    private var landing = 0
    private var current: Spot = .center
    private var snapshot: (spot: Spot, image: CGImage)?     // lives for one transition only
    private var carried: (window: CGWindowID, id: String)?  // a window being taken along
    private var shown = false
    private var shownAt = 0.0
    private var link: CADisplayLink?
    private var lastTick = 0.0
    private var lastInput = 0.0
    private var switches = 0                                // real switches in this transition

    // camera = (fingers, or else anchor) + offset; the offset always springs to zero
    private var anchor = CGPoint.zero
    private var slideX = DockSpring()
    private var slideY = DockSpring()

    // Input
    private var tracker = SwipeTracker()
    private var model: SwipeModel?                          // set while fingers steer the picture
    private var flick: (translation: CGPoint, velocity: CGPoint, cancelled: Bool)?  // ended before we were ready
    private var keys: [(Direction, Bool)] = []
    private var handlingKeys = false

    // OmniWM
    private var commands: Task<Void, Never>?
    private var order = 0
    private var connected = false
    private var cameHome = false
    private var refreshing = false
    private var refreshAgain = false

    // A screenshot started as soon as a third finger lands, so the swipe begins without waiting
    private var early: (task: Task<CGImage?, Never>, time: Double)?
    private var triedEarly = false

    private var tidying = false
    private var reconnect: DispatchWorkItem?
    private var takenKeys: [String] = []

    private var area: NSRect { NSScreen.screens.first?.visibleFrame ?? .zero }

    // MARK: - Setup
    func applicationDidFinishLaunching(_ note: Notification) {
        // An app that has hung must not be able to hang HyprCross too.
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = crossIcon(nil)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        stage = Stage()
        wallpaper = rememberedWallpaper()
        wallpaperLevel = wallpaper.map { brightness($0) } ?? 0
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(woke),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        takenKeys = registerHotKeys()
        if !startScrollBlock() {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
                if startScrollBlock() {
                    timer.invalidate()
                    Task { @MainActor in Controller.shared.showWarning() }
                }
            }
        }
        trackpads.start()
        watchTrackpads()
        showWarning()

        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in Controller.shared.watchdog() }
        }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in await Controller.shared.tidy() }
        }
        // OmniWM reports every change, also ones made without HyprCross. At login it may
        // still be starting; the listener keeps trying for as long as it takes.
        events = OmniEvents { channel in
            Task { @MainActor in Controller.shared.omniChanged(channel) }
        }
        events?.start()
    }

    // MARK: - Menu bar
    private func showWarning() {
        let problem = !takenKeys.isEmpty || !AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess()
            || trackpads.count == 0
        statusItem.button?.title = problem ? "⚠︎" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func line(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        func action(_ title: String, _ selector: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            return item
        }
        line("OmniWM: " + (connected ? "connected" : "not answering (is IPC enabled?)"))
        line("Accessibility: " + (AXIsProcessTrusted() ? "allowed" : "MISSING"))
        line("Screen Recording: " + (CGPreflightScreenCaptureAccess() ? "allowed" : "MISSING"))
        line("Trackpads: \(trackpads.count)")
        if !takenKeys.isEmpty { line("Keys used elsewhere: " + takenKeys.joined(separator: " ")) }
        menu.addItem(.separator())
        let login = action("Start at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        _ = action("Reconnect Trackpad", #selector(woke))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit HyprCross", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        showWarning()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            logger.error("login item: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - OmniWM changes
    private func omniChanged(_ channel: String) {
        if phase == .idle { early = nil }
        if channel == "connected" && !cameHome {
            cameHome = true
            let previous = commands
            commands = Task { @MainActor in
                await previous?.value
                _ = await comeHome()
            }
        }
        Task { @MainActor in await self.updateIndicator() }
    }

    // Only the main screen counts: working on a second screen leaves the dots as they are.
    private func updateIndicator() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            let number = await mainWorkspace()
            connected = number != nil
            if phase == .idle { statusItem.button?.image = crossIcon(number.flatMap { spot(for: $0) }) }
        } while refreshAgain
    }

    // MARK: - Upkeep
    // The trackpad connection goes stale after sleep, so reconnect on wake.
    @objc func woke() {
        reconnect?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated { Controller.shared.resetAll() }
        }
        reconnect = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func resetAll() {
        end()
        tracker.reset()
        scrollGate.reset()
        warmFrom = Date()          // keep the last good wallpaper meanwhile
        shooter.reset()
        enableScrollBlock()
        trackpads.start()
        showWarning()
    }

    // Safety net: the overlay must never stay stuck over the screen.
    private func watchdog() {
        if phase != .idle && CACurrentMediaTime() - lastInput > 3 {
            logger.error("transition stalled, removing overlay")
            tracker.requireLift()
            shooter.reset()          // a stuck capture is the usual cause
            end()
        }
    }

    // Quiet background upkeep, so pictures exist before you ever need them.
    // It never switches workspaces.
    private func tidy() async {
        if phase != .idle || tidying { return }
        tidying = true
        defer { tidying = false }
        await updateIndicator()
        guard let windows = await managedWindows(), let number = await mainWorkspace(), phase == .idle else { return }
        members = grouped(windows)
        if let here = spot(for: number) { learn(here, onScreenWindows()) }
        let alive = Set(members.values.flatMap { $0 })
        images = images.filter { alive.contains($0.key) }
        tiled = tiled.filter { alive.contains($0.key) }
        // Once the warm-up is over take one fresh picture, then one every 10 minutes.
        let stale = wallpaperTaken < warmFrom.addingTimeInterval(30)
            || Date().timeIntervalSince(wallpaperTaken) > 600
        if !warming && stale { await refreshWallpaper() }
        for id in alive.filter({ images[$0] == nil }).prefix(4) {
            await refresh([id])
        }
    }

    private func refreshWallpaper() async {
        if takingWallpaper { return }
        takingWallpaper = true
        defer { takingWallpaper = false }
        guard let fresh = await shooter.wallpaper(area) else { return }
        let level = brightness(fresh)
        // While warming up, never trade a good picture for a black or half-faded one.
        if warming && (level < 0.02 || level < wallpaperLevel * 0.9) { return }
        wallpaper = fresh
        wallpaperLevel = level
        stage.setWallpaper(fresh)
        if !warming {
            wallpaperTaken = Date()
            saveWallpaper(fresh)
        }
    }

    // MARK: - Model
    private func grouped(_ windows: [ManagedWindow]) -> [Spot: Set<CGWindowID>] {
        var result: [Spot: Set<CGWindowID>] = [:]
        for window in windows where window.hiddenReason != "scratchpad" {
            if let n = window.workspace, let s = spot(for: n) { result[s, default: []].insert(window.windowID) }
        }
        return result
    }

    private var cgArea: CGRect {
        let top = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height)
    }

    private func isVisible(_ frame: CGRect) -> Bool {
        let part = frame.intersection(cgArea)
        return !part.isNull && part.width * part.height > 0.3 * frame.width * frame.height
    }

    private func local(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX - cgArea.minX, y: cgArea.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private func learn(_ spot: Spot, _ seen: [CGWindowID: Placement]) {
        for id in members[spot] ?? [] {
            if let p = seen[id], isVisible(p.frame) { tiled[id] = p }
        }
    }

    // Window rectangles for one card, back to front. The flag says "real position".
    private func layout(_ spot: Spot) -> [(CGWindowID, CGRect, Bool)] {
        let ids = (members[spot] ?? []).filter { $0 != carried?.window }.sorted()
        if ids.allSatisfy({ tiled[$0] != nil }) {
            return ids.sorted { tiled[$0]!.z > tiled[$1]!.z }.map { ($0, local(tiled[$0]!.frame), true) }
        }
        // Not seen since start: assume side-by-side tiles until we know better.
        let width = area.width / CGFloat(max(ids.count, 1))
        return ids.enumerated().map { i, id in
            (id, CGRect(x: CGFloat(i) * width, y: 0, width: width, height: area.height).insetBy(dx: 4, dy: 4), false)
        }
    }

    private func build(_ spot: Spot) {
        stage.build(spot, wallpaper: wallpaper, windows: layout(spot), images: images,
                    snapshot: snapshot?.spot == spot ? snapshot?.image : nil)
    }

    // Take new pictures of these windows and swap them in, even mid-slide.
    private func refresh(_ ids: [CGWindowID]) async {
        let seen = onScreenWindows()
        let tasks = ids.map { id in
            Task { @MainActor in
                if let image = await self.shooter.windowPicture(id, size: seen[id]?.frame.size) {
                    self.images[id] = image
                    self.stage.update(id, image: image)
                }
            }
        }
        for task in tasks { await task.value }
    }

    // MARK: - Focus holder
    private lazy var holder: HolderWindow = {
        let window = HolderWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.setFrameOrigin(area.origin)
        return window
    }()

    func holdFocus() async {
        holder.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<20 {
            if NSApp.isActive { return }
            await pause(10)
        }
    }

    // MARK: - Trackpad
    func touch(device: Int, fingers: [Finger], time: Double) {
        if fingers.isEmpty { triedEarly = false }
        else if fingers.count >= 3 { takeEarlyPicture() }

        for event in tracker.process(device: device, fingers: fingers, time: time) {
            switch event {
            case .tap:
                Task { @MainActor in _ = await omniwm.send(.command("raise-all-floating-windows")) }
            case .began:
                lastInput = CACurrentMediaTime()
                flick = nil
                if phase == .active { grab() }         // catch the slide that is still moving
                else if phase == .idle { startSession() }
            case .moved:
                lastInput = CACurrentMediaTime()
                steer()
            case .ended(let cancelled):
                lastInput = CACurrentMediaTime()
                if phase == .active {
                    release(velocity: tracker.velocity(), translation: tracker.translation, cancelled: cancelled)
                } else if phase == .preparing {
                    flick = (tracker.translation, tracker.velocity(), cancelled)
                }
            }
        }
    }

    // Freeze the picture exactly where it is and hand it to the fingers.
    private func grab() {
        landing += 1
        stage.stopFade()
        let here = camera()
        anchor = here
        slideX = DockSpring()
        slideY = DockSpring()
        model = SwipeModel(camera: here)
    }

    private func steer() {
        guard var m = model else { return }
        let before = camera()
        let axis = m.horizontal
        m.update(translation: tracker.translation)
        model = m
        // The direction was just chosen: ease from where we are to where the fingers say.
        if m.horizontal != axis {
            let after = m.position(translation: tracker.translation)
            slideX = DockSpring(from: before.x - after.x)
            slideY = DockSpring(from: before.y - after.y)
        }
    }

    private func camera() -> CGPoint {
        let base = model?.position(translation: tracker.translation) ?? anchor
        return CGPoint(x: base.x + slideX.value, y: base.y + slideY.value)
    }

    private func release(velocity: CGPoint, translation: CGPoint, cancelled: Bool) {
        guard let m = model else { return }
        let at = m.position(translation: translation)
        let position = CGPoint(x: at.x + slideX.value, y: at.y + slideY.value)
        let target = m.destination(translation: translation, fingerVelocity: velocity,
                                   cancelled: cancelled, heading: current)
        model = nil
        var speed = m.speed(fingerVelocity: velocity)
        // Past the end of the cross there is nothing to be thrown into.
        if let h = m.horizontal {
            let offset = h ? position.x - target.home.x : position.y - target.home.y
            let outward: Direction = h ? (offset > 0 ? .right : .left) : (offset > 0 ? .up : .down)
            if speed * offset > 0 && target.neighbor(outward) == nil { speed = 0 }
        }
        let throwSpeed = m.horizontal == nil ? .zero
            : (m.horizontal == true ? CGPoint(x: speed, y: 0) : CGPoint(x: 0, y: speed))
        if target != current {
            dropCarried()
            travel(to: target, from: position, speed: throwSpeed, window: nil)
        } else {
            retarget(current, from: position, speed: throwSpeed)
            scheduleLanding()
        }
    }

    // MARK: - Keyboard
    func hotKey(_ direction: Direction, moveWindow: Bool) {
        if tracker.tracking { return }          // fingers are on the trackpad
        lastInput = CACurrentMediaTime()
        if keys.count < 4 { keys.append((direction, moveWindow)) }
        if phase == .idle { startSession() } else { drainKeys() }
    }

    private func drainKeys() {
        guard phase == .active, !handlingKeys, !keys.isEmpty else { return }
        handlingKeys = true
        let id = session
        Task { @MainActor in
            while id == self.session && !self.keys.isEmpty {
                let (direction, moveWindow) = self.keys.removeFirst()
                await self.handle(direction, moveWindow)
            }
            if id == self.session { self.handlingKeys = false }
        }
    }

    private func handle(_ direction: Direction, _ moveWindow: Bool) async {
        landing += 1
        stage.stopFade()
        guard let target = current.neighbor(direction) else {   // dead end: do nothing
            scheduleLanding()
            return
        }
        if !moveWindow {
            dropCarried()
        } else if carried == nil {
            let id = session
            await commands?.value
            let windows = await managedWindows()
            guard id == session else { return }
            if let focused = windows?.first(where: { $0.focused }),
               members[current]?.contains(focused.windowID) == true {
                await refresh(Array(members[current] ?? []))
                guard id == session else { return }
                learn(current, onScreenWindows())
                carried = (focused.windowID, focused.id)
                if let p = tiled[focused.windowID] {
                    stage.carry(frame: local(p.frame), image: images[focused.windowID])
                }
                if snapshot?.spot == current { snapshot = nil }
                build(current)
                stage.aim(camera())
            }
        }
        var window: String?
        if moveWindow, let taken = carried {
            window = taken.id
            members[current]?.remove(taken.window)
            members[target, default: []].insert(taken.window)
            if snapshot?.spot == current || snapshot?.spot == target { snapshot = nil }
            build(current)
            build(target)
        }
        travel(to: target, from: camera(), speed: CGPoint(x: slideX.velocity, y: slideY.velocity), window: window)
    }

    private func dropCarried() {
        guard carried != nil else { return }
        carried = nil
        stage.dropCarried()
        build(current)
        stage.aim(camera())
    }

    // MARK: - Transition
    private func takeEarlyPicture() {
        guard phase == .idle, !tracker.tracking, !triedEarly, CGPreflightScreenCaptureAccess() else { return }
        triedEarly = true
        let box = area
        early = (Task { @MainActor in await self.shooter.screenPicture(box) }, CACurrentMediaTime())
    }

    private func picture(_ box: NSRect) async -> CGImage? {
        let ready = early
        early = nil
        // Only a picture from this very gesture: anything older may show something else.
        if let ready = ready, CACurrentMediaTime() - ready.time < 0.15, let image = await ready.task.value {
            return image
        }
        return await shooter.screenPicture(box)
    }

    private func startSession() {
        guard phase == .idle, !NSScreen.screens.isEmpty else { return }
        phase = .preparing
        session += 1
        switches = 0
        let id = session
        let box = area
        lastInput = CACurrentMediaTime()
        Task { @MainActor in
            await self.commands?.value
            // Outside the cross: this key press or swipe only brings you (and the windows) home.
            if await comeHome() {
                if id == self.session {
                    self.tracker.requireLift()
                    self.end()
                }
                return
            }
            async let number = mainWorkspace()
            async let list = managedWindows()
            async let shot = self.picture(box)
            let (n, windows, image) = await (number, list, shot)
            guard id == self.session else { return }
            guard let here = n.flatMap({ spot(for: $0) }), let windows = windows else {
                self.tracker.requireLift()       // OmniWM is not answering: do nothing
                self.end()
                return
            }
            guard let image = image else {
                await self.switchWithoutPicture(from: here, windows: windows)
                if id == self.session { self.end() }
                return
            }
            self.begin(here, windows, image)
        }
    }

    // No picture (permission missing, capture failed): still switch, just without the slide.
    private func switchWithoutPicture(from start: Spot, windows: [ManagedWindow]) async {
        var here = start
        let focused = windows.first { $0.focused }?.id
        for (direction, moveWindow) in keys {
            guard let target = here.neighbor(direction) else { continue }
            if moveWindow, let window = focused { _ = await carryOut(.move(window: window, to: target)) }
            else { _ = await carryOut(.switchTo(target)) }
            here = target
        }
        if let f = flick {
            var m = SwipeModel(camera: here.home)
            m.update(translation: f.translation)
            let target = m.destination(translation: f.translation, fingerVelocity: f.velocity,
                                       cancelled: f.cancelled, heading: here)
            if target != here { _ = await carryOut(.switchTo(target)) }
        }
        tracker.requireLift()
    }

    private func begin(_ here: Spot, _ windows: [ManagedWindow], _ shot: CGImage) {
        members = grouped(windows)
        current = here
        snapshot = (here, shot)
        learn(here, onScreenWindows())
        stage.prepare(area: area)
        for spot in Spot.allCases { build(spot) }
        anchor = here.home
        slideX = DockSpring()
        slideY = DockSpring()
        stage.aim(anchor)
        phase = .active

        lastTick = 0
        link = NSScreen.screens.first?.displayLink(target: self, selector: #selector(tick(_:)))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link?.add(to: .main, forMode: .common)

        // Freshen the other workspaces while the slide is already under way.
        let others = members.filter { $0.key != here }.values.flatMap { $0 }
        Task { @MainActor in await self.refresh(others) }
        Task { @MainActor in await self.refreshWallpaper() }

        if tracker.tracking {
            model = SwipeModel(camera: here.home)
            steer()                                     // eases toward the fingers, no jump
        } else if let f = flick {                       // a quick flick that already ended
            var m = SwipeModel(camera: here.home)
            m.update(translation: f.translation)
            model = m
            release(velocity: f.velocity, translation: f.translation, cancelled: f.cancelled)
        } else if keys.isEmpty {
            scheduleLanding()
        }
        flick = nil
        drainKeys()
    }

    private func retarget(_ spot: Spot, from position: CGPoint, speed: CGPoint) {
        anchor = spot.home
        slideX = DockSpring(from: position.x - anchor.x, velocity: speed.x)
        slideY = DockSpring(from: position.y - anchor.y, velocity: speed.y)
    }

    private func show() {
        if shown { stage.stopFade(); return }
        shown = true
        shownAt = CACurrentMediaTime()
        stage.reveal()
    }

    // Start the real switch right away, hidden behind the stage.
    private func travel(to target: Spot, from position: CGPoint, speed: CGPoint, window: String?) {
        stage.aim(position)
        show()
        retarget(target, from: position, speed: speed)
        current = target
        switches += 1
        statusItem.button?.image = crossIcon(target)      // no need to wait for OmniWM
        if let window = window { run(.move(window: window, to: target)) }
        else { run(.switchTo(target)) }
        scheduleLanding()
    }

    private func run(_ action: CrossAction) {
        early = nil
        order += 1
        let mine = order
        let previous = commands
        let visibleSince = shownAt
        commands = Task { @MainActor in
            await previous?.value
            let wait = 0.035 - (CACurrentMediaTime() - visibleSince)   // two frames to appear
            if wait > 0 { await pause(UInt64(wait * 1000)) }
            // A newer command makes a plain switch pointless. Moving a window is never skipped.
            if case .switchTo = action, mine != self.order { return }
            if await carryOut(action) == false && mine == self.order {
                // OmniWM refused (Overview open, disabled...): show the real screen again.
                self.tracker.requireLift()
                self.end()
                await self.updateIndicator()
            }
        }
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard phase == .active else { return }
        let now = sender.targetTimestamp
        let dt = CGFloat(lastTick == 0 ? sender.duration : min(now - lastTick, 0.05))
        lastTick = now
        slideX.step(dt)
        slideY.step(dt)
        let position = camera()
        if !shown && (abs(position.x - anchor.x) > 0.001 || abs(position.y - anchor.y) > 0.001) { show() }
        stage.aim(position)
    }

    private var atRest: Bool { slideX.atRest && slideY.atRest }

    // Wait until OmniWM has really put the windows in place.
    private func settled(_ spot: Spot) async -> [CGWindowID: Placement] {
        let mine = members[spot] ?? []
        let others = members.filter { $0.key != spot }.values.flatMap { $0 }
        var last: [CGWindowID: CGRect] = [:]
        var steady = 0
        var seen = onScreenWindows()
        for _ in 0..<40 {
            seen = onScreenWindows()
            var now: [CGWindowID: CGRect] = [:]
            for id in mine { if let p = seen[id] { now[id] = p.frame } }
            let arrived = now.values.allSatisfy { self.isVisible($0) }
                && others.allSatisfy { id in seen[id].map { !self.isVisible($0.frame) } ?? true }
            if arrived && now == last {
                steady += 1
                if steady >= 3 { break }
            } else {
                steady = 0
            }
            last = now
            await pause(16)
        }
        return seen
    }

    // Once the slide rests and the real screen is ready, dissolve into it.
    private func scheduleLanding() {
        landing += 1
        let id = landing
        Task { @MainActor in
            if self.shown {
                await self.commands?.value
                guard id == self.landing else { return }
                let spot = self.current
                var seen = await self.settled(spot)
                guard id == self.landing else { return }
                // After quick moves, a late focus change from a workspace you passed can pull OmniWM
                // back to it. Check while the screen is still covered, and switch again if needed.
                // A single switch cannot be overtaken that way, so it lands without the extra wait.
                for _ in 0..<3 {
                    if self.switches > 1 { await pause(150) }
                    let number = await mainWorkspace()
                    guard id == self.landing else { return }
                    if number == nil || number == workspaceNumber[spot] { break }
                    _ = await carryOut(.switchTo(spot))
                    seen = await self.settled(spot)
                    guard id == self.landing else { return }
                }
                self.learn(spot, seen)
                if self.snapshot?.spot != spot {
                    var targets: [CGWindowID: CGRect] = [:]
                    for window in self.members[spot] ?? [] {
                        if let p = seen[window], self.isVisible(p.frame) { targets[window] = self.local(p.frame) }
                    }
                    let taken = self.carried.flatMap { targets[$0.window] }
                    if self.stage.morph(targets, carried: taken) { await pause(170) }
                }
                while !self.atRest {
                    await pause(8)
                    guard id == self.landing else { return }
                }
                guard id == self.landing else { return }
                self.stage.fade()
                await pause(UInt64(Feel.fadeTime * 1000) + 15)
            }
            guard id == self.landing, !self.tracker.tracking, self.keys.isEmpty else { return }
            self.end()
        }
    }

    private func end() {
        session += 1
        landing += 1
        let ended = session
        phase = .idle
        link?.invalidate()
        link = nil
        stage.clear()
        shown = false
        snapshot = nil
        carried = nil
        model = nil
        flick = nil
        early = nil
        keys = []
        handlingKeys = false
        // Give the empty frame a moment to reach the screen before leaving.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                if Controller.shared.session == ended { Controller.shared.stage.panel.orderOut(nil) }
            }
        }
    }
}
SWIFT_EOF

# ============================== main.swift ==============================
cat > "$WORK/src/main.swift" <<'SWIFT_EOF'
import AppKit

// Two copies would draw two overlays and fight over the keys.
if NSRunningApplication.runningApplications(withBundleIdentifier: "local.hyprcross")
    .contains(where: { $0.processIdentifier != getpid() }) { exit(0) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.delegate = Controller.shared
    app.setActivationPolicy(.accessory)
    app.run()
}
SWIFT_EOF

sed -e "s|__OMNIWMCTL__|$OMNI|g" \
  -e "s|__WS_CENTER__|$WS_CENTER|g" -e "s|__WS_LEFT__|$WS_LEFT|g" -e "s|__WS_RIGHT__|$WS_RIGHT|g" \
  -e "s|__WS_UP__|$WS_UP|g" -e "s|__WS_DOWN__|$WS_DOWN|g" "$WORK/src/Desktop.swift" > "$WORK/Desktop.filled"
mv "$WORK/Desktop.filled" "$WORK/src/Desktop.swift"

# Compile first: if this fails, your current version keeps running untouched.
echo "Compiling..."
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" "$WORK"/src/*.swift -o "$WORK/HyprCross"

OLD_APP="$HOME/Applications/CrossSwipe.app"      # the tool's former name
stop_app() {
  killall CrossSwipe 2>/dev/null || true         # two copies would fight over the keys
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x CrossSwipe >/dev/null || break; sleep 0.3; done
  killall HyprCross 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x HyprCross >/dev/null || break; sleep 0.3; done
}
stop_app
# Version 3.x could leave its "subscribe" helper running after it was stopped.
pkill -f "omniwmctl subscribe active-workspace --reconnect --format ndjson" 2>/dev/null || true

mkdir -p "$APP/Contents/MacOS"
OLD_ID=$(codesign -d -r- "$APP" 2>/dev/null || true)
rm -f "$WORK/HyprCross.previous"
[ -f "$APP/Contents/MacOS/HyprCross" ] && cp "$APP/Contents/MacOS/HyprCross" "$WORK/HyprCross.previous"
cp "$WORK/HyprCross" "$APP/Contents/MacOS/HyprCross"
rm -rf "$SRC/src"
cp -R "$WORK/src" "$SRC/src"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.hyprcross</string>
  <key>CFBundleName</key><string>HyprCross</string>
  <key>CFBundleExecutable</key><string>HyprCross</string>
  <key>CFBundleShortVersionString</key><string>4.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>HyprCross opens new Terminal, Finder and Safari windows.</string>
</dict></plist>
EOF

# A fixed local signature lets macOS remember permissions across rebuilds.
SIGNER="HyprCross Local Signing"
make_identity() {
  local t rc=0
  t=$(mktemp -d)
  cat > "$t/cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGNER
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CFG
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$t/cfg" \
      -keyout "$t/key.pem" -out "$t/cert.pem" 2>/dev/null &&
  /usr/bin/openssl pkcs12 -export -inkey "$t/key.pem" -in "$t/cert.pem" -name "$SIGNER" \
      -passout pass:hyprcross -out "$t/id.p12" &&
  security import "$t/id.p12" -P hyprcross -T /usr/bin/codesign >/dev/null || rc=1
  rm -rf "$t"
  return $rc
}
if [[ "$(security find-identity -p codesigning)" != *"$SIGNER"* ]]; then
  make_identity || echo "Could not create a signing certificate; using a temporary signature."
fi

if ! codesign --force --sign "$SIGNER" "$APP" 2>/dev/null; then
  codesign --force --sign - "$APP"
fi
NEW_ID=$(codesign -d -r- "$APP" 2>/dev/null || true)
RESET=1
if [ -n "$OLD_ID" ] && [ "$OLD_ID" = "$NEW_ID" ]; then RESET=0; fi
# Clear old permission entries only when macOS would see a different app.
if [ "$RESET" = 1 ]; then tccutil reset All local.hyprcross >/dev/null 2>&1 || true; fi

# Nothing in OmniWM's own config is touched. HyprCross registers Option + A S D W itself
# (and Option + Shift + A S D W to take the window along); free those keys in OmniWM if bound.
open "$APP"
sleep 3
if ! pgrep -x HyprCross >/dev/null; then
  echo "The new version did not stay running."
  if [ -f "$WORK/HyprCross.previous" ]; then
    cp "$WORK/HyprCross.previous" "$APP/Contents/MacOS/HyprCross"
    codesign --force --sign "$SIGNER" "$APP" 2>/dev/null || codesign --force --sign - "$APP"
    open "$APP"
    echo "Put the previous version back."
  elif [ -d "$OLD_APP" ]; then
    open "$OLD_APP"
    echo "Started the old CrossSwipe again."
  fi
  exit 1
fi
echo "Built and started $APP"
# HyprCross is running, so the app under the old name can go.
if [ -d "$OLD_APP" ]; then
  tccutil reset All local.crossswipe >/dev/null 2>&1 || true
  rm -rf "$OLD_APP"
  rm -f "$HOME/Library/Caches/CrossSwipe-wallpaper.jpg"
  echo "Removed the old CrossSwipe app. Turn on Start at Login again from the HyprCross menu."
fi
if [ "$RESET" = 1 ]; then echo "Now grant the permissions again (Accessibility and Screen Recording)."; else echo "Permissions were kept."; fi
