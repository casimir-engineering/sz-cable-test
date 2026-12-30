import Foundation
import IOKit

// Reading the ports, and decoding what a cable's chip says about itself.

struct Port: Identifiable {
    var id: Int
    var connected = false
    var active: [String] = []
    var chip: [UInt32]?                    // what the chip in the plug answered (SOP')
    var farChip: [UInt32]?                 // the second chip some active cables have (SOP'')
    var system: [(String, String)] = []    // everything else macOS stores about the cable
    var charging: String?
    var link: Double?                      // Thunderbolt / USB4 connection speed now, Gb/s
    var top: Double?                       // fastest connection this port can make
    var domain = ""
    var peer: String?
    var peerName: String?
}

struct Cable: Identifiable {
    var ports: [Port]
    var id: String { ports.map { "\($0.id)" }.joined(separator: "-") }
    var loop: Bool { ports.count == 2 }
    var link: Double? { ports[0].link }
    var reader: Port { ports.first { $0.chip != nil } ?? ports[0] }
    var spec: Spec? { reader.chip.flatMap(decode) }
    var title: String { loop ? "Cable between port \(ports[0].id) and port \(ports[1].id)" : "Cable in port \(ports[0].id)" }
    var now: String {
        if let l = link { return "Thunderbolt / USB4 at \(Int(l)) Gb/s" + (loop ? "" : " to \(ports[0].peerName ?? "a device")") }
        let names = ["USB3": "USB 3", "USB2": "USB 2.0", "DisplayPort": "Display"]
        let a = ports[0].active.compactMap { names[$0] }
        return a.isEmpty ? (ports[0].charging == nil ? "No data connection" : "Power only") : a.joined(separator: ", ")
    }
}

@discardableResult func shell(_ path: String, _ args: [String]) -> (Int32, String) {
    let t = Process(), o = Pipe()
    t.executableURL = URL(fileURLWithPath: path); t.arguments = args
    t.standardInput = FileHandle.nullDevice; t.standardOutput = o; t.standardError = FileHandle.nullDevice
    do { try t.run() } catch { return (-1, "") }
    let d = o.fileHandleForReading.readDataToEndOfFile(); t.waitUntilExit()
    return (t.terminationStatus, String(decoding: d, as: UTF8.self))
}

private func services(_ match: CFDictionary?) -> [[String: Any]] {
    var it: io_iterator_t = 0
    guard let match, IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(it) }
    var r: [[String: Any]] = []
    while case let s = IOIteratorNext(it), s != 0 {
        var p: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(s, &p, kCFAllocatorDefault, 0) == KERN_SUCCESS, let d = p?.takeRetainedValue() as? [String: Any] { r.append(d) }
        IOObjectRelease(s)
    }
    return r
}

private func text(_ v: Any) -> String {
    if let d = v as? Data { return d.isEmpty ? "Blank" : d.map { String(format: "%02X", $0) }.joined(separator: " ") }
    if let a = v as? [Any] { return a.isEmpty ? "Blank" : a.map(text).joined(separator: ", ") }
    if let s = v as? String { return s.isEmpty ? "Blank" : s }
    if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "Yes" : "No") : n.stringValue }
    if let d = v as? [String: Any] { return d.isEmpty ? "Blank" : d.keys.sorted().map { "\($0): \(text(d[$0]!))" }.joined(separator: ", ") }
    return "\(v)"
}

