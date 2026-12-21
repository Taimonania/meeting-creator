import AppKit
import SwiftUI

struct SentenceField: NSViewRepresentable {
    let value: String
    let focusRequest: Int
    let isActive: Bool
    let onEdit: (String) -> Void
    let onFocus: (Bool) -> Void
    let onSubmit: () -> Void
    let onSend: () -> Void

    func makeNSView(context: Context) -> SentenceScrollView {
        SentenceScrollView(input: self)
    }

    func updateNSView(_ view: SentenceScrollView, context: Context) {
        view.update(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SentenceScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.metrics(at: width).visible)
    }
}

final class SentenceScrollView: NSScrollView, NSTextViewDelegate {
    private static let maxLines = 4
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))

    private var input: SentenceField
    private let storage = NSTextStorage()
    private let textLayout = NSLayoutManager()
    private let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private let placeholder = NSTextField(labelWithString: "Sprint Review morgen 13:30 mit Team Alle …")
    private let edgeMask = CAGradientLayer()
    private var overflows = false
    let editor: SentenceTextView

    init(input: SentenceField) {
        self.input = input
        storage.addLayoutManager(textLayout)
        textLayout.addTextContainer(container)
        editor = SentenceTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        editor.string = input.value
        container.lineFragmentPadding = 0

        editor.delegate = self
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isEditable = input.isActive
        editor.isSelectable = input.isActive
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = false
        editor.textContainerInset = .zero
        editor.drawsBackground = false
        editor.font = Self.font
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.setAccessibilityLabel("Satzzeile")
        editor.setAccessibilityIdentifier("meeting.sentence")
        editor.setAccessibilityPlaceholderValue(placeholder.stringValue)
        editor.onFocus = { [weak self] focused in
            DispatchQueue.main.async { [weak self] in self?.input.onFocus(focused) }
        }

        editor.onSend = { [weak self] in self?.input.onSend() }

        drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        let scroller = SentenceScroller(frame: CGRect(x: 0, y: 0, width: 12, height: 100))
        scroller.controlSize = .small
        verticalScroller = scroller
        scrollerStyle = .legacy
        hasVerticalScroller = true
        autohidesScrollers = false
        documentView = editor

        placeholder.font = Self.font
        placeholder.textColor = .placeholderTextColor
        placeholder.lineBreakMode = .byTruncatingTail
        placeholder.setAccessibilityElement(false)
        editor.addSubview(placeholder)
        placeholder.isHidden = !input.value.isEmpty
        contentView.wantsLayer = true
        edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ input: SentenceField) {
        let activeChanged = self.input.isActive != input.isActive
        let requestFocus = activeChanged || self.input.focusRequest != input.focusRequest
        self.input = input
        if activeChanged {
            if !input.isActive, let window, window.firstResponder === editor { window.makeFirstResponder(nil) }
            editor.isEditable = input.isActive
            editor.isSelectable = input.isActive
        }
        if input.value != editor.string {
            editor.string = input.value
            placeholder.isHidden = !input.value.isEmpty
            needsLayout = true
        }
        if requestFocus { focusEditor() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(focusEditor),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        if window.isKeyWindow { focusEditor() }
    }

    @objc private func focusEditor() {
        DispatchQueue.main.async { [weak self] in
            guard let self, input.isActive, let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else { return }
            if window.firstResponder !== editor { window.makeFirstResponder(editor) }
        }
    }

    func metrics(at width: CGFloat) -> (visible: CGFloat, full: CGFloat) {
        let scrollerWidth = NSScroller.scrollerWidth(for: .small, scrollerStyle: .legacy)
        return measure(textWidth: max(1, width - scrollerWidth))
    }

    private func measure(textWidth: CGFloat) -> (visible: CGFloat, full: CGFloat) {
        let width = max(1, textWidth - 2)
        if container.containerSize.width != width { container.containerSize.width = width }
        textLayout.ensureLayout(for: container)
        var lines = 0
        var visible = Self.lineHeight
        textLayout.enumerateLineFragments(forGlyphRange: textLayout.glyphRange(for: container)) { rect, _, _, _, stop in
            lines += 1
            visible = max(visible, ceil(rect.maxY))
            if lines == Self.maxLines { stop.pointee = true }
        }
        let full = max(visible, ceil(textLayout.usedRect(for: container).maxY))
        return (visible, full)
    }

    override func layout() {
        super.layout()
        resizeDocument()
    }

    private func resizeDocument() {
        let width = contentView.bounds.width
        guard width > 0 else { return }
        let measured = measure(textWidth: width)
        let overflows = measured.full > measured.visible
        if overflows != self.overflows {
            self.overflows = overflows
            (verticalScroller as? SentenceScroller)?.overflows = overflows
        }
        let size = CGSize(width: width, height: max(contentView.bounds.height, measured.full))
        if editor.frame.size != size { editor.setFrameSize(size) }
        placeholder.frame = CGRect(x: 0, y: 0, width: width, height: Self.lineHeight)
        reflectScrolledClipView(contentView)
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard clip === contentView, let layer = clip.layer else { return }
        let top = clip.bounds.minY > 0.5
        let bottom = editor.frame.maxY - clip.bounds.maxY > 0.5
        guard overflows, top || bottom, clip.bounds.height > 0 else {
            layer.mask = nil
            return
        }
        let fade = min(0.25, 9 / clip.bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = layer.bounds
        edgeMask.colors = [top ? NSColor.clear.cgColor : NSColor.black.cgColor, NSColor.black.cgColor,
                           NSColor.black.cgColor, bottom ? NSColor.clear.cgColor : NSColor.black.cgColor]
        edgeMask.locations = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
        layer.mask = edgeMask
        CATransaction.commit()
    }

    func textDidChange(_ notification: Notification) {
        placeholder.isHidden = !editor.string.isEmpty
        resizeDocument()
        if overflows { editor.scrollRangeToVisible(editor.selectedRange()) }
        input.onEdit(editor.string)
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertParagraphSeparator(_:)):
            input.onSubmit()
        case #selector(NSResponder.insertTab(_:)):
            window?.selectKeyView(following: editor)
        case #selector(NSResponder.insertBacktab(_:)):
            window?.selectKeyView(preceding: editor)
        default:
            return false
        }
        return true
    }
}

final class SentenceTextView: NSTextView {
    var onFocus: ((Bool) -> Void)?
    var onSend: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if modifiers == .command, event.keyCode == 36 || event.keyCode == 76, !hasMarkedText() {
            onSend?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocus?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocus?(false)
        return true
    }

    static func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return String(text.map { $0.isNewline ? " " : $0 })
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let text = (insertString as? NSAttributedString)?.string ?? (insertString as? String)
        super.insertText(text.map(Self.singleLine) ?? insertString, replacementRange: replacementRange)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let text = pboard.string(forType: type) else { return false }
        insertText(text, replacementRange: selectedRange())
        return true
    }

    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard isEditable, let value = accessibilityValue as? String else { return }
        insertText(value, replacementRange: NSRange(location: 0, length: string.utf16.count))
    }
}

private final class SentenceScroller: NSScroller {
    var overflows = false {
        didSet { needsDisplay = true }
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        guard overflows, isEnabled, knobProportion < 1 else { return }
        let knob = rect(for: .knob)
        let rect = NSRect(x: knob.midX - 1.5, y: knob.minY + 1, width: 3, height: max(0, knob.height - 2))
        NSColor.controlAccentColor.withAlphaComponent(0.48).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
    }
}
