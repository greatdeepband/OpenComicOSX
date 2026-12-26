#if OC_DRIVER
import AppKit
import SwiftUI

/// Scripted UI driver, compiled only with `DRIVER=1 ./build_app.sh`.
///
/// Reads commands from the file in `OC_SCRIPT`, sends real `NSEvent`s into the
/// app's own window and writes screenshots of it. The window stays behind
/// everything else and never takes focus, so it can run on a Mac in use.
///
/// Coordinates are window points with a top-left origin. One command per line:
///   size W H · wait S · open PATH · shot PNG · key NAME [cmd shift opt ctrl]
///   move X Y · click X Y [count] [cmd shift] · rclick X Y · down X Y · drag X Y · up X Y
///   scroll X Y DX DY [steps] (trackpad gesture) · wheel X Y DY · pinch X Y FACTOR [steps]
///   call NAME [ARG] (hooks registered with `UIDriver.on`) · focus · mem · fps S · log TEXT · quit
@MainActor
enum UIDriver {
    private static var hooks: [String: (String) -> String?] = [:]
    static var open: ((URL) async -> Void)?
    static var frameCount = 0

    static func on(_ name: String, _ action: @escaping (String) -> String?) { hooks[name] = action }

    static func startIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["OC_SCRIPT"],
              let script = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        pretendActive()
        NSApp.setActivationPolicy(.accessory)
        Task {
            var window: NSWindow?
            for _ in 0..<100 where window == nil {
                window = NSApp.windows.first { $0.contentView != nil && $0.styleMask.contains(.titled) }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let window else { say("no window"); exit(1) }
            window.orderBack(nil)
            for line in script.split(separator: "\n") {
                let parts = line.split(separator: " ").map(String.init)
                guard let cmd = parts.first, !cmd.hasPrefix("#") else { continue }
                await run(cmd, Array(parts.dropFirst()), String(line.dropFirst(cmd.count + 1 <= line.count ? cmd.count + 1 : line.count)), window)
            }
            exit(0)
        }
    }

    private static func run(_ cmd: String, _ a: [String], _ rest: String, _ w: NSWindow) async {
        func n(_ i: Int, _ d: CGFloat = 0) -> CGFloat { a.count > i ? CGFloat(Double(a[i]) ?? Double(d)) : d }
        switch cmd {
        case "size":
            let origin = (NSScreen.main?.visibleFrame.origin) ?? .zero
            w.setFrame(CGRect(origin: CGPoint(x: origin.x + 40, y: origin.y + 20), size: CGSize(width: n(0), height: n(1))), display: true)
            w.orderBack(nil)
        case "wait": try? await Task.sleep(for: .seconds(Double(a.first ?? "0.3") ?? 0.3))
        case "open":
            for _ in 0..<100 where open == nil { try? await Task.sleep(for: .milliseconds(50)) }
            let t = CACurrentMediaTime()
            await open?(URL(fileURLWithPath: rest))
            let loaded = CACurrentMediaTime()
            for _ in 0..<400 where hooks["sharp"]?("") != "yes" { try? await Task.sleep(for: .milliseconds(5)) }
            say(String(format: "opened in %.0f ms, page sharp after %.0f ms", (loaded - t) * 1000, (CACurrentMediaTime() - t) * 1000))
        case "hit":
            var v = w.contentView?.superview?.hitTest(CGPoint(x: n(0), y: w.frame.height - n(1))), out = ""
            while let u = v { out += "\(type(of: u)) < "; v = u.superview }
            say(out)
        case "shot": shoot(w, to: rest)
        case "key": key(a[0], flags(a.dropFirst()), w)
        case "move": mouse(.mouseMoved, n(0), n(1), w)
        case "click":
            let count = a.count > 2 ? Int(a[2]) ?? 1 : 1
            for c in 1...count {
                // Queued first: some controls wait for the release inside their own loop.
                mouse(.leftMouseUp, n(0), n(1), w, clicks: c, flags: flags(a.dropFirst(2)), queued: true)
                mouse(.leftMouseDown, n(0), n(1), w, clicks: c, flags: flags(a.dropFirst(2)))
                try? await Task.sleep(for: .milliseconds(70))
            }
        case "rclick": mouse(.rightMouseDown, n(0), n(1), w); mouse(.rightMouseUp, n(0), n(1), w)
        case "down": mouse(.leftMouseDown, n(0), n(1), w)
        case "drag": mouse(.leftMouseDragged, n(0), n(1), w)
        case "up": mouse(.leftMouseUp, n(0), n(1), w)
        case "scroll":
            let steps = max(1, Int(n(4, 12)))
            scroll(n(0), n(1), 0, 0, phase: 1, w)
            for _ in 0..<steps {
                scroll(n(0), n(1), n(2) / CGFloat(steps), n(3) / CGFloat(steps), phase: 2, w)
                try? await Task.sleep(for: .milliseconds(8))
            }
            scroll(n(0), n(1), 0, 0, phase: 4, w)
        case "wheel": scroll(n(0), n(1), 0, n(2), phase: 0, w)
        case "pinch":
            let steps = max(1, Int(n(3, 12)))
            for i in 0..<steps {
                hooks["pinch"].map { _ = $0("\(n(0)) \(n(1)) \(pow(Double(n(2, 1)), 1 / Double(steps))) \(i == 0 ? "began" : i == steps - 1 ? "ended" : "changed")") }
                try? await Task.sleep(for: .milliseconds(8))
            }
        case "call": say("\(a[0]): \(hooks[a[0]]?(a.dropFirst().joined(separator: " ")) ?? (hooks[a[0]] == nil ? "NO HOOK" : "ok"))")
        case "menu":        // menu View > Two pages
            let path = rest.components(separatedBy: " > ")
            var menu = NSApp.mainMenu, item: NSMenuItem?
            for title in path { menu.map { $0.delegate?.menuNeedsUpdate?($0); $0.delegate?.menuWillOpen?($0); $0.update() }; item = menu?.items.first { $0.title == title }; menu = item?.submenu }
            guard let item, let parent = item.menu else { say("no menu item \(rest)"); break }
            say("delegate \(parent.delegate.map { "\(type(of: $0))" } ?? "nil")")
            say("menu \(rest): \(item.isEnabled ? "enabled" : "DISABLED"), target \(item.target.map { "\(type(of: $0))" } ?? "nil")")
            if item.isEnabled { parent.performActionForItem(at: parent.index(of: item)) }
        case "focus": say("focus \(w.firstResponder.map { "\(type(of: $0))" } ?? "nil")")
        case "mem": say("mem \(footprintMB()) MB")
        case "fps":
            let t = CACurrentMediaTime(), f = frameCount
            try? await Task.sleep(for: .seconds(Double(n(0, 1))))
            say(String(format: "frames/s %.0f", Double(frameCount - f) / (CACurrentMediaTime() - t)))
        case "log": say(rest)
        case "quit": exit(0)
        default: say("unknown command \(cmd)")
        }
    }

