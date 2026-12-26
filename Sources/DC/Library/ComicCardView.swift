import AppKit

/// What a card shows. Plain values, so a card only redraws when one of them changes.
struct CardContent: Equatable {
    var url: URL
    var title: String
    var detail: String
    var fileName: String
    var status: ReadingStatus
    var isFavorite: Bool
    var isMissing: Bool

    @MainActor
    init(_ r: ComicRecord, library: LibraryViewModel, inSeries: Bool = false) {
        url = r.url
        // Under a series header the name would only repeat itself.
        if inSeries, let number = r.title.number {
            title = [number, r.title.subtitle].compactMap { $0 }.joined(separator: " · ")
            detail = r.title.year ?? ""
        } else {
            title = r.title.series
            detail = r.title.detail
        }
        if detail.isEmpty, title == r.title.series { detail = r.format.uppercased() }
        fileName = r.url.lastPathComponent
        status = r.status
        isFavorite = library.isFavorite(url: r.url)
        isMissing = r.isMissing
    }

    var spoken: String {
        var parts = [title, detail, status.spoken].filter { !$0.isEmpty }
        if isFavorite { parts.append("favorite") }
        if isMissing { parts.append("file not available") }
        return parts.joined(separator: ", ")
    }
}

/// One comic: its cover in true proportions, standing on a common line, with
/// name, number and reading state below it. Nothing is ever drawn on the art.
final class ComicCardView: NSView {
    static let captionHeight: CGFloat = 48

    private(set) var content: CardContent?
    var index = 0
    var isSelected = false { didSet { if isSelected != oldValue { updateSelection(); setAccessibilitySelected(isSelected) } } }
    var isHovered = false { didSet { if isHovered != oldValue { caption.showsHeart = isHovered } } }
    var onPress: (() -> Void)?
    var onMenu: (() -> Void)?
    var onFavorite: (() -> Void)?

