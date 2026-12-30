import Foundation
import IOKit.ps

// Runs the speed test and judges the cable. Shared by the window and the command line.

struct Test {
    var running = false, phase = "", live: Double?, step = 0
    var ab: Double?, ba: Double?, both: Double?            // held for 5 s with nothing lost, Gb/s
    var compared: Double?, damaged = 0
    var error: String?, noRights = false, dropped = false
    var cores = 0.0, of = 1, app = "", slow = 0, late = 0, heat = 0, lowPower = false, battery = false
    var load: Double { cores / Double(max(of, 1)) }
    // Up to about 30 % made no measurable difference; 80 % did.
    var busy: Bool { load >= 0.4 }
    var macLimited: Bool { slow > 0 || busy || late > 0 || heat > 1 || lowPower }
    var finished: Bool { !running && error == nil && compared != nil }
}

struct Verdict {
    enum Kind: String { case untested, testing, good, slower, unreliable, bad, dropped, unclear }
    var kind: Kind, title: String, text: String
}

func verdict(_ c: Cable, _ t: Test?) -> Verdict {
    let s = c.spec, says = s.map { "It advertises \($0.speed)." } ?? "It doesn't say what speed it supports."
    guard c.loop, let link = c.link else { return Verdict(kind: .untested, title: "Not tested", text: says + " To check that, plug both ends into this Mac.") }
    guard let t, t.running || t.dropped || t.finished else { return Verdict(kind: .untested, title: "Not tested yet", text: says + " Start the test to check it.") }
    if t.running { return Verdict(kind: .testing, title: "Testing…", text: "Leave both ends plugged in.") }
    let l = "\(Int(link)) Gb/s", claim = s?.gbps ?? link, portMax = c.ports.compactMap { $0.top }.min() ?? .infinity
    if t.damaged > 0 { return Verdict(kind: .bad, title: "Bad cable", text: "Some data arrived damaged. Test once more, and stop using it if this happens again.") }
    if t.dropped { return Verdict(kind: .dropped, title: "Connection dropped", text: "The cable lost its connection during the test. If nobody touched it, don't rely on it.") }
    if min(t.ab ?? 0, t.ba ?? 0) < link * 0.6 {
        return t.macLimited ? Verdict(kind: .unclear, title: "Can't tell yet", text: "The Mac was the limit, not the cable. See what slowed it down below, then test again.")
            : Verdict(kind: .unreliable, title: "Not reliable at \(l)", text: "Data was lost at speeds it should handle. Test again, and try another cable if this repeats.")
    }
    if claim > link && portMax > link { return Verdict(kind: .slower, title: "Works, but only at \(l)", text: "It advertises \(s!.speed) but connected slower. Unplug it, push both ends in firmly and test again.") }
    return Verdict(kind: .good, title: "Good cable for \(l)", text: (claim > link ? "It advertises \(s!.speed), but this Mac's ports stop at \(l)." : "It connects at full speed, and all test data arrived intact.") + " This covers data, not charging power.")
}

struct Factor { var ok: Bool, name: String, text: String }
func factors(_ c: Cable, _ t: Test) -> [Factor] {
    let link = c.link ?? 0, s = c.spec, app = t.app.contains("Virtualization") ? "a virtual machine" : t.app
    let cpu = "\(Int((t.load * 100).rounded()))% of the processor" + (!t.busy ? "" : (app.isEmpty ? "" : ", most of all \(app)") + (t.slow > 0 ? ". This lowered the result." : ". This may have lowered the result."))
    return [Factor(ok: (s?.gbps ?? 0) <= link, name: "Connection speed", text: "\(Int(link)) Gb/s" + (s.map { ", advertised \($0.speed)" } ?? "")),
            Factor(ok: !t.busy, name: "Other apps", text: cpu),
            Factor(ok: t.slow == 0, name: "Sending", text: t.slow == 0 ? "The Mac kept up" : "The Mac couldn't always send fast enough"),
            Factor(ok: t.late == 0, name: "Receiving", text: t.late == 0 ? "The Mac kept up" : "The Mac read \(t.late) blocks late"),
            Factor(ok: t.heat < 2, name: "Temperature", text: ["Normal", "Slightly warm", "Hot. This may have lowered the result.", "Very hot. This may have lowered the result."][min(t.heat, 3)]),
            Factor(ok: !t.battery && !t.lowPower, name: "Power", text: t.lowPower ? "Low Power Mode is on. This may have lowered the result." : t.battery ? "On battery. This may have lowered the result." : "Plugged in, Low Power Mode off")]
}

final class SpeedTest: @unchecked Sendable {
    private let lock = NSLock()
    private var conn: Int32 = -1, stopped = false, t = Test(running: true, phase: "Getting the ports ready")
    private let cable: Cable, askPassword: Bool, update: @Sendable (Test) -> Void
    init(_ c: Cable, askPassword: Bool, update: @escaping @Sendable (Test) -> Void) { cable = c; self.askPassword = askPassword; self.update = update }

    /// Closing the connection is the stop signal: the helper ends, and its cleanup process puts the ports back.
    func stop() { lock.withLock { stopped = true; if conn >= 0 { shutdown(conn, SHUT_RDWR) } } }
    private func change(_ f: (inout Test) -> Void) { let n = lock.withLock { f(&t); return t }; update(n) }

