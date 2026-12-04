// Neptune Control: one menu-bar app for Windows games on Obelisk's Linux engine (Voile) with our Neptune build.
//
//   - Frame-rate box: Neptune's swapchain writes %USERPROFILE%\neptune-fps.txt twice a second when the game's prefix
//     sets NPT_FPS_STATS=1 or NPT_FRAMEGEN=1 (frames rendered and shown, frame time, 1% low, frame generation, DLSS's
//     sizes). The newest such file from HellForge's and Obelisk's prefixes shows in a box over every Space and full-
//     screen window: size, opacity, lines, a graph, dragging or a corner.
//   - Performance: render scale (DLSS's render size as a share of the output, written to neptune-settings.txt in each
//     prefix's user folder, where our NGX core reads it whenever the game asks for its DLSS render size); and per game,
//     frame generation and Neptune's stutter profiler, each a few values in that prefix's user.reg [Environment]. Those
//     change only while no game runs (Wine rewrites the file when it exits), backed up first, from the next start.
//   - Install: what is installed, and HellForge's install.sh (bundled) in Terminal: install or update, DLSS, uninstall.
//     LocalExtras.swift can add rows of its own there; the published one adds none.
import AppKit
import Carbon.HIToolbox
import ServiceManagement

// MARK: - Stats file

struct Stats {
    var rendered = 0.0, shown = 0.0, frametime = 0.0, low1 = 0.0, framegen = false, render = "", output = ""
    init?(_ text: String) {
        var v: [String: String] = [:]
        for pair in text.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { v[String(kv[0])] = String(kv[1]) }
        }
        guard let r = v["rendered"].flatMap(Double.init), let s = v["shown"].flatMap(Double.init) else { return nil }
        rendered = r; shown = s
        frametime = v["frametime"].flatMap(Double.init) ?? (r > 0 ? 1000 / r : 0)
        low1 = v["low1"].flatMap(Double.init) ?? 0
        framegen = v["framegen"] == "1"
        render = (v["render"] ?? "").replacingOccurrences(of: "x", with: "×")
        output = (v["output"] ?? "").replacingOccurrences(of: "x", with: "×")
    }
}

// MARK: - Places

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
let obeliskRoot = support.appendingPathComponent("com.zagrios.obelisk")
let hellforgeRoot = support.appendingPathComponent("HellForge")

func contains(_ url: URL, _ marker: String) -> Bool {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
    return data.range(of: Data(marker.utf8)) != nil
}

// MARK: - Prefixes: where games keep their files

struct Prefix {
    let name: String
    let root: URL                          // folder holding user.reg and drive_c
    let log: URL?                          // where the game's Wine output (and Neptune's lines) goes
    var userReg: URL { root.appendingPathComponent("user.reg") }
    var userFolders: [URL] {
        let users = root.appendingPathComponent("drive_c/users")
        return ((try? fm.contentsOfDirectory(atPath: users.path)) ?? [])
            .filter { $0 != "Public" }.map { users.appendingPathComponent($0) }
    }
    var core: URL { root.appendingPathComponent("drive_c/windows/system32/nvngx.dll") }

    // The DLSS core in system32: ours (with or without the render-scale setting), another, or none.
    var coreState: String {
        guard fm.fileExists(atPath: core.path) else { return "no DLSS core" }
        if contains(core, "neptune-settings.txt") { return "DLSS core with render scale" }
        if contains(core, "NptNgx") { return "DLSS core (update it for render scale)" }
        return "another DLSS core"
    }

    static func all() -> [Prefix] {
        var list: [Prefix] = []
        let hf = hellforgeRoot.appendingPathComponent("prefix/pfx")
        if fm.fileExists(atPath: hf.appendingPathComponent("user.reg").path) {
            let docs = Prefix(name: "", root: hf, log: nil).userFolders
                .map { $0.appendingPathComponent("Documents/HellForge/logs/wrapper-macos.log") }
            list.append(Prefix(name: "HellForge (offline)", root: hf, log: docs.first { fm.fileExists(atPath: $0.path) }))
        }
        let prefixes = obeliskRoot.appendingPathComponent("Prefixes")
        // Only Linux-engine prefixes (steam-<id>-windows-linux) run Neptune.
        for game in ((try? fm.contentsOfDirectory(atPath: prefixes.path)) ?? []).sorted() where game.hasSuffix("-linux") {
            let root = prefixes.appendingPathComponent("\(game)/prefix")
            guard fm.fileExists(atPath: root.appendingPathComponent("user.reg").path) else { continue }
            let parts = game.split(separator: "-")
            let log = parts.count > 1 && parts[0] == "steam"
                ? home.appendingPathComponent("Library/Logs/Obelisk/Steam/wine-\(parts[1]).log") : nil
            let name = game.hasPrefix("steam-553850") ? "HELLDIVERS 2 (Obelisk)" : "\(game) (Obelisk)"
            list.append(Prefix(name: name, root: root, log: log))
        }
        return list
    }
}

// MARK: - user.reg [Environment] switches

struct EnvSwitch {
    let key: String, title: String, values: [String]
    static let framegen = EnvSwitch(key: "framegen", title: "Frame generation", values: ["\"NPT_FRAMEGEN\"=\"1\""])
    // A STUTTER line in the game's log for every frame gap over 40 ms, with where the time went.
    static let profiler = EnvSwitch(key: "profiler", title: "Stutter profiler",
                                    values: ["\"NPT_DEBUG\"=\"profile\"", "\"NPT_STUTTER_MS\"=\"40\"",
                                             "\"NPT_PROFILE_PERIOD_MS\"=\"5000\""])
}

enum Registry {
    static func isOn(_ p: Prefix, _ sw: EnvSwitch) -> Bool {
        guard let text = read(p) else { return false }
        let env = section(text)
        return sw.values.allSatisfy(env.contains)
    }

