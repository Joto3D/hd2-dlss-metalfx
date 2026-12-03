// Neptune FPS: a frame-rate overlay for Windows games on Obelisk's Linux engine (Voile) with our Neptune build.
//
// Neptune's swapchain writes %USERPROFILE%\neptune-fps.txt twice a second when the game's prefix sets NPT_FPS_STATS=1
// or NPT_FRAMEGEN=1: frames rendered and shown, frame time, 1% low, frame generation, DLSS's sizes. This app shows the
// newest such file from HellForge's and Obelisk's prefixes in a box that floats over every Space and full-screen
// window. Its menu-bar item opens Settings:
//   - the box: size, opacity, which lines show, a graph, moving it by dragging or to a corner;
//   - render scale: DLSS's render size as a share of the output, written to neptune-settings.txt in each prefix's user
//     folder, where our NGX core reads it whenever the game asks for its DLSS render size;
//   - frame generation per game: NPT_FRAMEGEN in that prefix's user.reg [Environment], only while no game runs (Wine
//     rewrites the file when it exits), backed up first; it applies from the game's next start.
import AppKit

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

// MARK: - Prefixes: where games keep their files

struct Prefix {
    let name: String
    let root: URL                          // folder holding user.reg and drive_c
    var userReg: URL { root.appendingPathComponent("user.reg") }
    var userFolders: [URL] {
        let users = root.appendingPathComponent("drive_c/users")
        return ((try? FileManager.default.contentsOfDirectory(atPath: users.path)) ?? [])
            .filter { $0 != "Public" }.map { users.appendingPathComponent($0) }
    }

    static func all() -> [Prefix] {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var list: [Prefix] = []
        let hf = support.appendingPathComponent("HellForge/prefix/pfx")
        if fm.fileExists(atPath: hf.appendingPathComponent("user.reg").path) {
            list.append(Prefix(name: "HellForge (offline)", root: hf))
        }
        let obelisk = support.appendingPathComponent("com.zagrios.obelisk/Prefixes")
        for game in ((try? fm.contentsOfDirectory(atPath: obelisk.path)) ?? []).sorted() {
            let root = obelisk.appendingPathComponent("\(game)/prefix")
            guard fm.fileExists(atPath: root.appendingPathComponent("user.reg").path) else { continue }
            let name = game.hasPrefix("steam-553850") ? "HELLDIVERS 2 (Obelisk)" : "\(game) (Obelisk)"
            list.append(Prefix(name: name, root: root))
        }
        return list
    }
}

enum Registry {
    static let value = "\"NPT_FRAMEGEN\"=\"1\""

    static func framegen(_ p: Prefix) -> Bool {
        guard let text = read(p) else { return false }
        return section(text).contains(value)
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

    // Adds or removes the value inside [Environment]; Wine reads the lines in any order.
    static func set(_ p: Prefix, on: Bool) throws {
        guard let data = try? Data(contentsOf: p.userReg), let text = String(data: data, encoding: .isoLatin1) else {
            throw Failure("Cannot read \(p.userReg.path)")
        }
        var lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("[Environment]") }) else {
            throw Failure("\(p.name): no [Environment] section yet. Start the game once first.")
        }
        let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix("[") }) ?? lines.count
        lines.removeSubrange(start..<end)
        var body = Array(text.components(separatedBy: "\n")[start..<end]).filter { $0 != value }
        if on { body.insert(value, at: body.count > 1 && body[1].hasPrefix("#time=") ? 2 : 1) }
        lines.insert(contentsOf: body, at: start)
        let backup = p.userReg.appendingPathExtension("neptune-fps.bak")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.copyItem(at: p.userReg, to: backup)
        guard let out = lines.joined(separator: "\n").data(using: .isoLatin1) else { throw Failure("Cannot encode user.reg") }
        try out.write(to: p.userReg, options: .atomic)
        guard framegen(p) == on else { throw Failure("\(p.name): user.reg did not read back; backup at \(backup.path)") }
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

// MARK: - Settings

final class Settings {
    let d = UserDefaults.standard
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
                    try? FileManager.default.removeItem(at: file)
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
    var settingsWindow: SettingsWindow?
    var last: Stats?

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
    }

    func buildMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let move = NSMenuItem(title: "Move by Dragging", action: #selector(toggleMove), keyEquivalent: "")
        move.target = self
        move.state = settings.movable ? .on : .off
        menu.addItem(move)
        for c in Overlay.corners {
            let item = NSMenuItem(title: c, action: #selector(pickCorner(_:)), keyEquivalent: "")
            item.target = self
            item.state = settings.origin == nil && settings.corner == c ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Neptune FPS", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu
    }

    @objc func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindow(overlay: self) }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.refresh()
        settingsWindow?.window.makeKeyAndOrderFront(nil)
    }

    @objc func toggleMove() {
        settings.movable.toggle()
        applyLook()
        buildMenu()
        settingsWindow?.refresh()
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

    // Size, opacity, visible lines and dragging, from Settings.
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
        framegen.stringValue = s.framegen ? "Frame generation on" : "Frame generation off"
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
    var lastDate: Date?
}

// MARK: - Settings window

