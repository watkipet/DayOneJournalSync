import AppKit

@MainActor
final class MergeWindow: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private let window: NSWindow
    private let conflict: TextConflict
    private let dayOne = NSTextView()
    private let draft = NSTextView()
    private let apple = NSTextView()
    private let stage = NSButton(title: "Stage Merge", target: nil, action: nil)
    private var result: String?

    init(title: String, conflict: TextConflict) {
        self.conflict = conflict
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 560),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.minSize = NSSize(width: 780, height: 360)
        window.delegate = self
        window.isReleasedWhenClosed = false
        build()
    }

    func run() -> String? {
        NSApplication.shared.activate()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.runModal(for: window)
        window.orderOut(nil)
        return result
    }

    private func build() {
        let content = NSView()
        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .width
        outer.spacing = 12
        outer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            outer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            outer.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            outer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])

        let instructions = conflict.base == nil
            ? "There is no common version yet. Pick or combine text from the two copies."
            : "The draft starts with the last matching text. Changed lines are highlighted in the two copies."
        let label = NSTextField(wrappingLabelWithString: instructions)
        label.textColor = .secondaryLabelColor
        outer.addArrangedSubview(label)

        let panes = NSStackView()
        panes.orientation = .horizontal
        panes.alignment = .height
        panes.distribution = .fillEqually
        panes.spacing = 12
        panes.setContentHuggingPriority(.defaultLow, for: .vertical)
        outer.addArrangedSubview(panes)
        panes.heightAnchor.constraint(greaterThanOrEqualToConstant: 230).isActive = true

        addPane("Day One", text: dayOne, value: conflict.dayOne, editable: false, to: panes, actions: [
            button("Use Copy", #selector(useDayOne)), button("Insert Selection", #selector(insertDayOne)),
        ])
        addPane("Merged Draft", text: draft, value: conflict.base ?? "", editable: true, to: panes, actions: [])
        addPane("Apple Journal", text: apple, value: conflict.apple, editable: false, to: panes, actions: [
            button("Use Copy", #selector(useApple)), button("Insert Selection", #selector(insertApple)),
        ])
        draft.delegate = self
        if let base = conflict.base {
            highlight(dayOne, comparedWith: base)
            highlight(apple, comparedWith: base)
        }

        let footer = NSStackView()
        let notice = NSTextField(labelWithString: "Staging saves the merged body for review before either app is edited.")
        notice.textColor = .secondaryLabelColor
        notice.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancel = button("Cancel", #selector(cancelMerge))
        cancel.keyEquivalent = "\u{1b}"
        stage.target = self
        stage.action = #selector(stageMerge)
        stage.isEnabled = false
        footer.addArrangedSubview(notice)
        footer.addArrangedSubview(cancel)
        footer.addArrangedSubview(stage)
        outer.addArrangedSubview(footer)
        window.contentView = content
    }

    private func addPane(_ title: String, text: NSTextView, value: String, editable: Bool,
                         to panes: NSStackView, actions: [NSButton]) {
        let pane = NSStackView()
        pane.orientation = .vertical
        pane.alignment = .width
        pane.spacing = 8
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        pane.addArrangedSubview(label)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        text.isRichText = false
        text.isEditable = editable
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 7, height: 8)
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = value
        scroll.documentView = text
        pane.addArrangedSubview(scroll)

        let bar = NSStackView(views: actions)
        bar.distribution = .fillEqually
        bar.heightAnchor.constraint(equalToConstant: 26).isActive = true
        pane.addArrangedSubview(bar)
        panes.addArrangedSubview(pane)
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func highlight(_ view: NSTextView, comparedWith base: String) {
        let lines = view.string.components(separatedBy: "\n")
        let original = base.components(separatedBy: "\n")
        guard lines.count <= 2_000, original.count <= 2_000 else { return }
        let changed = Set(lines.difference(from: original).insertions.compactMap { change -> Int? in
            if case let .insert(offset, _, _) = change { return offset }
            return nil
        })
        var offset = 0
        for (index, line) in lines.enumerated() {
            let length = line.utf16.count + (index < lines.count - 1 ? 1 : 0)
            if changed.contains(index), length > 0 {
                view.textStorage?.addAttribute(.backgroundColor, value: NSColor.systemOrange.withAlphaComponent(0.19),
                                               range: NSRange(location: offset, length: length))
            }
            offset += length
        }
    }

    private func use(_ text: NSTextView) {
        draft.string = text.string
        stage.isEnabled = true
        window.makeFirstResponder(draft)
    }

    private func insert(_ text: NSTextView) {
        let selection = text.selectedRange()
        guard selection.length > 0, let range = Range(selection, in: text.string) else {
            NSSound.beep()
            return
        }
        draft.insertText(String(text.string[range]), replacementRange: draft.selectedRange())
        stage.isEnabled = true
        window.makeFirstResponder(draft)
    }

    func textDidChange(_ notification: Notification) { stage.isEnabled = true }
    @objc private func useDayOne() { use(dayOne) }
    @objc private func useApple() { use(apple) }
    @objc private func insertDayOne() { insert(dayOne) }
    @objc private func insertApple() { insert(apple) }
    @objc private func cancelMerge() { NSApplication.shared.stopModal() }
    @objc private func stageMerge() {
        result = draft.string
        NSApplication.shared.stopModal()
    }
    func windowWillClose(_ notification: Notification) { NSApplication.shared.stopModal() }
}