    static func read(_ p: Prefix) -> String? {
        (try? Data(contentsOf: p.userReg)).flatMap { String(data: $0, encoding: .isoLatin1) }
    }

    // Lines of the [Environment] section.
    static func section(_ text: String) -> [String] {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("[Environment]") }) else { return [] }
        let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix("[") }) ?? lines.count
        return Array(lines[start..<end])
    }

    // Adds or removes the values inside [Environment], right after its header; Wine reads the lines in any order.
    static func set(_ p: Prefix, _ sw: EnvSwitch, on: Bool) throws {
        guard let data = try? Data(contentsOf: p.userReg), let text = String(data: data, encoding: .isoLatin1) else {
            throw Failure("Cannot read \(p.userReg.path)")
        }
        var lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("[Environment]") }) else {
            throw Failure("\(p.name): no [Environment] section yet. Start the game once first.")
        }
        let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix("[") }) ?? lines.count
        var body = Array(lines[start..<end]).filter { !sw.values.contains($0) }
        if on { body.insert(contentsOf: sw.values, at: body.count > 1 && body[1].hasPrefix("#time=") ? 2 : 1) }
        lines.replaceSubrange(start..<end, with: body)
        let backup = p.userReg.appendingPathExtension("neptune-control.bak")
        try? fm.removeItem(at: backup)
        try fm.copyItem(at: p.userReg, to: backup)
        guard let out = lines.joined(separator: "\n").data(using: .isoLatin1) else { throw Failure("Cannot encode user.reg") }
        try out.write(to: p.userReg, options: .atomic)
        guard isOn(p, sw) == on else { throw Failure("\(p.name): user.reg did not read back; backup at \(backup.path)") }
    }
}

struct Failure: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

func gameRunning() -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    task.arguments = ["-x", "fexdarwin-run"]
    task.standardOutput = FileHandle.nullDevice
    try? task.run()
    task.waitUntilExit()
    return task.terminationStatus == 0
}

func alert(_ title: String, _ text: String) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    a.runModal()
}