func readPorts() -> [Port] {
    var ps: [Int: Port] = [:]
    func usbC(_ d: [String: Any]) -> Int? { d["ParentPortType"] as? Int == 2 ? d["ParentPortNumber"] as? Int : nil }
    for d in services(IOServiceNameMatching("Port-USB-C")) {
        guard let n = d["PortNumber"] as? Int else { continue }
        ps[n] = Port(id: n, connected: d["ConnectionActive"] as? Bool ?? false, active: d["TransportsActive"] as? [String] ?? [])
        for k in d.keys.sorted() where k.contains("Cable") || k == "PlugOrientation" { ps[n]!.system.append(("Port: \(k)", text(d[k]!))) }
    }
    for (name, far) in [("SOP'", false), ("SOP''", true)] {
        for d in services(IOServiceNameMatching(name)) {
            guard let n = usbC(d), ps[n] != nil else { continue }
            var all = d; let meta = d["Metadata"] as? [String: Any] ?? [:]; all["Metadata"] = nil
            if let v = meta["VDOs"] as? [Data] {
                let words = v.map { $0.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
                if far { ps[n]!.farChip = words } else { ps[n]!.chip = words }
            }
            for (k, v) in meta where k != "VDOs" { all[k] = v }
            let where_ = far ? "Second chip" : "Chip"
            // Where the port sits in macOS is not about the cable.
            for k in all.keys.sorted() where !k.hasPrefix("Parent") && !k.hasPrefix("IO") { ps[n]!.system.append(("\(where_): \(k)", text(all[k]!))) }
        }
    }
    for d in services(IOServiceNameMatching("CIO")) {
        guard let n = usbC(d), ps[n] != nil else { continue }
        for k in ["CableSpeed", "CableGeneration", "Generation", "LinkTrainingMode", "AsymmetricModeSupported", "LegacyAdapter"] {
            if let v = d[k] { ps[n]!.system.append(("Connection: \(k)", text(v))) }
        }
    }
    for d in services(IOServiceMatching("IOPortFeaturePowerSource")) {
        if let n = usbC(d), let w = d["WinningPowerSourceOption"] as? [String: Any], let mw = w["Max Power (mW)"] as? Int, let mv = w["Voltage (mV)"] as? Int, mw > 0 {
            ps[n]?.charging = "\(mw / 1000) W at \(mv / 1000) V"
        }
    }
    let json = shell("/usr/sbin/system_profiler", ["-json", "SPThunderboltDataType"]).1
    if let j = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
        for b in j["SPThunderboltDataType"] as? [[String: Any]] ?? [] {
            guard let r = b["receptacle_1_tag"] as? [String: Any], let n = Int(r["receptacle_id_key"] as? String ?? "") else { continue }
            let speed = r["current_speed_key"] as? String ?? "", key = "portMax\(n)"
            // The port's own maximum is only shown while the port is empty, so it is remembered.
            if speed.hasPrefix("Up to "), let g = Double(speed.dropFirst(6).split(separator: " ").first ?? "") { UserDefaults.standard.set(g, forKey: key) }
            let most = UserDefaults.standard.double(forKey: key); ps[n]?.top = most > 0 ? most : nil
            ps[n]?.domain = b["domain_uuid_key"] as? String ?? ""
            if let i = (b["_items"] as? [[String: Any]])?.first {
                ps[n]?.peer = i["domain_uuid_key"] as? String
                ps[n]?.peerName = (i["device_name_key"] ?? i["_name"]) as? String
                ps[n]?.link = Double(speed.split(separator: " ").first ?? "")
            }
        }
    }
    return ps.values.sorted { $0.id < $1.id }
}

func cables(_ ports: [Port]) -> [Cable] {
    var out: [Cable] = [], used = Set<Int>()
    for p in ports where p.connected && !used.contains(p.id) {
        used.insert(p.id)
        if let d = p.peer, !d.isEmpty, let q = ports.first(where: { $0.domain == d && $0.id != p.id }) { used.insert(q.id); out.append(Cable(ports: [p, q])) }
        else { out.append(Cable(ports: [p])) }
    }
    return out.sorted { $0.loop && !$1.loop }
}

// MARK: what the chip says (USB Power Delivery "Discover Identity" answer: up to seven 32-bit blocks)

struct Field { var group: String, name: String, value: String, raw: String, blank = false }
struct Spec { var speed = "Unknown speed", power = "", gbps = 0.0, type = "", length = "", maker = "", certificate = "", fields: [Field] = [] }