    private static func say(_ s: String) { print(s); fflush(stdout) }

    private static func flags(_ names: ArraySlice<String>) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        for n in names {
            switch n { case "cmd": f.insert(.command); case "shift": f.insert(.shift)
            case "opt": f.insert(.option); case "ctrl": f.insert(.control); default: break }
        }
        return f
    }

    private static func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ w: NSWindow, clicks: Int = 1, flags: NSEvent.ModifierFlags = [],
                              queued: Bool = false) {
        guard let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: w.frame.height - y), modifierFlags: flags,
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                         eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        queued ? NSApp.postEvent(e, atStart: false) : NSApp.sendEvent(e)
    }

    private static func scroll(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, phase: Int64, _ w: NSWindow) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: phase == 0 ? .line : .pixel, wheelCount: 2,
                               wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        if phase != 0 {
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(dy))
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(dx))
        }
        let screen = w.convertPoint(toScreen: CGPoint(x: x, y: w.frame.height - y))
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        cg.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(w.windowNumber))   // target window
        if let e = NSEvent(cgEvent: cg) {
            let content = CGPoint(x: x, y: w.frame.height - y)
            if let v = w.contentView?.superview?.hitTest(content) { v.scrollWheel(with: e) }
        }
    }

    private static let keys: [String: (UInt16, String)] = [
        "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
        "space": (49, " "), "return": (36, "\r"), "esc": (53, "\u{1B}"), "delete": (51, "\u{7F}"), "tab": (48, "\t"),
        "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"), "pageup": (116, "\u{F72C}"), "pagedown": (121, "\u{F72D}"),
        "a": (0, "a"), "b": (11, "b"), "c": (8, "c"), "d": (2, "d"), "e": (14, "e"), "f": (3, "f"), "g": (5, "g"), "h": (4, "h"),
        "p": (35, "p"), "q": (12, "q"), "r": (15, "r"), "s": (1, "s"), "t": (17, "t"), "w": (13, "w"), "x": (7, "x"), "z": (6, "z"),
        "1": (18, "1"), "2": (19, "2"), "3": (20, "3"), "4": (21, "4"), "0": (29, "0"), "=": (24, "="), "-": (27, "-"),
        "/": (44, "/"), "?": (44, "?"), "[": (33, "["), "]": (30, "]"),
    ]

    private static func key(_ name: String, _ f: NSEvent.ModifierFlags, _ w: NSWindow) {
        guard let (code, chars) = keys[name] else { say("unknown key \(name)"); return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                        isARepeat: false, keyCode: code) {
                if type == .keyDown, f.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
                NSApp.sendEvent(e)
            }
        }
    }

    private static func shoot(_ w: NSWindow, to path: String) {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { say("no capture"); return }
        let fn = unsafeBitCast(sym, to: Fn.self)
        // Child windows (popovers, sheets) are captured too, as separate files.
        for (i, win) in ([w] + NSApp.windows.filter { $0 !== w && $0.isVisible && $0.frame.width > 60 && $0.frame.height > 40 }).enumerated() {
            guard let img = fn(.null, 8, UInt32(win.windowNumber), 1)?.takeRetainedValue() else { say("capture failed"); continue }
            let url = URL(fileURLWithPath: i == 0 ? path : path.replacingOccurrences(of: ".png", with: "-popup\(i).png"))
            guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
        }
    }

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    /// Report the window as key and the app as active without taking focus.
    private static func pretendActive() {
        func force(_ cls: AnyClass, _ sel: Selector) {
            guard let m = class_getInstanceMethod(cls, sel) else { return }
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            method_setImplementation(m, imp_implementationWithBlock(yes))
        }
        force(NSWindow.self, #selector(getter: NSWindow.isKeyWindow))
        force(NSWindow.self, #selector(getter: NSWindow.isMainWindow))
        force(NSApplication.self, #selector(getter: NSApplication.isActive))
    }
}
#endif