    private let shadow_ = CALayer(), cover = CALayer(), ring = CALayer(), track = CALayer(), bar = CALayer()
    private let caption = CaptionView()
    private var emptyMark: NSImageView?
    private var ticket: Int?
    private var ratio: CGFloat = GridLayout.coverRatio
    private weak var store: CoverStore?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = false
        for l in [shadow_, ring, cover, track, bar] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "backgroundColor": NSNull(),
                         "shadowPath": NSNull(), "hidden": NSNull(), "opacity": NSNull(), "borderColor": NSNull()]
            layer?.addSublayer(l)
        }
        shadow_.shadowColor = .black
        shadow_.shadowOffset = CGSize(width: 0, height: 2)
        shadow_.shadowRadius = 4
        cover.cornerRadius = 3
        cover.masksToBounds = true
        cover.contentsGravity = .resize
        cover.minificationFilter = .trilinear          // only while a size changes
        cover.borderWidth = 0.5
        ring.cornerRadius = 7
        ring.borderWidth = 3
        ring.isHidden = true
        track.cornerRadius = 1.5
        bar.cornerRadius = 1.5
        addSubview(caption)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Press to open")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// The grid handles the mouse.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: Content

    func show(_ new: CardContent, store: CoverStore) {
        let isOther = new.url != content?.url
        guard isOther || new != content else { return }
        content = new
        self.store = store
        if isOther {
            stopLoading()
            cover.contents = nil
            ratio = GridLayout.coverRatio
            if let ready = store.cachedAnySize(new.url) { put(ready, fade: false) }
        }
        caption.content = new
        toolTip = new.fileName
        setAccessibilityLabel(new.spoken)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: new.isFavorite ? "Remove from Favorites" : "Add to Favorites") { [weak self] in self?.onFavorite?(); return true },
        ])
        updateEmptyMark()
        needsLayout = true
    }

    /// Asks for the cover at the size it is shown.
    func loadCover() {
        guard let content, let store, ticket == nil else { return }
        let box = CoverStore.Box(CGSize(width: bounds.width, height: boxHeight), scale: window?.backingScaleFactor ?? 2)
        if let image, box.fits(image) || image.height >= CoverLoader.height { return }
        if let ready = store.cached(content.url, box: box) { put(ready, fade: false); return }
        let url = content.url
        ticket = store.request(url, box: box) { [weak self] image in
            guard let self, self.content?.url == url else { return }
            self.ticket = nil
            if let image { self.put(image, fade: self.cover.contents == nil) }
            self.updateEmptyMark()
        }
    }

    func stopLoading() {
        if let ticket { store?.cancel(ticket) }
        ticket = nil
    }

    func forgetCover() {
        stopLoading()
        cover.contents = nil
        loadCover()
    }

    private func put(_ image: CGImage, fade: Bool) {
        let shape = CGFloat(image.width) / CGFloat(max(image.height, 1))
        if abs(shape - ratio) > 0.0005 { ratio = shape; placeCover() }
        cover.contents = image
        if fade {
            let a = CATransition()
            a.type = .fade
            a.duration = 0.15
            cover.add(a, forKey: "fade")
        }
        updateEmptyMark()
    }

    var image: CGImage? { cover.contents.map { $0 as! CGImage } }

    private func updateEmptyMark() {
        let name: String? = content?.isMissing == true ? "externaldrive.badge.questionmark"
            : (cover.contents == nil && content.map { store?.hasNoCover($0.url) == true } == true ? "book.closed" : nil)
        cover.opacity = content?.isMissing == true ? 0.35 : 1
        guard let name else { emptyMark?.removeFromSuperview(); emptyMark = nil; return }
        let view = emptyMark ?? NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 26, weight: .regular))
        view.contentTintColor = content?.isMissing == true ? .labelColor : .tertiaryLabelColor
        if view.superview == nil { addSubview(view) }
        emptyMark = view
        needsLayout = true
    }

    // MARK: Layout

    private var boxHeight: CGFloat { bounds.height - Self.captionHeight }

    /// Where the cover stands: as large as fits, on the caption's line, flush left.
    var coverRect: CGRect {
        let box = CGSize(width: bounds.width, height: boxHeight)
        var size = CGSize(width: box.width, height: box.width / ratio)
        if size.height > box.height { size = CGSize(width: box.height * ratio, height: box.height) }
        let scale = window?.backingScaleFactor ?? 2         // whole pixels, or the picture blurs
        size = CGSize(width: (size.width * scale).rounded() / scale, height: (size.height * scale).rounded() / scale)
        return CGRect(origin: CGPoint(x: 0, y: box.height - size.height), size: size)
    }

    /// The heart in the caption, for clicks.
    var heartRect: CGRect { caption.convert(caption.heartRect, to: self) }

    override func layout() {
        super.layout()
        caption.frame = CGRect(x: 0, y: boxHeight + 10, width: bounds.width, height: Self.captionHeight - 10)
        placeCover()
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size != frame.size
        super.setFrameSize(size)
        if changed { needsLayout = true }
    }

    private func placeCover() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = coverRect
        cover.frame = r
        shadow_.frame = r
        shadow_.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: r.size), cornerWidth: 3, cornerHeight: 3, transform: nil)
        ring.frame = r.insetBy(dx: -5, dy: -5)
        track.frame = CGRect(x: r.minX, y: boxHeight + 5, width: r.width, height: 3)
        if case .inProgress(let f) = content?.status {
            bar.frame = CGRect(x: r.minX, y: boxHeight + 5, width: max(3, r.width * f), height: 3)
            bar.isHidden = false
        } else {
            bar.isHidden = true
        }
        track.isHidden = bar.isHidden
        if let emptyMark {
            let s = emptyMark.intrinsicContentSize
            emptyMark.frame = CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height)
        }
        CATransaction.commit()
    }

    private func updateSelection() {
        ring.isHidden = !isSelected
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { applyColors() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            cover.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            cover.borderColor = (dark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.14)).cgColor
            shadow_.shadowOpacity = dark ? 0.5 : 0.22
            ring.borderColor = NSColor.controlAccentColor.cgColor
            track.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            bar.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    // MARK: Accessibility

    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    override func accessibilityPerformShowMenu() -> Bool { onMenu?(); return true }
}