    /// Blocks until the test ends.
    func run() -> Test {
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Speed test")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let watch = Thread { [weak self] in while let self, self.lock.withLock({ self.t.running }) { self.look(); Thread.sleep(forTimeInterval: 1.5) } }
        watch.start()
        let problem = talk()
        change { t in
            t.running = false; t.live = nil
            if t.dropped { t.error = "The connection dropped during the test." }
            else if stopped { t.error = "Test stopped." }
            else if t.error == nil && t.compared == nil { t.error = problem ?? "The test ended early." }
        }
        return lock.withLock { t }
    }

    private func look() {
        let i = ProcessInfo.processInfo
        let src = IOPSCopyPowerSourcesInfo().takeRetainedValue(), battery = IOPSGetProvidingPowerSourceType(src).takeUnretainedValue() as String == kIOPMBatteryPowerKey
        let same = cables(readPorts()).contains { $0.id == cable.id && $0.loop && $0.link == cable.link }
        var lost = false
        change { t in
            guard t.running else { return }
            t.heat = max(t.heat, i.thermalState.rawValue); t.lowPower = t.lowPower || i.isLowPowerModeEnabled; t.battery = t.battery || battery
            if !same && t.compared == nil { t.dropped = true; lost = true }
        }
        if lost { stop() }
    }

    private func talk() -> String? {
        // A private folder that only this user can open, for the socket the helper reports on.
        var base = [CChar](repeating: 0, count: 1024); confstr(_CS_DARWIN_USER_TEMP_DIR, &base, 1024)
        var dir = Array((String(cString: base) + "sz-cable-XXXXXX").utf8CString)
        guard mkdtemp(&dir) != nil else { return "No temporary folder." }
        let folder = String(cString: dir), path = folder + "/s"
        defer { unlink(path); rmdir(folder) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(listener) }
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: a.sun_path) else { return "The temporary folder's name is too long." }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8) }
        guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0, listen(listener, 1) == 0 else { return "The test could not start." }

        let hw = shell("/usr/sbin/networksetup", ["-listallhardwareports"]).1.components(separatedBy: "\n")
        func device(_ p: Int) -> String? { hw.firstIndex(of: "Hardware Port: Thunderbolt \(p)").flatMap { $0 + 1 < hw.count ? String(hw[$0 + 1].dropFirst(8)) : nil } }
        guard let link = cable.link, cable.loop, let from = device(cable.ports[0].id), let to = device(cable.ports[1].id) else { return "macOS doesn't list network devices for these two ports." }
        let exe = Bundle.main.executableURL!.resolvingSymlinksInPath()
        let command = [exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/cable-helper").path, from, to, "\(link)", path]

        let p = Process(); p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let free = geteuid() == 0 || SpeedTest.passwordless()
        if geteuid() == 0 { p.executableURL = URL(fileURLWithPath: command[0]); p.arguments = Array(command.dropFirst()) }
        else if free { p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo"); p.arguments = ["-n"] + command }
        else if askPassword { p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", SpeedTest.passwordScript(command)] }
        else { change { $0.noRights = true }; return "The speed test needs administrator rights. Run it with sudo." }
        do { try p.run() } catch { return "The test could not start." }

        var fd: Int32 = -1
        while fd < 0 {
            var w = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            if poll(&w, 1, 200) > 0 { fd = accept(listener, nil, nil) }
            else if !p.isRunning { if !free { change { $0.noRights = true } }; return free ? "The test could not start." : "The test needs an administrator's permission." }
            if lock.withLock({ stopped }) { if fd >= 0 { close(fd) } else if p.isRunning { p.terminate() }; return nil }
        }
        lock.withLock { conn = fd }
        var buf = Data(), chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &chunk, chunk.count); if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            while let e = buf.firstIndex(of: 10) { let line = buf[buf.startIndex..<e]; buf = Data(buf[(e + 1)...]); if let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { change { apply(j, &$0) } } }
        }
        lock.withLock { conn = -1 }; close(fd)
        return nil
    }

    static func passwordless() -> Bool { shell("/usr/bin/sudo", ["-n", "/usr/bin/true"]).0 == 0 }
    /// The command as AppleScript: quoted for the shell first, then for AppleScript, so any app path is safe.
    static func passwordScript(_ command: [String]) -> String {
        let shell = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let quoted = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(quoted)\" with prompt \"SZ Cable Test needs your permission to send test data straight from one port to the other.\" with administrator privileges"
    }

    private func apply(_ j: [String: Any], _ t: inout Test) {
        let p = cable.ports.map { $0.id }, r = j["recv"] as? Double ?? 0, phase = j["phase"] as? String ?? ""
        let names = ["ab": "Port \(p[0]) to port \(p[1])", "ba": "Port \(p[1]) to port \(p[0])", "both": "Both directions at once", "check": "Checking that the data arrives intact"]
        if let n = names[phase] { t.phase = n }
        switch j["t"] as? String {
        case "point": t.live = r; t.step += 1
        case "try": t.live = r; t.step += 3; t.phase += ", holding the best speed"
        case "held": if phase == "ab" { t.ab = r }; if phase == "ba" { t.ba = r }; if phase == "both" { t.both = r }
        case "phase": if phase != "prepare" { t.live = nil }
        case "check": t.damaged = j["bad"] as? Int ?? 0; t.compared = j["gb"] as? Double ?? 0
        case "cpu": t.cores = j["cores"] as? Double ?? 0; t.of = j["of"] as? Int ?? 1; t.app = j["top"] as? String ?? ""
        case "mac": t.slow = j["slow"] as? Int ?? 0; t.late = j["late"] as? Int ?? 0
        case "error": t.error = j["text"] as? String
        default: break
        }
    }
}
