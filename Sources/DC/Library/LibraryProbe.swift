#if OC_DRIVER
import AppKit
import Foundation
import SwiftUI

/// Measurements and shortcuts for driving the library from a script.
///   call uptime · call hitch start|stop · call search TEXT · call section NAME
///   call library (what is shown and selected) · call covers · call launch · call card N (where it is) · call menu N [TITLE[/SUB]] (list or run)
///   call sort NAME · call group on|off · call width W · call type TEXT · call drop N TO (reorder)
@MainActor
enum LibraryProbe {
    private static weak var library: LibraryViewModel?
    private static var observer: CFRunLoopObserver?
    private static var turnStart: CFTimeInterval = 0
    private static var turnCPU: Double = 0
    /// Length of each turn of the main run loop, and the part this thread really worked: the rest is waiting for a busy Mac.
    private static var turns: [(wall: Double, cpu: Double)] = []

    private static func cpuTime() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) * 1000 + Double(t.tv_nsec) / 1e6
    }

    static func install(_ vm: LibraryViewModel) {
        guard library == nil else { return }
        library = vm
        // Never into the Trash of whoever uses this Mac.
        let bin = AppPaths.directory("Discarded")
        CBZCompressor.discard = { url in
            let place = bin.appendingPathComponent(UUID().uuidString + " " + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
        UIDriver.on("uptime") { _ in String(format: "%.0f ms", uptime()) }
        UIDriver.on("hitch") { $0 == "start" ? startHitch() : stopHitch() }
        UIDriver.on("library") { _ in
            let g = vm.grid
            return "section=\(vm.section.storageKey) comics=\(vm.content.comics.count) selected=\(g.selection.count) focus=\(g.state.focus?.lastPathComponent ?? "-") "
                + "preview=\(g.preview != nil) query='\(vm.searchQuery)' toast='\(vm.toast?.text ?? "")' error='\(vm.errorMessage ?? "")' jump='\(g.jump ?? "")' width=\(Int(vm.cardWidth)) "
                + "open=\(vm.openComic?.url.lastPathComponent ?? "-") undo=\(vm.undoManager?.canUndo == true) responder=\(NSApp.windows.first?.firstResponder.map { "\(type(of: $0))" } ?? "-")"
        }
        UIDriver.on("covers") { _ in "\(vm.covers.stats) \(ComicGridView.current?.coverReport ?? "")" }
        UIDriver.on("launch") { _ in String(format: "grid %.0f ms, all covers on screen %.0f ms", ComicGridView.firstShown, ComicGridView.firstComplete) }
        UIDriver.on("card") { ComicGridView.current?.place(of: Int($0) ?? 0) ?? "no grid" }
        UIDriver.on("menu") { arg in
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            return ComicGridView.current?.runMenu(Int(parts[0]) ?? 0, parts.count > 1 ? parts[1] : nil) ?? "no grid"
        }
        UIDriver.on("content") { q in
            vm.searchQuery = q
            let t = CACurrentMediaTime(); _ = vm.content
            return String(format: "%.2f ms to work out", (CACurrentMediaTime() - t) * 1000)
        }
        UIDriver.on("save") { _ in
            let t = CACurrentMediaTime(); vm.saveGalleries()
            return String(format: "%.2f ms", (CACurrentMediaTime() - t) * 1000)
        }
        UIDriver.on("sort") { name in vm.setSortOrder(LibrarySortOrder(rawValue: name) ?? .alphabetical, for: vm.section); return nil }
        UIDriver.on("group") { v in timed { vm.setGrouped(v == "on", for: vm.section) } }
        UIDriver.on("width") { w in timed { vm.cardWidth = Double(w) ?? 150 } }
        UIDriver.on("drop") { a in
            let n = a.split(separator: " ").compactMap { Int($0) }
            return "\(ComicGridView.current?.probeDrop(n[0], n[1]) ?? false)"
        }
        // dropon X Y N…: drops the grid's cards N on whatever is at a point; dropfile X Y PATH: a file from outside.
        UIDriver.on("dropon") { a in
            let n = a.split(separator: " ").compactMap { Int($0) }
            guard let grid = ComicGridView.current else { return "no grid" }
            vm.grid.dragged = n.dropFirst(2).map { grid.comics[$0].url }
            defer { vm.grid.dragged = [] }
            return ProbeDrag(vm.grid.dragged, source: grid).drop(at: CGPoint(x: n[0], y: n[1]))
        }
        UIDriver.on("dropfile") { a in
            let n = a.split(separator: " ", maxSplits: 2).map(String.init)
            return ProbeDrag([URL(fileURLWithPath: n[2])], source: nil).drop(at: CGPoint(x: Double(n[0])!, y: Double(n[1])!))
        }
        UIDriver.on("hoveron") { a in
            let n = a.split(separator: " ").compactMap { Int($0) }
            let drag = ProbeDrag([URL(fileURLWithPath: "/a.cbz")], source: nil)
            drag.keepHovering = true
            return drag.drop(at: CGPoint(x: n[0], y: n[1]))
        }
        UIDriver.on("type") { text in
            for c in text {
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: NSApp.windows[0].windowNumber,
                                            context: nil, characters: String(c), charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 200) { NSApp.sendEvent(e) }
            }
            return nil
        }
        UIDriver.on("run") { name in run(name, vm) }
        UIDriver.on("search") { text in timed { vm.searchQuery = text } }
        UIDriver.on("section") { name in
            guard let s = section(named: name, in: vm) else { return "no section \(name)" }
            return timed { vm.selectedSection = s }
        }
    }

    /// Actions that otherwise sit behind menus and panels.
    private static func run(_ name: String, _ vm: LibraryViewModel) -> String? {
        switch name {
        case "next": vm.openAdjacentComic(offset: 1, currentMode: "")
        case "previous": vm.openAdjacentComic(offset: -1, currentMode: "")
        case "close": vm.closeComic()
        case "neighbours": return "\(vm.adjacentComicURL(offset: -1)?.lastPathComponent ?? "-") | \(vm.adjacentComicURL(offset: 1)?.lastPathComponent ?? "-")"
        case "recents": return vm.recentComics.prefix(3).map(\.url.lastPathComponent).joined(separator: " | ")
        case "estimate":
            guard let urls = vm.compressionRequest?.urls else { return "nothing asked" }
            Task.detached { let e = await CompressionService.estimate(urls); print("estimate \(e.before) -> \(e.after), \(Int(e.seconds)) s") }
        case "progress": return vm.compressionService.progress.map { "\($0.done)/\($0.total) \($0.fraction) saved \($0.saved) \($0.remaining ?? "")" } ?? "idle"
        case "selectall": ComicGridView.current?.selectAll(nil)
        case "copy": ComicGridView.current?.copy(nil)
        case "insets": return "\(ComicGridView.current?.enclosingScrollView?.contentInsets.top ?? -1)"
        case "undo": vm.undo()
        case "redo": vm.undoManager?.redo()
        case "rescan": Task { await vm.rescan(force: true) }
        case "newgallery": vm.gallerySheet = .create(with: [])
        case "deletegallery": vm.galleryToDelete = vm.section.galleryID.flatMap(vm.gallery)
        case "confirmdelete": if let g = vm.galleryToDelete { vm.galleryToDelete = nil; vm.deleteGallery(id: g.id) }
        case "compress": vm.requestCompression(of: vm.content.comics.map(\.url))
        case "startcompress": if let r = vm.compressionRequest { vm.compressionRequest = nil; vm.startCompression(r.urls) }
        case "closesheet": vm.gallerySheet = nil; vm.compressionRequest = nil; vm.galleryToDelete = nil
        case "unread": vm.libraryFilter.status = .unread
        case "inprogress": vm.libraryFilter.status = .inProgress
        case "finished": vm.libraryFilter.status = .finished
        case "nofilter": vm.libraryFilter = LibraryFilter()
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "scopesection": vm.search.scope = .section
        default:
            if name.hasPrefix("rm ") { try? FileManager.default.removeItem(atPath: String(name.dropFirst(3))) }
            else if name.hasPrefix("cp ") {
                let two = name.dropFirst(3).components(separatedBy: " -> ")
                do { try FileManager.default.copyItem(atPath: two[0], toPath: two[1]) } catch { return "\(error)" }
            }
            else if name.hasPrefix("add ") { vm.addComicsOrFolders([URL(fileURLWithPath: String(name.dropFirst(4)))], toGallery: nil) }
            else { return "unknown \(name)" }
        }
        return nil
    }

    static func section(named name: String, in vm: LibraryViewModel) -> LibrarySection? {
        switch name {
        case "home": return .home
        case "all": return .allComics
        case "favorites": return .favorites
        case "recents": return .recents
        case "stickers": return .stickers
        default: return vm.galleries.first { $0.name == name }.map { .gallery($0.id) }
        }
    }

    /// Main-thread time from the change until the window has been laid out and committed.
    static func timed(_ change: () -> Void) -> String {
        let t = CACurrentMediaTime(), work = cpuTime()
        ComicGridView.showTime = 0
        change()
        for _ in 0..<3 { CFRunLoopRunInMode(.defaultMode, 0, true) }
        NSApp.windows.forEach { $0.contentView?.layoutSubtreeIfNeeded() }
        CATransaction.flush()
        return String(format: "%.1f ms, %.1f of it work (grid %.1f)", (CACurrentMediaTime() - t) * 1000, cpuTime() - work, ComicGridView.showTime)
    }

    static func uptime() -> Double {
        var info = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let s = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - (Double(s.tv_sec) + Double(s.tv_usec) / 1e6)) * 1000
    }

    private static func startHitch() -> String {
        turns = []; turnStart = CACurrentMediaTime(); turnCPU = cpuTime()
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { _, a in
            MainActor.assumeIsolated {
                if a == .afterWaiting { turnStart = CACurrentMediaTime(); turnCPU = cpuTime() }
                else { turns.append(((CACurrentMediaTime() - turnStart) * 1000, cpuTime() - turnCPU)) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
        return "recording"
    }

    private static func stopHitch() -> String {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
        func summary(_ times: [Double]) -> String {
            let sorted = times.sorted()
            guard let worst = sorted.last else { return "nothing" }
            return String(format: "worst %.1f, p99 %.1f, %d over 16.7", worst, sorted[min(sorted.count - 1, sorted.count * 99 / 100)], sorted.count { $0 > 16.7 })
        }
        return "\(turns.count) turns; elapsed ms: \(summary(turns.map(\.wall))); work ms: \(summary(turns.map(\.cpu)))"
    }
}

/// A drag without a mouse: asks the views under a point the way AppKit would.
private final class ProbeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("probe-\(UUID().uuidString)"))
    let draggingSource: Any?
    private(set) var draggingLocation = CGPoint.zero
    let count: Int
    var keepHovering = false

    init(_ urls: [URL], source: Any?) {
        draggingSource = source
        count = urls.count
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(urls as [NSURL])
    }

    var draggingDestinationWindow: NSWindow? { NSApp.windows.first }
    var draggingSourceOperationMask: NSDragOperation { draggingSource == nil ? .copy : [.copy, .move, .generic] }
    var draggedImageLocation: CGPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    /// Views without `draggingUpdated` ask for this.
    @objc(_lastDragDestinationOperation) var lastOperation: UInt = 0
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        for (i, url) in (draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [NSURL] ?? []).enumerated() {
            var stop = ObjCBool(false)
            block(NSDraggingItem(pasteboardWriter: url), i, &stop)
        }
    }

    func drop(at p: CGPoint) -> String {
        guard let window = draggingDestinationWindow, let root = window.contentView?.superview else { return "no window" }
        draggingLocation = CGPoint(x: p.x, y: window.frame.height - p.y)
        // AppKit looks for registered views by their frames, not by hit testing.
        func deepest(_ v: NSView) -> NSView? {
            guard !v.isHidden, v.bounds.contains(v.convert(draggingLocation, from: nil)) else { return nil }
            for sub in v.subviews.reversed() { if let hit = deepest(sub) { return hit } }
            return v.registeredDraggedTypes.contains(.fileURL) || v.registeredDraggedTypes.contains(.init("public.item")) ? v : nil
        }
        var tried: [String] = []
        var view = deepest(root)
        while let v = view {
            if !v.registeredDraggedTypes.isEmpty {
                let op = v.draggingEntered(self)
                lastOperation = op.rawValue
                let then = v.draggingUpdated(self)
                tried.append("\(type(of: v)) \(NSStringFromRect(v.convert(v.bounds, to: nil))) \(op.rawValue)/\(then.rawValue)")
                if !then.isEmpty {
                    if keepHovering { return "hovering \(tried)" }
                    // Views need not have all of these; AppKit asks first.
                    func has(_ s: String) -> Bool { v.responds(to: Selector((s))) }
                    let ok = (!has("prepareForDragOperation:") || v.prepareForDragOperation(self)) && v.performDragOperation(self)
                    if has("concludeDragOperation:") { v.concludeDragOperation(self) }
                    if has("draggingEnded:") { v.draggingEnded(self) }
                    return "\(tried.joined(separator: ", ")) dropped=\(ok)"
                }
                if v.responds(to: Selector(("draggingExited:"))) { v.draggingExited(self) }
            }
            view = v.superview
        }
        return "refused by \(tried)"
    }
}

