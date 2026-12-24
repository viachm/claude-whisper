import AppKit
import ImageIO
import SwiftUI

/// Screenshots under a transcript line: small, in a row, each opening the viewer; the pointer on
/// one shows a trash button in its corner.
@available(macOS 26.0, *)
struct ShotStrip: View {
    let shots: [NoteShot]
    let url: (NoteShot) -> URL?
    let open: (NoteShot) -> Void
    let delete: (NoteShot) -> Void

    var body: some View {
        ShotFlow(spacing: 8) {
            ForEach(shots) { shot in
                if let url = url(shot) {
                    ShotThumbnail(url: url, time: shot.time, open: { open(shot) }, delete: { delete(shot) })
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Lays its views out in rows, wrapping to the next row when one is full.
struct ShotFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var y: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.items.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

@available(macOS 26.0, *)
private struct ShotThumbnail: View {
    static let height: CGFloat = 72
    let url: URL
    let time: Double
    let open: () -> Void
    let delete: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Color.primary.opacity(0.06).frame(width: Self.height * 16 / 9)
                }
            }
            .frame(height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .help("Screenshot at \(NoteTakerView.elapsed(time))")
        .overlay(alignment: .bottomTrailing) {
            if hovering {
                Button(action: delete) {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.black.opacity(0.6)))
                }
                .buttonStyle(.plain)
                .help("Delete this screenshot")
                .padding(4)
            }
        }
        .onHover { hovering = $0 }
        .task(id: url) { image = await ShotImages.thumbnail(url) }
    }
}

/// Thumbnails, decoded small once and kept: a long note doesn't hold its full images in memory.
@MainActor
enum ShotImages {
    private static let cache = NSCache<NSURL, NSImage>()

    static func thumbnail(_ url: URL) async -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        // Twice the thumbnail's height (Retina), wide enough for a 16:9 screenshot.
        let side = 72 * 2 * 16 / 9
        let image = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        guard let image else { return nil }
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        cache.setObject(thumbnail, forKey: url as NSURL)
        return thumbnail
    }
}

/// A screenshot shown large over the note's window, zoomable, with the note's others a key
/// press away.
@available(macOS 26.0, *)
struct ShotViewer: View {
    @ObservedObject var taker: NoteTaker
    @ObservedObject var player: NotePlayer
    @Binding var current: UUID?
    @State private var image: NSImage?
    /// 1 = the whole screenshot fits.
    @State private var zoom: CGFloat = 1