// Runs a command in a new Terminal window, which stays open until a key is pressed, so its questions and output show.
func runInTerminal(_ title: String, _ args: [String]) {
    let dir = fm.temporaryDirectory.appendingPathComponent("neptune-control", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent(UUID().uuidString + ".command")
    func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    let script = """
        #!/bin/zsh
        rm -f -- "$0"
        clear
        print -r -- \(q("==> " + title))
        \(args.map(q).joined(separator: " "))
        print
        read -sk1 '?Done. Press any key to close this window.'

        """
    do {
        try Data(script.utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    } catch { alert("Could not open Terminal", "\(error)"); return }
    NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                            configuration: NSWorkspace.OpenConfiguration())
}

// MARK: - What is installed

enum Installed {
    static var runtime: String {
        let d3d12 = obeliskRoot.appendingPathComponent("Voile/current/linux/windows/d3d12.dll")
        guard fm.fileExists(atPath: d3d12.path) else { return "Obelisk's own (no Voile/current): install below" }
        if contains(d3d12, "NptFrameGen") { return "Neptune with DLSS bridge and frame generation" }
        if contains(d3d12, "NptNgx") { return "Neptune with DLSS bridge, no frame generation: update below" }
        return "another Neptune build: install below"
    }

    static var hellforge: String {
        let users = hellforgeRoot.appendingPathComponent("prefix/pfx/drive_c/users")
        let found = ((try? fm.contentsOfDirectory(atPath: users.path)) ?? []).contains {
            fm.fileExists(atPath: users.appendingPathComponent("\($0)/Documents/HellForge/app/app-build.json").path)
        }
        guard found else { return "not installed" }
        let core = hellforgeRoot.appendingPathComponent("prefix/pfx/drive_c/windows/system32/nvngx.dll")
        if contains(core, "neptune-settings.txt") { return "installed, with DLSS (render scale too)" }
        return contains(core, "NptNgx") ? "installed, with DLSS: Install DLSS again for render scale"
                                        : "installed, DLSS not installed"
    }

    static var installer: URL? { Bundle.main.url(forResource: "install", withExtension: "sh", subdirectory: "installer") }
}

// The newest profiled session in a game's log: how many frames took over the threshold, and how much of that time
// Neptune spent waiting on the render server (the rest is the game and its x86 emulation).
struct StutterReport {
    var count = 0, worst = 0, total = 0.0, driver = 0.0
    init?(_ log: URL?) {
        guard let log, let data = try? Data(contentsOf: log), let text = String(data: data, encoding: .isoLatin1),
              text.contains("STUTTER dt_ms=") else { return nil }
        for line in text.split(separator: "\n") where line.contains("STUTTER dt_ms=") {
            guard let dt = Self.number(line, after: "STUTTER dt_ms=") else { continue }
            count += 1
            worst = max(worst, Int(dt))
            total += dt
            driver += dt * (Self.number(line, after: "(driver=") ?? 0) / 100
        }
        guard count > 0 else { return nil }
    }
    static func number(_ line: Substring, after key: String) -> Double? {
        guard let r = line.range(of: key) else { return nil }
        return Double(line[r.upperBound...].prefix { $0.isNumber || $0 == "." })
    }
    var summary: String {
        String(format: "%d slow frames (worst %d ms); %.0f%% of their time was Neptune waiting on the render server",
               count, worst, total > 0 ? driver * 100 / total : 0)
    }
}

// MARK: - Local extras

// Rows a local build adds to the Install tab: localExtras() comes from LocalExtras.swift (none) or the file that
// build.sh compiles in its place.
struct ExtraAction {
    let title: String
    let command: [String]            // run in Terminal
    let needsGameClosed: Bool
}

struct ExtraRow {
    let name: String
    let state: () -> String
    let actions: [ExtraAction]
    let note: String
}

// MARK: - Glitch watch

// For problems that come and go (lag, rubber-banding, a connection warning): while a game runs, ping the router and
// the internet five times a second into ~/Library/Logs/Neptune Control; a hotkey marks "it happened now". When the
// game quits, each mark gets a verdict from the 15 seconds before it: the Wi-Fi link, the internet connection, a
// frame stall in the game's log (wsd's "frame held" lines), or nothing on this Mac (the host or the game's servers).
final class GlitchWatch {
    static let dir = home.appendingPathComponent("Library/Logs/Neptune Control", isDirectory: true)
    static var reports: URL { dir.appendingPathComponent("glitch-reports.txt") }
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "glitchWatch") }
        set { UserDefaults.standard.set(newValue, forKey: "glitchWatch") }
    }
    private var pings: [(String, Process, URL)] = []
    private var marks: [Date] = []
    private(set) var lastReport = ""
    var running: Bool { !pings.isEmpty }

    init() { lastReport = (try? String(contentsOf: Self.reports, encoding: .utf8))
                .map { $0.components(separatedBy: "\n\n").filter { !$0.isEmpty }.last ?? "" } ?? "" }

    // Called every few seconds with whether a game runs.
    func update(game: Bool) {
        if game && enabled && pings.isEmpty { start() }
        if (!game || !enabled) && !pings.isEmpty { stop() }
    }

    private func start() {
        try? fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        prune()
        let stamp = Self.stamp(Date())
        var targets: [(String, String)] = [("internet", "1.1.1.1")]
        if let gw = Self.gateway() { targets.insert(("router", gw), at: 0) }
        for (name, host) in targets {
            let url = Self.dir.appendingPathComponent("net-\(stamp)-\(name).log")
            fm.createFile(atPath: url.path, contents: nil)
            guard let out = try? FileHandle(forWritingTo: url) else { continue }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/sbin/ping")
            p.arguments = ["--apple-time", "-i", "0.2", "-W", "1000", host]
            p.standardOutput = out
            p.standardError = out
            if (try? p.run()) != nil { pings.append((name, p, url)) }
        }
    }

    private func stop() {
        for (_, p, _) in pings { p.terminate() }
        let logs = pings.map { ($0.0, $0.2) }
        pings = []
        guard !marks.isEmpty else { return }
        let text = Self.report(marks: marks, pings: logs, gameLog: Self.newestGameLog())
        marks = []
        lastReport = text
        if let h = try? FileHandle(forWritingTo: Self.reports) {
            h.seekToEndOfFile(); h.write(Data((text + "\n\n").utf8)); try? h.close()
        } else {
            try? Data((text + "\n\n").utf8).write(to: Self.reports)
        }
    }

    // Returns what the user is told.
    func mark() -> String {
        guard running else { return enabled ? "No game is running" : "Glitch watch is off (Neptune Control → Glitches)" }
        marks.append(Date())
        return "Glitch marked: the report comes when the game quits"
    }

    // Keeps the newest 40 ping logs.
    private func prune() {
        let logs = ((try? fm.contentsOfDirectory(atPath: Self.dir.path)) ?? []).filter { $0.hasPrefix("net-") }.sorted()
        for old in logs.dropLast(40) { try? fm.removeItem(at: Self.dir.appendingPathComponent(old)) }
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: d)
    }

    static func gateway() -> String? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/sbin/route")
        p.arguments = ["-n", "get", "default"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return out.split(separator: "\n").first { $0.contains("gateway:") }?
            .split(separator: ":").last?.trimmingCharacters(in: .whitespaces)
    }

    static func newestGameLog() -> URL? {
        Prefix.all().compactMap { $0.log }.filter { fm.fileExists(atPath: $0.path) }
            .max { (mtime($0) ?? .distantPast) < (mtime($1) ?? .distantPast) }
    }
    static func mtime(_ u: URL) -> Date? { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }

    // "HH:MM:SS.fff" at the start of a ping line, or after "shown at " in wsd's line: seconds into the day.
    static func seconds(_ t: Substring) -> Double? {
        let parts = t.split(separator: ":")
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]),
              let sec = Double(parts[2].prefix { $0.isNumber || $0 == "." }) else { return nil }
        return h * 3600 + m * 60 + sec
    }

    struct Window { var worst = 0.0, lost = 0, samples = 0 }

    static func pingWindow(_ url: URL, from a: Double, to b: Double) -> Window {
        var w = Window()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return w }
        for line in text.split(separator: "\n") {
            guard let space = line.firstIndex(of: " "), let t = seconds(line[..<space]), t >= a, t <= b else { continue }
            if line.contains("Request timeout") { w.lost += 1; w.samples += 1; continue }
            if let r = line.range(of: "time="), let ms = Double(line[r.upperBound...].prefix { $0.isNumber || $0 == "." }) {
                w.worst = max(w.worst, ms); w.samples += 1
            }
        }
        return w
    }

    static func stalls(_ url: URL?, from a: Double, to b: Double) -> (count: Int, worst: Double) {
        guard let url, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1)
        else { return (0, 0) }
        var n = 0, worst = 0.0
        for line in text.split(separator: "\n") where line.contains("frame held ") {
            guard let h = line.range(of: "frame held "), let at = line.range(of: "shown at "),
                  let ms = Double(line[h.upperBound...].prefix { $0.isNumber || $0 == "." }),
                  let t = seconds(line[at.upperBound...]), t >= a, t <= b, ms < 10000 else { continue }
            n += 1; worst = max(worst, ms)
        }
        return (n, worst)
    }

    static func report(marks: [Date], pings: [(String, URL)], gameLog: URL?) -> String {
        let cal = Calendar.current
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = ["Glitch report, \(f.string(from: Date())) (each mark: the 15 s before it and 3 s after)"]
        for m in marks {
            let c = cal.dateComponents([.hour, .minute, .second, .nanosecond], from: m)
            let t = Double(c.hour! * 3600 + c.minute! * 60 + c.second!) + Double(c.nanosecond!) / 1e9
            let (a, b) = (t - 15, t + 3)
            var parts: [String] = []
            var w: [String: Window] = [:]
            for (name, url) in pings {
                let x = pingWindow(url, from: a, to: b)
                w[name] = x
                parts.append(String(format: "%@ worst %.0f ms, %d of %d lost", name, x.worst, x.lost, x.samples))
            }
            let st = stalls(gameLog, from: a, to: b)
            parts.append(st.count > 0 ? String(format: "%d frame stalls, worst %.0f ms", st.count, st.worst) : "no frame stalls")
            let router = w["router"] ?? Window(), net = w["internet"] ?? Window()
            let verdict: String
            if router.samples + net.samples == 0 { verdict = "No network data for this moment (was the game running?)" }
            else if router.lost > 0 || router.worst > 80 { verdict = "Wi-Fi: the link to your router spiked or dropped" }
            else if net.lost > 0 || net.worst > 150 { verdict = "Internet: the router was fine, the connection beyond it was not" }
            else if st.worst >= 100 { verdict = "Frame stall: the game froze long enough for the server to correct you" }
            else { verdict = "Nothing on this Mac: likely the session's host or the game's servers" }
            lines.append("\(f.string(from: m))  \(verdict)\n    " + parts.joined(separator: "; "))
        }
        return lines.joined(separator: "\n")
    }
}