extension ComicGridView {
    static weak var current: ComicGridView?
    static var firstShown = 0.0, firstComplete = 0.0, showTime = 0.0

    func noteProgress() {
        Self.current = self
        guard !comics.isEmpty, window != nil else { return }
        if Self.firstShown == 0 { Self.firstShown = LibraryProbe.uptime() }
        if Self.firstComplete == 0, cardsOnScreen.allSatisfy({ $0.image != nil }) { Self.firstComplete = LibraryProbe.uptime() }
    }

    private var cardsOnScreen: [ComicCardView] {
        subviews.compactMap { $0 as? ComicCardView }.filter { !$0.isHidden && $0.frame.intersects(visibleRect) }
    }

    var coverReport: String {
        let all = cardsOnScreen
        return "y=\(Int(visibleRect.minY)) of \(Int(frame.height)), on screen \(all.count), with cover \(all.count { $0.image != nil }), views \(subviews.count)"
    }

    func place(of i: Int) -> String {
        guard let window, comics.indices.contains(i) else { return "no card" }
        let f = convert(layout_.frame(i), to: nil)
        return String(format: "%d %d  %@", Int(f.midX), Int(window.frame.height - f.midY), comics[i].name)
    }

    func runMenu(_ i: Int, _ path: String?) -> String {
        guard let window, comics.indices.contains(i) else { return "no card" }
        let f = convert(layout_.frame(i), to: nil)
        guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: f.midX, y: f.midY), modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              var menu = menu(for: e) else { return "no menu" }
        guard let path else { return menu.items.map { $0.isSeparatorItem ? "|" : $0.title }.joined(separator: ", ") }
        let steps = path.components(separatedBy: "/")
        for (n, step) in steps.enumerated() {
            guard let item = menu.items.first(where: { $0.title == step }) else { return "no item \(step)" }
            if n == steps.count - 1 { (item as? ActionItem)?.fire() } else if let sub = item.submenu { menu = sub }
        }
        return "ran \(path)"
    }

    func probeDrop(_ from: Int, _ to: Int) -> Bool {
        let f = layout_.frame(to)
        return drop([comics[from].url], at: CGPoint(x: f.minX + 4, y: f.midY))
    }
}
#endif