final class SettingsWindow: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    unowned let overlay: Overlay
    var settings: Settings { overlay.settings }
    let sizeSlider = NSSlider(), opacitySlider = NSSlider(), scaleSlider = NSSlider()
    let sizeLabel = NSTextField(labelWithString: ""), opacityLabel = NSTextField(labelWithString: "")
    let scaleLabel = NSTextField(labelWithString: "")
    let gameMode = NSButton(checkboxWithTitle: "Use the game's DLSS mode", target: nil, action: nil)
    let move = NSButton(checkboxWithTitle: "Move by dragging the box", target: nil, action: nil)
    var lineBoxes: [(String, NSButton)] = []
    var fgBoxes: [(Prefix, NSButton)] = []
    let fgStack = NSStackView()
    let fgNote = NSTextField(wrappingLabelWithString: "")

    init(overlay: Overlay) {
        self.overlay = overlay
        super.init()
        window.title = "Neptune FPS Settings"
        window.isReleasedWhenClosed = false
        window.center()

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)

        root.addArrangedSubview(header("Counter"))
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

        root.addArrangedSubview(header("More FPS: render scale"))
        root.addArrangedSubview(row("Scale", scaleSlider, scaleLabel, 0.33, 1.0,
                                    settings.renderScale > 0 ? settings.renderScale : 0.5, #selector(scaleChanged)))
        gameMode.target = self
        gameMode.action = #selector(gameModeChanged)
        root.addArrangedSubview(gameMode)
        root.addArrangedSubview(note("A lower render scale gives more FPS and a softer picture. The game picks it up when it next chooses its DLSS mode: switch DLSS quality in its Graphics settings once, or restart it."))

        root.addArrangedSubview(header("Frame generation"))
        fgStack.orientation = .vertical
        fgStack.alignment = .leading
        fgStack.spacing = 4
        root.addArrangedSubview(fgStack)
        fgNote.font = .systemFont(ofSize: 11)
        fgNote.textColor = .secondaryLabelColor
        fgNote.preferredMaxLayoutWidth = 400
        root.addArrangedSubview(fgNote)

        window.contentView = root
        refresh()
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
        t.preferredMaxLayoutWidth = 400
        return t
    }

    func row(_ title: String, _ slider: NSSlider, _ value: NSTextField, _ lo: Double, _ hi: Double, _ now: Double,
             _ action: Selector) -> NSStackView {
        slider.minValue = lo
        slider.maxValue = hi
        slider.doubleValue = now
        slider.target = self
        slider.action = action
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 230).isActive = true
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 60).isActive = true
        value.widthAnchor.constraint(equalToConstant: 100).isActive = true
        let r = NSStackView(views: [label, slider, value])
        r.spacing = 8
        return r
    }

    func refresh() {
        sizeLabel.stringValue = String(format: "%.0f%%", settings.scale * 100)
        opacityLabel.stringValue = String(format: "%.0f%%", settings.opacity * 100)
        for (key, b) in lineBoxes { b.state = settings.show(key) ? .on : .off }
        move.state = settings.movable ? .on : .off
        gameMode.state = settings.renderScale > 0 ? .off : .on
        scaleSlider.isEnabled = settings.renderScale > 0
        let shown = settings.renderScale > 0 ? settings.renderScale : scaleSlider.doubleValue
        var res = ""
        if let out = overlay.last?.output.split(separator: "×"), out.count == 2,
           let w = Double(out[0]), let h = Double(out[1]) {
            res = String(format: " (%.0f×%.0f)", (w * shown).rounded(), (h * shown).rounded())
        }
        scaleLabel.stringValue = settings.renderScale > 0 ? String(format: "%.0f%%", shown * 100) + res : "game's"

        fgStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fgBoxes = []
        let running = gameRunning()
        for p in Prefix.all() {
            let b = NSButton(checkboxWithTitle: p.name, target: self, action: #selector(framegenChanged(_:)))
            b.state = Registry.framegen(p) ? .on : .off
            b.isEnabled = !running
            fgStack.addArrangedSubview(b)
            fgBoxes.append((p, b))
        }
        fgNote.stringValue = (running ? "Quit the game to change these: Wine rewrites its settings when it exits. " : "") +
            "Frame generation shows a generated frame between each pair of real ones, for about one frame of extra latency. It needs DLSS, and applies from the game's next start. Using it in an online game with Easy Anti-Cheat risks a kick or a ban."
    }

    @objc func sizeChanged() { settings.scale = sizeSlider.doubleValue; overlay.applyLook(); refresh() }
    @objc func opacityChanged() { settings.opacity = opacitySlider.doubleValue; overlay.applyLook(); refresh() }
    @objc func lineChanged(_ b: NSButton) {
        settings.setShow(b.identifier?.rawValue ?? "", b.state == .on)
        overlay.applyLook()
    }
    @objc func moveChanged() { overlay.toggleMove() }
    @objc func cornerChanged(_ p: NSPopUpButton) { overlay.pick(corner: p.titleOfSelectedItem ?? "Top left") }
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
    @objc func framegenChanged(_ b: NSButton) {
        guard let (p, _) = fgBoxes.first(where: { $0.1 === b }) else { return }
        if gameRunning() { refresh(); return }
        do { try Registry.set(p, on: b.state == .on) } catch {
            let alert = NSAlert()
            alert.messageText = "Frame generation was not changed"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
        refresh()
    }
}

let app = NSApplication.shared
let delegate = Overlay()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
