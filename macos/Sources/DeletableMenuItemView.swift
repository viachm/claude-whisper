import AppKit

/// A note or a dictation in the menu bar's Notes and History menus: its text, and below it in
/// grey when it was. While the pointer is on it, a trash button shows on the right; clicked, it
/// turns into a red "Delete", and a second click deletes it (the menu stays open, the row goes).
/// A click anywhere else opens (or pastes) it.
final class DeletableMenuItemView: NSView {
    static let height: CGFloat = 40
    private static let leading: CGFloat = 21
    private static let trailing: CGFloat = 10
    private static let inset: CGFloat = 5

    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private let trash = NSButton()
    private let open: () -> Void
    private let delete: (() -> Void)?
    private var confirming = false
    /// The trash button's help: what it deletes.
    private let deleteHelp: String

    /// `delete` nil: it can't be deleted from here (a note recording).
    init(title: String, detail: String, deleteHelp: String, open: @escaping () -> Void, delete: (() -> Void)?) {
        self.open = open
        self.delete = delete
        self.deleteHelp = deleteHelp
        titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .menuFont(ofSize: 0)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = .menuFont(ofSize: NSFont.smallSystemFontSize + 1)
        detailLabel.lineBreakMode = .byTruncatingTail
        let textWidth = max(titleLabel.intrinsicContentSize.width, detailLabel.intrinsicContentSize.width)
        let width = min(max(textWidth + Self.leading + 64, 240), 440)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        autoresizingMask = [.width]

        trash.bezelStyle = .inline
        trash.isBordered = false
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete")
        trash.imagePosition = .imageOnly
        trash.target = self
        trash.action = #selector(trashClicked)
        trash.toolTip = deleteHelp
        trash.isHidden = true

        for view in [titleLabel, detailLabel, trash] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trash.leadingAnchor, constant: -8),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trash.leadingAnchor, constant: -8),
            trash.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailing - Self.inset),
            trash.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel("\(title), \(detail)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var highlighted: Bool { enclosingMenuItem?.isHighlighted ?? false }

    override func viewWillDraw() {
        super.viewWillDraw()
        let on = highlighted
        if !on, confirming { setConfirming(false) }
        trash.isHidden = !on || delete == nil
        titleLabel.textColor = on ? .selectedMenuItemTextColor : .labelColor
        detailLabel.textColor = on ? NSColor.selectedMenuItemTextColor.withAlphaComponent(0.75) : .secondaryLabelColor
        trash.contentTintColor = confirming ? .white : on ? .selectedMenuItemTextColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        guard highlighted else { return }
        let rect = bounds.insetBy(dx: Self.inset, dy: 0)
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
    }

    override func mouseUp(with event: NSEvent) {
        // The trash button takes its own clicks; anywhere else opens the note.
        // Close the whole menu, not just this submenu: while the menu bar menu tracks, it takes the
        // keystrokes, so a paste would go to it instead of the app. Act once tracking has ended
        // (the run loop is back in its default mode), as a menu item's action would.
        guard var menu = enclosingMenuItem?.menu else { return }
        while let parent = menu.supermenu { menu = parent }
        menu.cancelTracking()
        let open = open
        RunLoop.main.perform(inModes: [.default]) { open() }
    }

    @objc private func trashClicked() {
        guard let delete else { return }
        guard confirming else { return setConfirming(true) }
        let item = enclosingMenuItem
        delete()
        item?.menu?.removeItem(item!)
    }

    private func setConfirming(_ on: Bool) {
        confirming = on
        if on {
            trash.image = nil
            trash.imagePosition = .noImage
            trash.attributedTitle = NSAttributedString(string: "Delete", attributes: [
                .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
            ])
            trash.isBordered = true
            trash.bezelStyle = .push
            trash.bezelColor = .systemRed
            trash.controlSize = .small
            trash.toolTip = "Click again to delete"
        } else {
            trash.attributedTitle = NSAttributedString(string: "")
            trash.isBordered = false
            trash.bezelStyle = .inline
            trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete")
            trash.imagePosition = .imageOnly
            trash.toolTip = deleteHelp
        }
        needsDisplay = true
    }
}