/// Name on one line; number, year and reading state on the next.
private final class CaptionView: NSView {
    var content: CardContent? { didSet { if content != oldValue { needsDisplay = true } } }
    var showsHeart = false { didSet { if showsHeart != oldValue { needsDisplay = true } } }

    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: 11)
    private static let percentFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    /// One line of text, drawn by Core Text: a third of the time AppKit's string drawing takes,
    /// which counts when a whole row of cards appears within one frame.
    private static func draw(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, baseline: CGFloat, width: CGFloat, in ctx: CGContext) {
        guard width > 0 else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        if CTLineGetTypographicBounds(line, nil, nil, nil) > Double(width) {
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            line = CTLineCreateTruncatedLine(line, Double(width), .end, dots) ?? line
        }
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, ctx)
    }

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsDisplay = true }
        super.setFrameSize(size)
    }

    private static func symbol(_ name: String, _ colors: NSColor..., size: CGFloat = 11) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: colors)))
    }
    private static let check = symbol("checkmark.circle.fill", .white, .controlAccentColor)
    private static let heart = symbol("heart.fill", .systemPink)
    private static let heartOutline = symbol("heart", .secondaryLabelColor)

    private var trailingWidth: CGFloat {
        switch content?.status {
        case .inProgress?: return ((content!.status.percent ?? "") as NSString).size(withAttributes: [.font: Self.percentFont]).width.rounded(.up)
        case .finished?: return 13
        default: return 0
        }
    }

    var heartRect: CGRect {
        let w = trailingWidth
        return CGRect(x: bounds.width - w - (w > 0 ? 5 : 0) - 13, y: 17, width: 13, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = content, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        Self.draw(c.title, Self.titleFont, c.isMissing ? .secondaryLabelColor : .labelColor, x: 0, baseline: 12, width: bounds.width, in: ctx)

        var right = bounds.width
        switch c.status {
        case .inProgress:
            right -= trailingWidth
            Self.draw(c.status.percent ?? "", Self.percentFont, .controlAccentColor, x: right, baseline: 28, width: trailingWidth + 1, in: ctx)
        case .finished:
            right -= 13
            Self.check?.draw(in: CGRect(x: right, y: 17.5, width: 13, height: 13), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .unread:
            break
        }
        if c.isFavorite || showsHeart {
            let r = heartRect
            (c.isFavorite ? Self.heart : Self.heartOutline)?.draw(in: CGRect(x: r.minX, y: r.minY + 1.5, width: 13, height: 11.5), from: .zero,
                                                                  operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            right = r.minX
        }
        Self.draw(c.isMissing ? "Not available" : c.detail, Self.detailFont, .secondaryLabelColor, x: 0, baseline: 28,
                  width: max(0, right - (right < bounds.width ? 4 : 0)), in: ctx)
    }
}

/// "Batman (1940)                    713 comics · 12 read", above a series.
final class SeriesHeaderView: NSView {
    struct Content: Equatable {
        var id: String, title: String, volume: String?, count: Int, finished: Int, isCollapsed: Bool
    }
    var content: Content? { didSet { if content != oldValue { update() } } }
    var onToggle: ((_ all: Bool) -> Void)?

    private let chevron = NSImageView(), title = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.lineBreakMode = .byTruncatingTail
        detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        chevron.contentTintColor = .secondaryLabelColor
        [chevron, title, detail].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func update() {
        guard let c = content else { return }
        let text = NSMutableAttributedString(string: c.title, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor])
        // "v1" says nothing a reader would miss.
        if let v = c.volume, v.first?.isNumber == true {
            text.append(NSAttributedString(string: "  (\(v))", attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        title.attributedStringValue = text
        detail.stringValue = LibraryViewModel.count(c.count) + (c.finished > 0 ? "  ·  \(c.finished.formatted()) read" : "")
        chevron.image = NSImage(systemSymbolName: c.isCollapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        setAccessibilityLabel("\(c.title)\(c.volume.map { " " + $0 } ?? ""), \(LibraryViewModel.count(c.count)), \(c.finished) read")
        setAccessibilityValue(c.isCollapsed ? 0 : 1)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let left = GridLayout.sideInset, d = ceil(detail.intrinsicContentSize.width) + 4
        chevron.frame = CGRect(x: left - 2, y: 13, width: 14, height: 18)
        detail.frame = CGRect(x: bounds.width - left - d + 2, y: 15, width: d, height: 16)
        title.frame = CGRect(x: left + 18, y: 12, width: detail.frame.minX - left - 18 - 12, height: 20)
    }

    override func mouseDown(with event: NSEvent) { onToggle?(event.modifierFlags.contains(.option)) }
    override func accessibilityPerformPress() -> Bool { onToggle?(false); return true }
}