// ⌃⌥G marks a glitch from anywhere, the game in full screen included (a Carbon hot key needs no permission).
var hotKeyAction: (() -> Void)?
var hotKeyRef: EventHotKeyRef?
@discardableResult
func registerGlitchHotKey(_ action: @escaping () -> Void) -> OSStatus {
    hotKeyAction = action
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in hotKeyAction?(); return noErr }, 1, &spec, nil, nil)
    let id = EventHotKeyID(signature: OSType(0x4E50_4743), id: 1)   // 'NPGC'
    let status = RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0,
                                     &hotKeyRef)
    if status != noErr { NSLog("Neptune Control: ⌃⌥G is taken by another app (%d); use the menu's Mark a Glitch Now", status) }
    return status
}

// MARK: - Settings

final class Settings {
    let d = UserDefaults.standard
    init() {
        // Neptune FPS's settings carry over.
        if d.object(forKey: "migrated") == nil, let old = UserDefaults(suiteName: "dev.joto3d.neptune-fps") {
            for key in ["scale", "opacity", "corner", "origin", "movable", "renderScale"] +
                       ["rendered", "timing", "framegen", "dlss", "graph"].map({ "show." + $0 }) {
                if let v = old.object(forKey: key) { d.set(v, forKey: key) }
            }
            d.set(true, forKey: "migrated")
        }
    }
    var scale: Double { get { d.object(forKey: "scale") as? Double ?? 1.0 } set { d.set(newValue, forKey: "scale") } }
    var opacity: Double { get { d.object(forKey: "opacity") as? Double ?? 0.9 } set { d.set(newValue, forKey: "opacity") } }
    var corner: String { get { d.string(forKey: "corner") ?? "Top left" } set { d.set(newValue, forKey: "corner") } }
    var origin: NSPoint? {
        get { d.string(forKey: "origin").map { NSPointFromString($0) } }
        set { d.set(newValue.map { NSStringFromPoint($0) }, forKey: "origin") }
    }
    var movable: Bool { get { d.bool(forKey: "movable") } set { d.set(newValue, forKey: "movable") } }
    func show(_ line: String) -> Bool { d.object(forKey: "show." + line) as? Bool ?? true }
    func setShow(_ line: String, _ on: Bool) { d.set(on, forKey: "show." + line) }

    // Render scale: 0 = the game's own DLSS mode.
    var renderScale: Double { get { d.double(forKey: "renderScale") } set { d.set(newValue, forKey: "renderScale") } }

    func writeRenderScale() {
        for p in Prefix.all() {
            for folder in p.userFolders {
                let file = folder.appendingPathComponent("neptune-settings.txt")
                if renderScale > 0 {
                    try? Data(String(format: "render_scale=%.2f\n", renderScale).utf8).write(to: file, options: .atomic)
                } else {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }
}

// MARK: - Graph

final class Graph: NSView {
    var shown: [Double] = [], rendered: [Double] = []
    override func draw(_ dirty: NSRect) {
        let all = shown + rendered
        guard all.count > 1, let top = all.max(), top > 0 else { return }
        let ceiling = (top / 30).rounded(.up) * 30
        NSColor.white.withAlphaComponent(0.12).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: bounds.midY, width: bounds.width, height: 0.5)).fill()
        func line(_ values: [Double], _ color: NSColor) {
            guard values.count > 1 else { return }
            let path = NSBezierPath()
            let step = bounds.width / CGFloat(Overlay.history - 1)
            let x0 = bounds.width - step * CGFloat(values.count - 1)
            for (i, v) in values.enumerated() {
                let p = NSPoint(x: x0 + step * CGFloat(i), y: 2 + (bounds.height - 4) * CGFloat(v / ceiling))
                i == 0 ? path.move(to: p) : path.line(to: p)
            }
            color.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        line(rendered, NSColor.systemOrange.withAlphaComponent(0.9))
        line(shown, NSColor.systemGreen)
    }
}

// MARK: - Overlay

final class Overlay: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let history = 120                     // graph: 60 s at two samples a second
    static let corners = ["Top left", "Top right", "Bottom left", "Bottom right"]

    let settings = Settings()
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 80),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let box = NSVisualEffectView()
    let stack = NSStackView()
    let big = NSTextField(labelWithString: "")
    let timing = NSTextField(labelWithString: "")
    let framegen = NSTextField(labelWithString: "")
    let dlss = NSTextField(labelWithString: "")
    let graph = Graph()
    var status: NSStatusItem!
    var control: ControlWindow?
    var last: Stats?
    var lastDate: Date?
    let glitch = GlitchWatch()
    var flashUntil = Date.distantPast
    var flashText = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.delegate = self

