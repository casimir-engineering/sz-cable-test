import SwiftUI

@MainActor final class Model: ObservableObject {
    @Published var ports: [Port] = []
    @Published var tests: [String: Test] = [:]
    @Published var loaded = false
    private var current: SpeedTest?
    var busy: Bool { tests.values.contains { $0.running } }
    init() {
        // Closing the app stops a test; the helper's cleanup still puts the ports back.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        Task {
            while true {
                let p = await Task.detached { readPorts() }.value
                ports = p; loaded = true
                let live = Set(cables(p).filter { $0.loop }.map { $0.id })
                for (k, t) in tests where !live.contains(k) && !t.running { tests[k] = nil }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
    func stop() { current?.stop() }
    func start(_ c: Cable) {
        guard !busy, c.loop, c.link != nil else { return }
        let id = c.id
        tests[id] = Test(running: true, phase: "Getting the ports ready")
        let t = SpeedTest(c, askPassword: true) { new in Task { @MainActor in if self.tests[id]?.running == true { self.tests[id] = new } } }
        current = t
        Task { let end = await Task.detached(priority: .userInitiated) { t.run() }.value; tests[id] = end }
    }
}

struct Row: View {
    var a: String, b: String
    var body: some View { HStack(alignment: .firstTextBaseline) { Text(a).foregroundStyle(.secondary); Spacer(minLength: 16); Text(b).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(.callout) }
}
struct Big: View {
    var v: String, l: String
    var body: some View { VStack(alignment: .leading, spacing: 2) { Text(v).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit(); Text(l).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading) }
}
struct Banner: View {
    var v: Verdict
    var look: (String, Color) {
        let green = Color(red: 0.10, green: 0.50, blue: 0.24), orange = Color(red: 0.72, green: 0.40, blue: 0), red = Color(red: 0.74, green: 0.14, blue: 0.14), grey = Color(red: 0.33, green: 0.37, blue: 0.43)
        switch v.kind {
        case .good: return ("checkmark.seal.fill", green)
        case .bad: return ("xmark.octagon.fill", red)
        case .slower, .unreliable, .dropped: return ("exclamationmark.triangle.fill", orange)
        case .unclear: return ("questionmark.circle.fill", orange)
        case .testing: return ("hourglass.circle.fill", grey)
        case .untested: return ("questionmark.circle.fill", grey)
        }
    }
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: look.0).font(.system(size: 46, weight: .semibold))
            VStack(alignment: .leading, spacing: 3) { Text(v.title).font(.system(size: 25, weight: .bold, design: .rounded)); Text(v.text).font(.callout).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }.foregroundStyle(.white).padding(16).frame(maxWidth: .infinity).background(look.1).accessibilityElement(children: .combine)
    }
}

struct Card: View {
    var c: Cable
    @ObservedObject var m: Model
    @AppStorage("showFields") private var showFields = false
    var body: some View {
        let s = c.spec, t = m.tests[c.id]
        VStack(spacing: 0) {
            Banner(v: verdict(c, t))
            VStack(alignment: .leading, spacing: 14) {
                Text(c.title).font(.headline)
                if let s {
                    HStack { Big(v: s.speed, l: "Advertised speed"); Big(v: s.power, l: "Advertised power, not tested") }
                    VStack(spacing: 7) { Row(a: "Type", b: s.type); Row(a: "Length", b: s.length); Row(a: "Maker", b: s.maker); Row(a: "USB certification", b: s.certificate) }
                } else {
                    Text("Either this cable has no chip describing it, or the Mac has not read it. Basic cables without a chip carry up to 60 W.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 7) { Row(a: "Connected now", b: c.now); if !c.loop, let w = c.ports[0].charging { Row(a: "Charging offer", b: w) } }
                if !c.loop, let l = c.link, let s, s.gbps > l { Text("The cable advertises more than this connection uses. The device at the other end may be the limit.").font(.caption).foregroundStyle(.secondary) }
                if c.loop { Divider(); test(t) }
                Divider()
                DisclosureGroup(isExpanded: $showFields) { fields } label: { Text("Every field the cable can report").font(.subheadline.weight(.semibold)).contentShape(Rectangle()).onTapGesture { showFields.toggle() } }
            }.padding(18)
        }.background(.background.secondary).clipShape(RoundedRectangle(cornerRadius: 12))
    }
    @ViewBuilder var fields: some View {
        let all = allFields(c), groups = all.reduce(into: [String]()) { if $0.last != $1.group { $0.append($1.group) } }
        VStack(alignment: .leading, spacing: 5) {
            ForEach(groups, id: \.self) { g in
                Text(g).font(.callout.weight(.semibold)).padding(.top, 10)
                ForEach(Array(all.filter { $0.group == g }.enumerated()), id: \.offset) { _, f in
                    HStack(alignment: .firstTextBaseline) {
                        Text(f.name).foregroundStyle(.secondary); Spacer(minLength: 12)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(f.value).foregroundStyle(f.blank ? .tertiary : .primary).multilineTextAlignment(.trailing)
                            if f.raw != f.value { Text(f.raw).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary) }
                        }.textSelection(.enabled)
                    }.font(.callout)
                }
            }
            Text(notShown).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
        }
    }
    @ViewBuilder func test(_ t: Test?) -> some View {
        let p = c.ports.map { $0.id }
        HStack {
            Text("Speed test").font(.subheadline.weight(.semibold)); Spacer()
            if t?.running == true { Button("Stop") { m.stop() } }
            else { Button(t?.finished == true ? "Test again" : "Start test") { m.start(c) }.keyboardShortcut(.defaultAction).disabled(m.busy || c.link == nil) }
        }
        if let t {
            if t.running {
                ProgressView(value: min(Double(t.step), 36), total: 36)
                HStack { Text(t.phase); Spacer(); if let l = t.live { Text(String(format: "%.1f Gb/s", l)).monospacedDigit() } }.font(.callout).foregroundStyle(.secondary)
            }
            if let e = t.error { Label(e, systemImage: "exclamationmark.triangle").font(.callout) }
            if t.ab != nil {
                Text("Best speed with nothing lost").font(.callout).foregroundStyle(.secondary)
                HStack { ForEach([("Port \(p[0]) → \(p[1])", t.ab), ("Port \(p[1]) → \(p[0])", t.ba), ("Both at once, each way", t.both)], id: \.0) { Big(v: $0.1.map { $0 > 0 ? String(format: "%.0f Gb/s", $0) : "None" } ?? "–", l: $0.0) } }
            }
            if t.finished {
                Text("Each speed was held for 5 seconds without losing anything. Some of the connection's speed is always used up by overhead, so a lower number here is normal.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Row(a: "Data compared", b: String(format: "%.1f GB, %@", t.compared ?? 0, t.damaged == 0 ? "no errors" : "\(t.damaged) damaged blocks"))
                Divider()
                Text("What can lower the result").font(.subheadline.weight(.semibold))
                VStack(spacing: 7) {
                    ForEach(factors(c, t), id: \.name) { f in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: f.ok ? "checkmark" : "exclamationmark.triangle.fill").foregroundStyle(f.ok ? .green : .orange).frame(width: 16)
                            Text(f.name).foregroundStyle(.secondary); Spacer(minLength: 16)
                            Text(f.text).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        }.font(.callout)
                    }
                }
            }
            if !t.running && !t.noRights { Label("When you're done, unplug one end. Your Mac's network settings for these ports then go back to normal by themselves, even if you close this app.", systemImage: "cable.connector").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        } else { Text("Sends data from one port to the other, in both directions. Takes 1 to 2 minutes.").font(.callout).foregroundStyle(.secondary) }
    }
}

struct Root: View {
    @StateObject var m = Model()
    var body: some View {
        let cs = cables(m.ports)
        ScrollView {
            VStack(spacing: 14) {
                ForEach(cs) { Card(c: $0, m: m) }
                if m.loaded && cs.isEmpty { ContentUnavailableView("No cable connected", systemImage: "cable.connector", description: Text("Plug a USB-C cable into this Mac. To test its speed, plug in both ends.")).padding(.top, 120) }
            }.padding(18)
        }.frame(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 800)
    }
}
struct CableTestApp: App {
    var body: some Scene { Window("SZ Cable Test", id: "main") { Root() }.defaultSize(width: 520, height: 800).commands { CommandGroup(replacing: .newItem) {} } }
}