func decode(_ v: [UInt32]) -> Spec? {
    guard !v.isEmpty else { return nil }
    var s = Spec(), group = "", word: UInt32 = 0
    func b(_ x: UInt32, _ hi: Int, _ lo: Int) -> Int { Int(x >> UInt32(lo)) & ((1 << (hi - lo + 1)) - 1) }
    func block(_ i: Int, _ name: String) -> Bool {
        group = "Block \(i + 1): \(name)"; word = i < v.count ? v[i] : 0
        if i < v.count { s.fields.append(Field(group: group, name: "Whole block", value: word == 0 ? "Blank" : "Filled in", raw: String(format: "0x%08X", word), blank: word == 0)); return true }
        s.fields.append(Field(group: group, name: "Whole block", value: "Not sent by this cable", raw: "none", blank: true)); return false
    }
    func add(_ name: String, _ hi: Int, _ lo: Int, _ value: (Int) -> String) {
        let x = b(word, hi, lo)
        s.fields.append(Field(group: group, name: name, value: value(x), raw: (hi == lo ? "bit \(hi)" : "bits \(hi)–\(lo)") + " = \(x)"))
    }
    func number(_ name: String, _ hi: Int, _ lo: Int, _ value: (Int) -> String) {
        let x = b(word, hi, lo)
        s.fields.append(Field(group: group, name: name, value: x == 0 ? "Blank" : value(x), raw: "bits \(hi)–\(lo) = " + String(format: "0x%0*X", (hi - lo + 4) / 4, x), blank: x == 0))
    }
    func reserved(_ hi: Int, _ lo: Int) {
        let x = b(word, hi, lo)
        s.fields.append(Field(group: group, name: "Reserved", value: x == 0 ? "Blank" : "Filled in, meaning unknown", raw: (hi == lo ? "bit \(hi)" : "bits \(hi)–\(lo)") + " = \(x)", blank: x == 0))
    }
    let yes = { (x: Int) in x == 1 ? "Yes" : "No" }, no = { (x: Int) in x == 0 ? "Yes" : "No" }
    func pick(_ a: [String]) -> (Int) -> String { { $0 < a.count ? a[$0] : "Unknown code" } }

    let type = b(v[0], 29, 27), active = type == 4, known = type == 3 || type == 4, vid = b(v[0], 15, 0)
    let makers = [0x05AC: "Apple", 0x050D: "Belkin", 0x291A: "Anker", 0x04E8: "Samsung", 0x8087: "Intel"]
    let maker = { (x: Int) in x == 0xFFFF ? "No maker number" : (makers[x].map { $0 + ", " } ?? "") + String(format: "USB maker number %04X", x) }
    s.maker = vid == 0 ? "Left blank" : maker(vid)
    s.type = type == 3 ? "Passive (plain copper)" : active ? "Active (electronics in the cable)" : type == 6 ? "USB device powered by the cable" : "Unknown"

    _ = block(0, "identity")
    add("Acts as a USB host", 31, 31, yes); add("Acts as a USB device", 30, 30, yes)
    add("Product type", 29, 27) { _ in s.type }
    add("Has extra modes, such as Thunderbolt 3", 26, 26, yes)
    reserved(25, 23)
    add("Connector", 22, 21, pick(["Not stated", "Reserved code", "Socket", "Plug"]))
    reserved(20, 16); number("Maker", 15, 0, maker)
    if block(1, "certification") { number("USB certification number", 31, 0) { "\($0)" } }
    s.certificate = v.count > 1 && v[1] != 0 ? "\(v[1])" : "Left blank"
    if block(2, "product") { number("Model number", 31, 16) { String(format: "%04X", $0) }; number("Product version", 15, 0) { String(format: "%04X", $0) } }

    guard known else {
        for i in 3..<max(7, v.count) { _ = block(i, "not recognised") }
        s.power = "Not stated"; s.length = "Not stated"; return s
    }
    let speeds: [(String, String, Double)] = [("480 Mb/s", "USB 2.0 only", 0.48), ("5 Gb/s", "USB 3.2 Gen 1, 5 Gb/s per lane", 5),
        ("20 Gb/s", "USB4 Gen 2 and USB 3.2 Gen 2, 10 Gb/s per lane", 20), ("40 Gb/s", "USB4 Gen 3 (Thunderbolt 4 class)", 40), ("80 Gb/s", "USB4 Gen 4 (Thunderbolt 5 class)", 80)]
    if block(3, "cable") {
        let c = v[3], k = b(c, 2, 0), volts = [20, 30, 40, 50][b(c, 10, 9)], amps = [0, 3, 5, 0][b(c, 6, 5)], epr = b(c, 17, 17) == 1
        if k < speeds.count { s.speed = speeds[k].0; s.gbps = speeds[k].2 }
        s.power = active && b(c, 4, 4) == 0 ? "No power" : amps == 0 ? "Not stated" : "\(amps == 5 && epr && volts == 50 ? 240 : amps * 20) W"
        let length = { (l: Int) in l == 0 || l > 10 ? "Not stated" : l < 8 ? "About \(l) m or less" : active ? "About \((l - 7) * 100) m" : "More than 7 m" }
        s.length = length(b(c, 16, 13))
        add("Hardware version", 31, 28) { "\($0)" }; add("Firmware version", 27, 24) { "\($0)" }; add("Format version of this block", 23, 21) { "\($0)" }
        reserved(20, 20)
        add("Plug", 19, 18, pick(["USB-A", "USB-B", "USB-C", "Built into a device"]))
        add("Extended power (up to 240 W)", 17, 17, yes)
        add("Length, from signal delay", 16, 13, length)
        add("Chip power", 12, 11, active ? pick(["Reserved code", "Reserved code", "One end needs power", "Both ends need power"]) : pick(["Only while it is read", "All the time", "Reserved code", "Reserved code"]))
        add("Maximum voltage", 10, 9) { "\([20, 30, 40, 50][$0]) V" }
        if active { add("Side channel (SBU)", 8, 8, no); add("Side channel type", 7, 7, pick(["Passive", "Active"])) } else { reserved(8, 7) }
        add("Current", 6, 5, pick(["Not stated", "3 A", "5 A", "Reserved code"]))
        if active { add("Carries charging power", 4, 4, yes); add("Second chip at the far end", 3, 3, yes) } else { reserved(4, 3) }
        add("Data speed", 2, 0) { $0 < speeds.count ? speeds[$0].1 : "Unknown code" }
    }
    if !active { group = "Block 5: active cable"; s.fields.append(Field(group: group, name: "Whole block", value: v.count > 4 ? "Filled in, meaning unknown" : "Only active cables send this", raw: v.count > 4 ? String(format: "0x%08X", v[4]) : "none", blank: v.count <= 4)) }
    else if block(4, "active cable") {
        let degrees = { (x: Int) in "\(x) °C" }
        number("Maximum working temperature", 31, 24, degrees); number("Shuts down at", 23, 16, degrees); reserved(15, 15)
        add("Power use when idle", 14, 12, pick(["More than 10 mW", "5 to 10 mW", "1 to 5 mW", "0.5 to 1 mW", "0.2 to 0.5 mW", "50 to 200 µW", "Less than 50 µW"]))
        add("Wakes from idle", 11, 11, pick(["Directly", "In two steps"])); add("Signal path", 10, 10, pick(["Copper", "Optical"])); add("Signal booster", 9, 9, pick(["Redriver", "Retimer"]))
        add("USB4", 8, 8, no); add("USB 2.0 hub steps used", 7, 6) { "\($0)" }; add("USB 2.0", 5, 5, no); add("USB 3.2", 4, 4, no)
        add("Lanes", 3, 3, pick(["One", "Two"])); add("Electrically isolated", 2, 2, yes); add("Uneven speed mode (120 Gb/s one way)", 1, 1, yes); add("USB speed generation", 0, 0, pick(["Gen 1", "Gen 2 or higher"]))
    }
    for i in 5..<max(7, v.count) { _ = block(i, i < 7 ? "spare" : "extra") }
    return s
}

let notShown = "macOS doesn't share these, so they may still hold data: the list of extra modes, the maker's own text, and the live temperature and status of active cables."

/// Everything known about a cable, for the "every field" list and for --json.
func allFields(_ c: Cable) -> [Field] {
    let p = c.reader
    var f = c.spec?.fields ?? [Field(group: "Chip", name: "Answer", value: "No chip, or macOS has not read it", raw: "none", blank: true)]
    if let far = p.farChip, let s = decode(far) { f += s.fields.map { var x = $0; x.group = "Second chip, " + x.group.lowercased(); return x } }
    else { f.append(Field(group: "Second chip", name: "Answer", value: "None reported", raw: "none", blank: true)) }
    f += p.system.map { Field(group: "Stored by macOS", name: $0.0, value: $0.1, raw: $0.1, blank: $0.1 == "Blank") }
    return f
}