    private var shots: [NoteShot] { (taker.note?.shots ?? []).sorted { $0.time < $1.time } }
    private var index: Int? { shots.firstIndex { $0.id == current } }
    private var shot: NoteShot? { index.map { shots[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let shot {
                    Text(NoteTakerView.elapsed(shot.time)).monospacedDigit()
                    if let window = shot.window {
                        Text(window).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button { current = nil } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
            }
            // Room for the window's buttons on the left.
            .padding(.leading, 78)
            .padding(.trailing, 12)
            .frame(height: 38)
            ZoomableImage(image: image, zoom: $zoom) { current = nil }
            HStack(spacing: 12) {
                Button { go(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled((index ?? 0) == 0)
                    .help("Previous (←)")
                if let index { Text("\(index + 1) of \(shots.count)").monospacedDigit() }
                Button { go(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled((index ?? shots.count) >= shots.count - 1)
                    .help("Next (→)")
                Divider().frame(height: 14)
                Button { zoom = max(ZoomableImage.minZoom, zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .keyboardShortcut("-")
                    .disabled(zoom <= ZoomableImage.minZoom + 0.001)
                    .help("Zoom Out (⌘−)")
                Button { zoom = 1 } label: { Text("\(Int((zoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 40) }
                    .keyboardShortcut("0")
                    .help("Fit (⌘0)")
                Button { zoom = min(ZoomableImage.maxZoom, zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .keyboardShortcut("=")
                    .disabled(zoom >= ZoomableImage.maxZoom - 0.001)
                    .help("Zoom In (⌘+)")
                Spacer(minLength: 8)
                if let shot, player.hasAudio, !taker.isRecording {
                    Button {
                        player.play(fromNoteTime: shot.time)
                        current = nil
                    } label: { Image(systemName: "play.fill") }
                        .help("Play from here")
                }
                Button { if let shot, let url = taker.shotURL(shot) { NSWorkspace.shared.open(url) } } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .help("Open in Preview")
                Button(role: .destructive) { delete() } label: { Image(systemName: "trash") }
                    .help("Delete Screenshot")
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13))
        .background(.ultraThinMaterial)
        .task(id: current) {
            zoom = 1
            guard let shot, let url = taker.shotURL(shot) else { return image = nil }
            image = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: url) }.value
        }
        .onChange(of: index == nil) { if index == nil { current = nil } }
    }

    private func go(_ step: Int) {
        guard let index, shots.indices.contains(index + step) else { return }
        current = shots[index + step].id
    }

    private func delete() {
        guard let index, let id = current else { return }
        let rest = shots.filter { $0.id != id }
        taker.deleteShot(id)
        current = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
    }
}

/// An image fitted to its space, zoomed by pinching, double-clicking or `zoom`, and panned by
/// scrolling when larger than it. A click beside the image calls `clickOutside`.
struct ZoomableImage: NSViewRepresentable {
    static let minZoom: CGFloat = 1
    static let maxZoom: CGFloat = 8
    let image: NSImage?
    @Binding var zoom: CGFloat
    var clickOutside: () -> Void = {}

    /// The zoom last set from here or reported by the view: only a different `zoom` (the
    /// buttons) is applied. The view is updated whenever the note's window is (several times a
    /// second while the audio plays), and applying a `zoom` it hasn't caught up with yet would
    /// undo a pinch in progress.
    final class Coordinator { var zoom: CGFloat = 1 }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.minMagnification = Self.minZoom
        view.maxMagnification = Self.maxZoom
        return view
    }

    func updateNSView(_ view: ZoomScrollView, context: Context) {
        let coordinator = context.coordinator
        view.onZoom = { reported in
            coordinator.zoom = reported
            zoom = reported
        }
        view.onClickOutside = clickOutside
        if view.show(image) { coordinator.zoom = 1 }
        guard abs(coordinator.zoom - zoom) > 0.001 else { return }
        coordinator.zoom = zoom
        if abs(view.magnification - zoom) > 0.001 {
            let visible = view.contentView.bounds
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                view.animator().setMagnification(zoom, centeredAt: NSPoint(x: visible.midX, y: visible.midY))
            }
        }
    }
}

final class ZoomScrollView: NSScrollView {
    private let imageView = NSImageView()
    var onZoom: ((CGFloat) -> Void)?
    var onClickOutside: (() -> Void)?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        contentView = CenteredClipView()
        contentView.drawsBackground = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.isEditable = false
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 8
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        imageView.shadow = shadow
        documentView = imageView
        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleClick.numberOfClicksRequired = 2
        imageView.addGestureRecognizer(doubleClick)
        (contentView as? CenteredClipView)?.onClick = { [weak self] in self?.onClickOutside?() }
        NotificationCenter.default.addObserver(self, selector: #selector(magnified), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// True when it is another image (shown whole again).
    @discardableResult func show(_ image: NSImage?) -> Bool {
        guard imageView.image !== image else { return false }
        imageView.image = image
        magnification = 1
        fit()
        return true
    }

    override func layout() {
        super.layout()
        fit()
    }

    /// At zoom 1 the image fills the view's width or height, keeping its shape.
    private func fit() {
        let space = contentView.frame.size
        guard let size = imageView.image?.size, size.width > 0, size.height > 0, space.width > 0, space.height > 0 else {
            imageView.setFrameSize(contentView.frame.size)
            return
        }
        let scale = min(space.width / size.width, space.height / size.height)
        let fitted = NSSize(width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down))
        if imageView.frame.size != fitted { imageView.setFrameSize(fitted) }
    }

    @objc private func magnified() { onZoom?(magnification) }

    /// Double-click: zoom in on the point clicked, or back to fit.
    @objc private func toggleZoom(_ recognizer: NSClickGestureRecognizer) {
        let target: CGFloat = magnification > 1.01 ? 1 : 2.5
        let point = recognizer.location(in: imageView)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().setMagnification(target, centeredAt: point)
        }
        onZoom?(target)
    }
}

/// Keeps the image in the middle while it is smaller than the view, and reports clicks on the
/// space around it (clicks on the image go to the image).
private final class CenteredClipView: NSClipView {
    var onClick: (() -> Void)?

    private var pressed = false

    override func mouseDown(with event: NSEvent) { pressed = event.clickCount == 1 }

    override func mouseUp(with event: NSEvent) {
        if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        pressed = false
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}
