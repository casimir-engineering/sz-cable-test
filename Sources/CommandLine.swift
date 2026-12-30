import Foundation

let help = """
SZ Cable Test: what a USB-C cable says it can do, and what it really does.

  sz-cable-test list [--all] [--json]         ports and cables (--all: every field the cable can report)
  sz-cable-test test [--ports 2,3] [--json]   speed test of a cable with both ends in this Mac, 1 to 2 minutes
  sz-cable-test help | version

--json prints one JSON object on standard output, always with every field. The test's progress goes to
standard error; --quiet turns it off. Ctrl-C stops a test safely.

The test needs administrator rights and never asks for a password: run it with sudo. After a test, unplug one
end; the ports' network settings then go back to normal by themselves.

Exit status of test: 0 good cable, 1 a problem with the cable, 2 wrong command, 3 can't tell (the Mac was the
limit), 4 no cable with both ends in this Mac, 5 no administrator rights, 6 the test did not finish.
list: 0 cables found, 4 none.
"""

private func json(_ v: [String: Any]) -> String {
    String(decoding: (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
}
private func round2(_ x: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.2f", x)) }
private func dict(_ c: Cable) -> [String: Any] {
    let s = c.spec
    var d: [String: Any] = ["ports": c.ports.map { $0.id }, "bothEndsInThisMac": c.loop, "connectedNow": c.now, "notSharedByMacOS": notShown,
        "fields": allFields(c).map { ["group": $0.group, "name": $0.name, "value": $0.value, "raw": $0.raw, "blank": $0.blank] as [String: Any] }]
    if let l = c.link { d["connectionGbps"] = round2(l) }
    if !c.loop, let w = c.ports[0].charging { d["chargingOffer"] = w }
    if let s { d["advertised"] = ["speed": s.speed, "gbps": round2(s.gbps), "power": s.power, "type": s.type, "length": s.length, "maker": s.maker, "certification": s.certificate] }
    return d
}

func commandLine(_ args: [String]) -> Int32 {
    func fail(_ s: String, _ code: Int32) -> Int32 { FileHandle.standardError.write(Data((s + "\n").utf8)); return code }
    var flags = Set<String>(), wanted: [Int]?, i = 1
    let command = args[0]
    if ["help", "--help", "-h"].contains(command) || args.contains("--help") { print(help); return 0 }
    if ["version", "--version"].contains(command) { print(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"); return 0 }
    let allowed = command == "list" ? ["--all", "--json"] : command == "test" ? ["--json", "--quiet", "--ports"] : []
    guard !allowed.isEmpty else { return fail("Unknown command “\(command)”. Try: sz-cable-test help", 2) }
    while i < args.count {
        guard allowed.contains(args[i]) else { return fail("Unknown option “\(args[i])”. Try: sz-cable-test help", 2) }
        if args[i] == "--ports" {
            let n = i + 1 < args.count ? args[i + 1].split(separator: ",").compactMap { Int($0) } : []
            guard n.count == 2 else { return fail("--ports needs two port numbers, such as --ports 2,3", 2) }
            wanted = n.sorted(); i += 1
        } else { flags.insert(args[i]) }
        i += 1
    }
    let ports = readPorts(), found = cables(ports)

    if command == "list" {
        if flags.contains("--json") {
            print(json(["cables": found.map(dict), "ports": ports.map { p -> [String: Any] in
                var d: [String: Any] = ["port": p.id, "connected": p.connected, "carrying": p.active]
                if let t = p.top { d["fastestGbps"] = round2(t) }
                return d
            }]))
        } else {
            if found.isEmpty { print("No cable connected.") }
            for c in found {
                print(c.title)
                func line(_ a: String, _ b: String) { print("  " + a.padding(toLength: max(a.count, 20), withPad: " ", startingAt: 0) + "  " + b) }
                if let s = c.spec { line("Advertised speed", s.speed); line("Advertised power", s.power); line("Type", s.type); line("Length", s.length); line("Maker", s.maker); line("USB certification", s.certificate) }
                else { line("Chip", "none, or macOS has not read it") }
                line("Connected now", c.now); if !c.loop, let w = c.ports[0].charging { line("Charging offer", w) }
                if flags.contains("--all") {
                    var group = ""
                    for f in allFields(c) { if f.group != group { group = f.group; print("  \(group)") }; print("    " + f.name.padding(toLength: max(f.name.count, 40), withPad: " ", startingAt: 0) + "  \(f.value)" + (f.raw == f.value ? "" : "  [\(f.raw)]")) }
                    print("  " + notShown)
                }
            }
        }
        return found.isEmpty ? 4 : 0
    }

    let loops = found.filter { $0.loop && $0.link != nil && (wanted == nil || $0.ports.map { $0.id }.sorted() == wanted!) }
    guard let c = loops.first else { return fail("No cable to test. Plug both ends of one Thunderbolt or USB4 cable into this Mac" + (wanted == nil ? "." : ", in ports \(wanted!.map(String.init).joined(separator: " and "))."), 4) }
    guard loops.count == 1 else { return fail("More than one cable has both ends in this Mac. Choose one with --ports.", 2) }
    let quiet = flags.contains("--quiet")
    nonisolated(unsafe) var last = ""
    let test = SpeedTest(c, askPassword: false) { t in
        let s = t.phase + (t.live.map { String(format: ": %.1f Gb/s", $0) } ?? "")
        if !quiet, t.running, s != last { last = s; FileHandle.standardError.write(Data((s + "\n").utf8)) }
    }
    signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
    let signals = [SIGINT, SIGTERM].map { n in let s = DispatchSource.makeSignalSource(signal: n, queue: .global()); s.setEventHandler { test.stop() }; s.resume(); return s }
    let t = test.run(); withExtendedLifetime(signals) {}
    let v = verdict(c, t)
    var code: Int32 = 6
    if t.noRights { code = 5 } else if t.finished || t.dropped { code = v.kind == .good ? 0 : v.kind == .unclear ? 3 : 1 }
    if flags.contains("--json") {
        var d: [String: Any] = ["cable": dict(c), "exitStatus": Int(code), "verdict": v.kind.rawValue, "summary": code < 5 ? "\(v.title). \(v.text)" : t.error ?? ""]
        if let e = t.error { d["error"] = e }
        if t.finished {
            let p = c.ports.map { $0.id }
            d["heldWithNothingLostGbps"] = ["port\(p[0])ToPort\(p[1])": round2(t.ab ?? 0), "port\(p[1])ToPort\(p[0])": round2(t.ba ?? 0), "bothAtOnceEachWay": round2(t.both ?? 0)]
            d["dataCheck"] = ["comparedGB": round2(t.compared ?? 0), "damagedBlocks": t.damaged]
            d["factors"] = factors(c, t).map { ["name": $0.name, "ok": $0.ok, "text": $0.text] as [String: Any] }
            d["otherAppsProcessorShare"] = round2(t.load); if !t.app.isEmpty { d["busiestOtherApp"] = t.app }
        }
        print(json(d))
    } else if code >= 5 { return fail(t.error ?? "The test did not finish.", code) }
    else {
        print("\(v.title). \(v.text)")
        if t.finished {
            let p = c.ports.map { $0.id }
            print(String(format: "Best speed with nothing lost, held for 5 seconds:\n  port %d to %d: %.0f Gb/s\n  port %d to %d: %.0f Gb/s\n  both at once: %.0f Gb/s each way", p[0], p[1], t.ab ?? 0, p[1], p[0], t.ba ?? 0, t.both ?? 0))
            print(String(format: "Data compared: %.1f GB, %@", t.compared ?? 0, t.damaged == 0 ? "no errors" : "\(t.damaged) damaged blocks"))
            for f in factors(c, t) { print("  \(f.ok ? "ok" : "!!")  \(f.name): \(f.text)") }
            print("When you're done, unplug one end. The ports' network settings then go back to normal by themselves.")
        }
    }
    return code
}