        box.material = .hudWindow
        box.blendingMode = .behindWindow
        box.state = .active
        box.wantsLayer = true
        panel.contentView = box

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        for label in [big, timing, framegen, dlss] {
            label.textColor = .white
            label.lineBreakMode = .byClipping
            stack.addArrangedSubview(label)
        }
        graph.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(graph)

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.title = "FPS"
        buildMenu()
        applyLook()

        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        tick()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            let was = self.glitch.running
            self.glitch.update(game: gameRunning())
            if was != self.glitch.running { self.control?.refresh() }
        }
        registerGlitchHotKey { [weak self] in self?.markGlitch() }
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            openControl()
        }
    }

    func buildMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Neptune Control…", action: #selector(openControl), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let move = NSMenuItem(title: "Move the Box by Dragging", action: #selector(toggleMove), keyEquivalent: "")
        move.target = self
        move.state = settings.movable ? .on : .off
        menu.addItem(move)
        let mark = NSMenuItem(title: "Mark a Glitch Now (⌃⌥G)", action: #selector(markGlitch), keyEquivalent: "")
        mark.target = self
        menu.addItem(mark)
        for c in Overlay.corners {
            let item = NSMenuItem(title: c, action: #selector(pickCorner(_:)), keyEquivalent: "")
            item.target = self
            item.state = settings.origin == nil && settings.corner == c ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Neptune Control", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu
    }

    @objc func markGlitch() {
        let said = glitch.mark()
        NSSound(named: glitch.running ? "Tink" : "Basso")?.play()
        flashText = said
        flashUntil = Date().addingTimeInterval(2.5)
        render()
    }

    @objc func openControl() {
        if control == nil { control = ControlWindow(overlay: self) }
        NSApp.activate(ignoringOtherApps: true)
        control?.refresh()
        control?.window.makeKeyAndOrderFront(nil)
    }

    @objc func toggleMove() {
        settings.movable.toggle()
        applyLook()
        buildMenu()
        control?.refresh()
    }

    @objc func pickCorner(_ item: NSMenuItem) { pick(corner: item.title) }

    func pick(corner: String) {
        settings.corner = corner
        settings.origin = nil
        buildMenu()
        place()
    }

    func windowDidMove(_ notification: Notification) {
        if settings.movable { settings.origin = panel.frame.origin; buildMenu() }
    }

    // Size, opacity, visible lines and dragging, from the Box tab.
    func applyLook() {
        let k = CGFloat(settings.scale)
        big.font = .monospacedDigitSystemFont(ofSize: 17 * k, weight: .semibold)
        for label in [timing, framegen, dlss] {
            label.font = .monospacedDigitSystemFont(ofSize: 11 * k, weight: .regular)
            label.textColor = NSColor.white.withAlphaComponent(0.78)
        }
        stack.spacing = 2 * k
        stack.edgeInsets = NSEdgeInsets(top: 8 * k, left: 12 * k, bottom: 9 * k, right: 12 * k)
        graph.removeConstraints(graph.constraints)
        graph.widthAnchor.constraint(equalToConstant: 220 * k).isActive = true
        graph.heightAnchor.constraint(equalToConstant: 34 * k).isActive = true
        timing.isHidden = !settings.show("timing")
        framegen.isHidden = !settings.show("framegen")
        dlss.isHidden = !settings.show("dlss")
        graph.isHidden = !settings.show("graph")
        box.layer?.cornerRadius = 10 * k
        box.alphaValue = CGFloat(settings.opacity)
        panel.ignoresMouseEvents = !settings.movable
        panel.isMovableByWindowBackground = settings.movable
        box.layer?.borderWidth = settings.movable ? 1.5 : 0
        box.layer?.borderColor = NSColor.systemYellow.cgColor
        render()
    }

    func fit() {
        let size = stack.fittingSize
        let origin = panel.frame.origin
        let top = panel.frame.maxY
        stack.frame = NSRect(origin: .zero, size: size)
        let anchorTop = settings.origin == nil && settings.corner.hasPrefix("Top")
        panel.setContentSize(size)
        if anchorTop { panel.setFrameOrigin(NSPoint(x: origin.x, y: top - size.height)) }
    }

    func place() {
        guard let screen = NSScreen.main else { return }
        fit()
        if let o = settings.origin { panel.setFrameOrigin(o); return }
        let f = screen.frame, size = panel.frame.size, m: CGFloat = 16
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let left = settings.corner.hasSuffix("left"), top = settings.corner.hasPrefix("Top")
        panel.setFrameOrigin(NSPoint(x: left ? f.minX + m : f.maxX - size.width - m,
                                     y: top ? f.maxY - size.height - m - menuBar : f.minY + m))
    }

    func render() {
        guard let s = last else { return }
        var head = String(format: "%.0f FPS", s.shown)
        if s.framegen && settings.show("rendered") { head += String(format: "  ·  %.0f rendered", s.rendered) }
        big.stringValue = head
        timing.stringValue = String(format: "%.1f ms frame time", s.frametime) +
            (s.low1 > 0 ? String(format: "  ·  1%% low %.0f", s.low1) : "")
        framegen.stringValue = Date() < flashUntil ? flashText : s.framegen ? "Frame generation on" : "Frame generation off"
        dlss.stringValue = s.render.isEmpty || s.render == "0×0" ? "DLSS not running" : "DLSS \(s.render) → \(s.output)"
        graph.needsDisplay = true
        fit()
    }

    func tick() {
        let newest = Prefix.all().flatMap { $0.userFolders }
            .map { $0.appendingPathComponent("neptune-fps.txt") }
            .compactMap { url -> (URL, Date)? in
                guard let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                else { return nil }
                return (url, d)
            }
            .max { $0.1 < $1.1 }
        guard let (url, date) = newest, Date().timeIntervalSince(date) < 2.5,
              let text = try? String(contentsOf: url, encoding: .utf8), let s = Stats(text) else {
            if settings.movable && last != nil { return }          // keep it up while it is being placed
            panel.orderOut(nil)
            status.button?.title = "FPS"
            graph.shown.removeAll(); graph.rendered.removeAll()
            return
        }
        if last == nil || date != lastDate {
            graph.shown.append(s.shown); graph.rendered.append(s.rendered)
            if graph.shown.count > Overlay.history { graph.shown.removeFirst(); graph.rendered.removeFirst() }
            lastDate = date
        }
        last = s
        render()
        status.button?.title = String(format: "%.0f FPS", s.shown)
        if !panel.isVisible { place(); panel.orderFrontRegardless() }
    }
}

// MARK: - Control window

final class ControlWindow: NSObject, NSTabViewDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 520),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    unowned let overlay: Overlay
    var settings: Settings { overlay.settings }
    let sizeSlider = NSSlider(), opacitySlider = NSSlider(), scaleSlider = NSSlider()
    let sizeLabel = NSTextField(labelWithString: ""), opacityLabel = NSTextField(labelWithString: "")
    let scaleLabel = NSTextField(labelWithString: "")
    let gameMode = NSButton(checkboxWithTitle: "Use the game's DLSS mode", target: nil, action: nil)
    let move = NSButton(checkboxWithTitle: "Move the box by dragging it", target: nil, action: nil)
    let login = NSButton(checkboxWithTitle: "Open Neptune Control at login", target: nil, action: nil)
    var lineBoxes: [(String, NSButton)] = []
    var switches: [(Prefix, EnvSwitch, NSButton)] = []
    let gamesStack = NSStackView(), installStack = NSStackView()
    let gamesNote = NSTextField(wrappingLabelWithString: "")
    let watch = NSButton(checkboxWithTitle: "Glitch watch: log network latency while a game runs", target: nil, action: nil)
    let watchState = NSTextField(wrappingLabelWithString: "")
    let lastReport = NSTextField(wrappingLabelWithString: "")
    let changed = NSTextField(wrappingLabelWithString: "")   // what the last switch did
    var wasRunning: Bool?

    init(overlay: Overlay) {
        self.overlay = overlay
        super.init()
        window.title = "Neptune Control"
        window.isReleasedWhenClosed = false
        window.center()

        let tabs = NSTabView()
        tabs.addTabViewItem(tab("Box", boxTab()))
        tabs.addTabViewItem(tab("Performance", performanceTab()))
        tabs.addTabViewItem(tab("Glitches", glitchTab()))
        tabs.addTabViewItem(tab("Install", installTab()))
        if let last = UserDefaults.standard.string(forKey: "tab") { tabs.selectTabViewItem(withIdentifier: last) }
        tabs.delegate = self
        window.contentView = tabs
        refresh()
        // A game can start or quit while this window is open: keep the switches' enabled state current.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.window.isVisible else { return }
            if gameRunning() != self.wasRunning { self.refreshGames() }
        }
    }

    // A tab's column, held at the top of the tab.
    func tab(_ title: String, _ column: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: title)
        item.label = title
        let holder = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: holder.topAnchor),
            column.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            column.bottomAnchor.constraint(lessThanOrEqualTo: holder.bottomAnchor),
        ])
        item.view = holder
        return item
    }

    func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        UserDefaults.standard.set(item?.identifier as? String, forKey: "tab")
        refresh()
    }

    func column() -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 10
        s.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        return s
    }

    func boxTab() -> NSView {
        let root = column()
        root.addArrangedSubview(header("Frame-rate box"))
        root.addArrangedSubview(row("Size", sizeSlider, sizeLabel, 0.7, 2.0, settings.scale, #selector(sizeChanged)))
        root.addArrangedSubview(row("Opacity", opacitySlider, opacityLabel, 0.3, 1.0, settings.opacity, #selector(opacityChanged)))
        let lines = NSStackView()
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 4
        for (key, title) in [("rendered", "Rendered FPS next to shown FPS"), ("timing", "Frame time and 1% low"),
                             ("framegen", "Frame generation state"), ("dlss", "DLSS render and output size"),
                             ("graph", "Frame-rate graph (last minute)")] {
            let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(lineChanged(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(key)
            lines.addArrangedSubview(b)
            lineBoxes.append((key, b))
        }
        root.addArrangedSubview(lines)
        move.target = self
        move.action = #selector(moveChanged)
        let corners = NSPopUpButton()
        corners.addItems(withTitles: Overlay.corners)
        corners.target = self
        corners.action = #selector(cornerChanged(_:))
        corners.selectItem(withTitle: settings.corner)
        let place = NSStackView(views: [move, NSTextField(labelWithString: "or snap to"), corners])
        place.spacing = 8
        root.addArrangedSubview(place)
        root.addArrangedSubview(note("The box shows while a game with frame generation or NPT_FPS_STATS=1 runs. Green is frames shown, orange frames rendered."))
        login.target = self
        login.action = #selector(loginChanged)
        root.addArrangedSubview(login)
        return root
    }

    func performanceTab() -> NSView {
        let root = column()
        root.addArrangedSubview(header("More FPS: render scale"))
        root.addArrangedSubview(row("Scale", scaleSlider, scaleLabel, 0.33, 1.0,
                                    settings.renderScale > 0 ? settings.renderScale : 0.5, #selector(scaleChanged)))
        gameMode.target = self
        gameMode.action = #selector(gameModeChanged)
        root.addArrangedSubview(gameMode)
        root.addArrangedSubview(note("A lower render scale gives more FPS and a softer picture. The game picks it up when it next chooses its DLSS mode: switch DLSS quality in its Graphics settings once, or restart it. It needs the DLSS core with render scale."))
        root.addArrangedSubview(header("Per game"))
        gamesStack.orientation = .vertical
        gamesStack.alignment = .leading
        gamesStack.spacing = 6
        root.addArrangedSubview(gamesStack)
        gamesNote.font = .systemFont(ofSize: 11)
        gamesNote.textColor = .secondaryLabelColor
        gamesNote.preferredMaxLayoutWidth = 460
        changed.font = .systemFont(ofSize: 12, weight: .medium)
        changed.textColor = .systemGreen
        changed.preferredMaxLayoutWidth = 460
        changed.isHidden = true
        root.addArrangedSubview(changed)
        root.addArrangedSubview(gamesNote)
        return root
    }

    func glitchTab() -> NSView {
        let root = column()
        root.addArrangedSubview(header("Lag, rubber-banding, connection warnings"))
        watch.target = self
        watch.action = #selector(watchChanged)
        root.addArrangedSubview(watch)
        root.addArrangedSubview(note("While a game runs, this pings your router and the internet (1.1.1.1) five times a second. When something goes wrong in the game, press ⌃⌥G (Control-Option-G): a short sound confirms the mark. When the game quits, each mark gets a verdict from the 15 seconds before it: Wi-Fi, internet, a frame stall, or nothing on this Mac (then it is the session's host or the game's servers)."))
        watchState.font = .systemFont(ofSize: 12, weight: .medium)
        watchState.preferredMaxLayoutWidth = 460
        root.addArrangedSubview(watchState)
        root.addArrangedSubview(header("Last report"))
        lastReport.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        lastReport.preferredMaxLayoutWidth = 460
        root.addArrangedSubview(lastReport)
        root.addArrangedSubview(button("Show all reports and logs") {
            try? fm.createDirectory(at: GlitchWatch.dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(GlitchWatch.dir)
        })
        return root
    }

    func installTab() -> NSView {
        let root = column()
        installStack.orientation = .vertical
        installStack.alignment = .leading
        installStack.spacing = 8
        root.addArrangedSubview(installStack)
        return root
    }

    func header(_ text: String) -> NSTextField {
        let t = NSTextField(labelWithString: text)
        t.font = .boldSystemFont(ofSize: 13)
        return t
    }

    func note(_ text: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: text)
        t.font = .systemFont(ofSize: 11)
        t.textColor = .secondaryLabelColor
        t.preferredMaxLayoutWidth = 460
        return t
    }

    func button(_ title: String, _ action: @escaping () -> Void) -> NSButton {
        let b = ClosureButton(frame: .zero)
        b.title = title
        b.bezelStyle = .rounded
        b.setButtonType(.momentaryPushIn)
        b.handler = action
        return b
    }

    func row(_ title: String, _ slider: NSSlider, _ value: NSTextField, _ lo: Double, _ hi: Double, _ now: Double,
             _ action: Selector) -> NSStackView {
        slider.minValue = lo
        slider.maxValue = hi
        slider.doubleValue = now
        slider.target = self
        slider.action = action
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 60).isActive = true
        value.widthAnchor.constraint(equalToConstant: 120).isActive = true
        let r = NSStackView(views: [label, slider, value])
        r.spacing = 8
        return r
    }

    func refresh() {
        sizeLabel.stringValue = String(format: "%.0f%%", settings.scale * 100)
        opacityLabel.stringValue = String(format: "%.0f%%", settings.opacity * 100)
        for (key, b) in lineBoxes { b.state = settings.show(key) ? .on : .off }
        move.state = settings.movable ? .on : .off
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        gameMode.state = settings.renderScale > 0 ? .off : .on
        scaleSlider.isEnabled = settings.renderScale > 0
        let shown = settings.renderScale > 0 ? settings.renderScale : scaleSlider.doubleValue
        var res = ""
        if let out = overlay.last?.output.split(separator: "×"), out.count == 2,
           let w = Double(out[0]), let h = Double(out[1]) {
            res = String(format: " (%.0f×%.0f)", (w * shown).rounded(), (h * shown).rounded())
        }
        scaleLabel.stringValue = settings.renderScale > 0 ? String(format: "%.0f%%", shown * 100) + res : "game's"
        refreshGames()
        refreshInstall()
        let g = overlay.glitch
        watch.state = g.enabled ? .on : .off
        watchState.stringValue = !g.enabled ? "Off." : g.running ? "Recording: a game is running. ⌃⌥G marks a glitch."
                                                             : "On: it starts with the next game."
        watchState.textColor = g.running ? .systemGreen : .labelColor
        lastReport.stringValue = g.lastReport.isEmpty ? "None yet." : g.lastReport
    }

    func refreshGames() {
        gamesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switches = []
        let running = gameRunning()
        wasRunning = running
        for p in Prefix.all() {
            let name = NSTextField(labelWithString: p.name)
            name.font = .systemFont(ofSize: 13, weight: .medium)
            gamesStack.addArrangedSubview(name)
            var boxes: [NSView] = []
            for sw in [EnvSwitch.framegen, EnvSwitch.profiler] {
                let b = NSButton(checkboxWithTitle: sw.title, target: self, action: #selector(switchChanged(_:)))
                b.state = Registry.isOn(p, sw) ? .on : .off
                b.isEnabled = !running
                boxes.append(b)
                switches.append((p, sw, b))
            }
            let line = NSStackView(views: boxes)
            line.spacing = 16
            gamesStack.addArrangedSubview(line)
            var facts = [p.coreState]
            if let report = StutterReport(p.log) { facts.append("profiler: " + report.summary) }
            gamesStack.addArrangedSubview(note(facts.joined(separator: " · ")))
            if let log = p.log, fm.fileExists(atPath: log.path) {
                gamesStack.addArrangedSubview(button("Show the game's log") {
                    NSWorkspace.shared.activateFileViewerSelecting([log])
                })
            }
        }
        gamesNote.stringValue = (running ? "Quit the game to change these: Wine rewrites its settings when it exits. " : "") +
            "Frame generation shows a generated frame between each pair of real ones, for about one frame of extra latency; it needs DLSS. The stutter profiler logs every frame over 40 ms with where the time went; leave it off otherwise. Both apply from the game's next start. Changing an online game with Easy Anti-Cheat risks a kick or a ban."
    }

    func refreshInstall() {
        installStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        installStack.addArrangedSubview(header("Installed"))
        installStack.addArrangedSubview(note("Runtime (Obelisk's Voile/current): " + Installed.runtime))
        installStack.addArrangedSubview(note("HellForge: " + Installed.hellforge))
        installStack.addArrangedSubview(header("HellForge (offline)"))
        if let script = Installed.installer {
            let path = script.path
            let buttons = NSStackView(views: [
                button("Install or update…") { runInTerminal("Install or update", [path]) },
                button("Install DLSS…") { runInTerminal("DLSS for HellForge", [path, "dlss"]) },
                button("Uninstall…") { runInTerminal("Uninstall", [path, "uninstall"]) },
            ])
            buttons.spacing = 8
            installStack.addArrangedSubview(buttons)
            installStack.addArrangedSubview(note("These run install.sh in Terminal, where it asks before anything it needs and shows what it does. Quit every game first. Install or update puts the runtime (offline engine, Neptune with frame generation) into Obelisk and opens HellForge's setup the first time; after that setup, Install DLSS signs the DLSS core with a certificate made on this Mac and installs it in HellForge's prefix."))
        } else {
            installStack.addArrangedSubview(note("install.sh is not in this app's bundle; run it from the repository instead."))
        }
        for extra in localExtras() {
            installStack.addArrangedSubview(header(extra.name))
            installStack.addArrangedSubview(note(extra.state()))
            let buttons = NSStackView(views: extra.actions.map { a in
                button(a.title) { [weak self] in
                    if a.needsGameClosed && gameRunning() { alert("Quit the game first", a.title); return }
                    runInTerminal(a.title, a.command)
                    self?.refresh()
                }
            })
            buttons.spacing = 8
            installStack.addArrangedSubview(buttons)
            if !extra.note.isEmpty { installStack.addArrangedSubview(note(extra.note)) }
        }
        installStack.addArrangedSubview(button("Check again") { [weak self] in self?.refresh() })
    }

    @objc func watchChanged() {
        overlay.glitch.enabled = watch.state == .on
        overlay.glitch.update(game: gameRunning())
        refresh()
    }
    @objc func sizeChanged() { settings.scale = sizeSlider.doubleValue; overlay.applyLook(); refresh() }
    @objc func opacityChanged() { settings.opacity = opacitySlider.doubleValue; overlay.applyLook(); refresh() }
    @objc func lineChanged(_ b: NSButton) {
        settings.setShow(b.identifier?.rawValue ?? "", b.state == .on)
        overlay.applyLook()
    }
    @objc func moveChanged() { overlay.toggleMove() }
    @objc func cornerChanged(_ p: NSPopUpButton) { overlay.pick(corner: p.titleOfSelectedItem ?? "Top left") }
    @objc func loginChanged() {
        do {
            if login.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { alert("Open at login was not changed", "\(error)") }
        refresh()
    }
    @objc func scaleChanged() {
        settings.renderScale = (scaleSlider.doubleValue * 100).rounded() / 100
        refresh()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(writeScale), object: nil)
        perform(#selector(writeScale), with: nil, afterDelay: 0.3)
    }
    @objc func writeScale() { settings.writeRenderScale() }
    @objc func gameModeChanged() {
        settings.renderScale = gameMode.state == .on ? 0 : (scaleSlider.doubleValue * 100).rounded() / 100
        settings.writeRenderScale()
        refresh()
    }
    @objc func switchChanged(_ b: NSButton) {
        guard let (p, sw, _) = switches.first(where: { $0.2 === b }) else { return }
        let on = b.state == .on
        if gameRunning() {
            alert("\(sw.title) was not changed", "A game is running. Quit it first: Wine rewrites the game's settings when it exits, which would undo the change.")
            refresh()
            return
        }
        do {
            try Registry.set(p, sw, on: on)
            changed.stringValue = "\(sw.title) is \(on ? "on" : "off") for \(p.name), from its next start." +
                (sw.key == "profiler" && on ? " Play a few minutes, quit, and the summary appears here." : "")
            changed.isHidden = false
        } catch {
            alert("\(sw.title) was not changed", "\(error)")
        }
        refresh()
    }
}

final class ClosureButton: NSButton {
    var handler: (() -> Void)? { didSet { target = self; action = #selector(fire) } }
    @objc func fire() { handler?() }
}

#if !TESTING
@main
enum Main {
    static let delegate = Overlay()
    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
#endif
