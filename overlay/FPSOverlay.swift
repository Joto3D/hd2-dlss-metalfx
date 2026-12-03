// Neptune FPS: a frame-rate overlay for Windows games on Obelisk's Linux engine (Voile) with our Neptune build.
// Neptune's swapchain writes %USERPROFILE%\neptune-fps.txt twice a second when the game's prefix sets NPT_FPS_STATS=1
// or NPT_FRAMEGEN=1. This app reads the newest such file in HellForge's and Obelisk's prefixes and shows the frames
// the game renders and the frames shown on screen, which frame generation doubles. It floats over every Space and
// full-screen window and ignores the mouse; its menu-bar item moves it to another corner or quits it.
import AppKit

struct Stats {
    var rendered = 0.0, shown = 0.0, framegen = false, render = "", output = ""
    init?(_ text: String) {
        var values: [String: String] = [:]
        for pair in text.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { values[String(kv[0])] = String(kv[1]) }
        }
        guard let r = values["rendered"].flatMap(Double.init), let s = values["shown"].flatMap(Double.init) else { return nil }
        rendered = r; shown = s; framegen = values["framegen"] == "1"
        render = values["render"] ?? ""; output = values["output"] ?? ""
    }
}

final class Overlay: NSObject, NSApplicationDelegate {
    enum Corner: String, CaseIterable { case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right" }

    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 58),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let big = NSTextField(labelWithString: "")
    let small = NSTextField(labelWithString: "")
    var status: NSStatusItem!
    var corner = Corner(rawValue: UserDefaults.standard.string(forKey: "corner") ?? "") ?? .topLeft

    func applicationDidFinishLaunching(_ note: Notification) {
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let box = NSVisualEffectView(frame: panel.contentView!.bounds)
        box.material = .hudWindow
        box.blendingMode = .behindWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.autoresizingMask = [.width, .height]
        panel.contentView!.addSubview(box)

        big.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        small.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        big.textColor = .white
        small.textColor = NSColor.white.withAlphaComponent(0.75)
        for (label, y) in [(big, 28.0), (small, 9.0)] {
            label.frame = NSRect(x: 12, y: y, width: 206, height: label === big ? 22 : 15)
            label.lineBreakMode = .byTruncatingTail
            box.addSubview(label)
        }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.title = "FPS"
        let menu = NSMenu()
        for c in Corner.allCases {
            let item = NSMenuItem(title: c.rawValue, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.rawValue
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Neptune FPS", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu
        refreshMenu()

        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    @objc func pick(_ item: NSMenuItem) {
        corner = Corner(rawValue: item.representedObject as? String ?? "") ?? .topLeft
        UserDefaults.standard.set(corner.rawValue, forKey: "corner")
        refreshMenu()
        place()
    }

    func refreshMenu() {
        status.menu?.items.forEach { $0.state = ($0.representedObject as? String) == corner.rawValue ? .on : .off }
    }

    func place() {
        guard let screen = NSScreen.main else { return }
        let f = screen.frame, size = panel.frame.size, m: CGFloat = 16
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let x = (corner == .topLeft || corner == .bottomLeft) ? f.minX + m : f.maxX - size.width - m
        let y = (corner == .topLeft || corner == .topRight) ? f.maxY - size.height - m - menuBar : f.minY + m
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // Every prefix the stats file can be in: HellForge's, and each of Obelisk's games.
    func candidates() -> [URL] {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var drives = [support.appendingPathComponent("HellForge/prefix/pfx/drive_c")]
        let prefixes = support.appendingPathComponent("com.zagrios.obelisk/Prefixes")
        for game in (try? fm.contentsOfDirectory(atPath: prefixes.path)) ?? [] {
            drives.append(prefixes.appendingPathComponent("\(game)/prefix/drive_c"))
        }
        var files: [URL] = []
        for drive in drives {
            let users = drive.appendingPathComponent("users")
            for user in (try? fm.contentsOfDirectory(atPath: users.path)) ?? [] {
                files.append(users.appendingPathComponent("\(user)/neptune-fps.txt"))
            }
        }
        return files
    }

    func tick() {
        let newest = candidates()
            .compactMap { url -> (URL, Date)? in
                guard let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                else { return nil }
                return (url, d)
            }
            .max { $0.1 < $1.1 }
        guard let (url, date) = newest, Date().timeIntervalSince(date) < 2.5,
              let text = try? String(contentsOf: url, encoding: .utf8), let s = Stats(text) else {
            panel.orderOut(nil)
            status.button?.title = "FPS"
            return
        }
        big.stringValue = s.framegen ? String(format: "%.0f FPS  ·  %.0f rendered", s.shown, s.rendered)
                                     : String(format: "%.0f FPS", s.shown)
        var detail: [String] = [s.framegen ? "Frame generation on" : "Frame generation off"]
        if !s.render.isEmpty, s.render != "0x0" { detail.append("DLSS \(s.render) → \(s.output)") }
        small.stringValue = detail.joined(separator: "  ·  ")
        status.button?.title = String(format: "%.0f FPS", s.shown)
        if !panel.isVisible { place(); panel.orderFrontRegardless() }
    }
}

let app = NSApplication.shared
let delegate = Overlay()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
