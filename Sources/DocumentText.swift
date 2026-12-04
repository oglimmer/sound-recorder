import AppKit
import SwiftUI

/// Posted by Edit > Find (⌘F, ⌘G, ⇧⌘G) and the Find button. The object is the
/// NSTextFinder.Action raw value. The document text view in the key window acts on it.
extension Notification.Name {
    static let documentFind = Notification.Name("documentFind")
}

func documentFind(_ action: NSTextFinder.Action) {
    NotificationCenter.default.post(name: .documentFind, object: action.rawValue)
}

/// The notes or the transcript on the Document page, in an AppKit text view: read-only,
/// selectable across lines, and with the macOS find bar (⌘F, ⌘G, ⇧⌘G, Esc).
struct DocumentText: NSViewRepresentable {
    let text: String
    /// true = Markdown notes, false = a plain transcript.
    let markdown: Bool
    let size: Double

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.textContainerInset = NSSize(width: 0, height: 4)
        tv.textContainer?.lineFragmentPadding = 0
        // The scroll view fills the page (scroll bar at the right edge); the text keeps a reading width.
        tv.textContainer?.widthTracksTextView = false
        context.coordinator.textView = tv
        context.coordinator.observe()
        scroll.contentView.postsFrameChangedNotifications = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        guard let tv = c.textView, c.shown != Shown(text: text, markdown: markdown, size: size) else { return }
        let sameText = c.shown?.text == text && c.shown?.markdown == markdown
        c.shown = Shown(text: text, markdown: markdown, size: size)
        let body = markdown ? markdownString(text, size: size) : transcriptString(text, size: size)
        tv.textStorage?.setAttributedString(body)
        c.fitWidth()
        if !sameText { tv.scroll(.zero) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    struct Shown: Equatable {
        var text: String
        var markdown: Bool
        var size: Double
    }

    @MainActor final class Coordinator {
        weak var textView: NSTextView?
        var shown: Shown?
        private var token: NSObjectProtocol?

        private var resizeToken: NSObjectProtocol?

        func observe() {
            token = NotificationCenter.default.addObserver(forName: .documentFind, object: nil, queue: .main) { [weak self] n in
                let raw = n.object as? Int
                MainActor.assumeIsolated { self?.find(raw.flatMap(NSTextFinder.Action.init) ?? .showFindInterface) }
            }
            resizeToken = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, let clip = n.object as? NSClipView, clip === self.textView?.enclosingScrollView?.contentView else { return }
                    self.fitWidth()
                }
            }
        }

        /// Long lines are hard to read: about 80 characters at most, less if the window is narrow.
        func fitWidth() {
            guard let tv = textView, let scroll = tv.enclosingScrollView, let size = shown?.size else { return }
            let width = max(100, min(scroll.contentSize.width - 16, size * 46))
            if tv.textContainer.map({ Double($0.size.width) }) != width {
                tv.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            }
        }

        private func find(_ action: NSTextFinder.Action) {
            guard let tv = textView, let window = tv.window, window.isKeyWindow else { return }
            // Find Next and Previous leave the focus where it is (often the find field).
            if action == .showFindInterface { window.makeFirstResponder(tv) }
            let item = NSMenuItem()
            item.tag = action.rawValue
            tv.performTextFinderAction(item)
        }

        deinit {
            for t in [token, resizeToken] { if let t { NotificationCenter.default.removeObserver(t) } }
        }
    }
}

private func paragraph(_ build: (NSMutableParagraphStyle) -> Void) -> NSParagraphStyle {
    let p = NSMutableParagraphStyle()
    build(p)
    return p
}

private func transcriptString(_ text: String, size: Double) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph { $0.lineSpacing = size * 0.25 },
    ])
}

/// The notes as styled text: the same blocks as MarkdownView, with bold, italics, code and links inside.
private func markdownString(_ text: String, size: Double) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let base = NSFont.systemFont(ofSize: size)
    let gap = size * 0.6
    func add(_ s: NSAttributedString) {
        if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
        out.append(s)
    }
    for block in markdownBlocks(text) {
        switch block {
        case .heading(let level, let t):
            let font = NSFont.systemFont(ofSize: size * [1.6, 1.35, 1.15, 1.05, 1, 1][level - 1],
                                         weight: level <= 2 ? .bold : .semibold)
            add(inline(t, font: font, style: paragraph {
                $0.paragraphSpacingBefore = out.length == 0 ? 0 : (level <= 2 ? size : size * 0.5)
                $0.paragraphSpacing = gap
            }))
        case .item(let marker, let indent, let t):
            let left = Double(indent) * size * 1.4
            let textStart = left + size * 1.6
            let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                .font: base, .foregroundColor: NSColor.secondaryLabelColor,
            ])
            line.append(inline(t, font: base, style: nil))
            line.addAttribute(.paragraphStyle, value: paragraph {
                $0.headIndent = textStart
                $0.firstLineHeadIndent = left
                $0.tabStops = [NSTextTab(textAlignment: .left, location: textStart)]
                $0.paragraphSpacing = size * 0.3
                $0.lineSpacing = size * 0.15
            }, range: NSRange(location: 0, length: line.length))
            add(line)
        case .quote(let t):
            let q = NSMutableAttributedString(attributedString: inline(t, font: base, style: paragraph {
                $0.headIndent = size * 0.9
                $0.firstLineHeadIndent = size * 0.9
                $0.paragraphSpacing = gap
            }))
            q.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: q.length))
            add(q)
        case .code(let t):
            add(NSAttributedString(string: t, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size * 0.9, weight: .regular),
                .foregroundColor: NSColor.labelColor,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.25),
                .paragraphStyle: paragraph { $0.paragraphSpacing = gap },
            ]))
        case .paragraph(let t):
            add(inline(t, font: base, style: paragraph {
                $0.lineSpacing = size * 0.2
                $0.paragraphSpacing = gap
            }))
        case .rule:
            add(NSAttributedString(string: "\u{00A0}", attributes: [
                .font: base,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: NSColor.separatorColor,
                .paragraphStyle: paragraph { $0.paragraphSpacing = gap; $0.tailIndent = 0 },
            ]))
        }
    }
    return out
}

/// One block's text with inline Markdown: **bold**, *italics*, `code`, ~~strike~~ and links.
private func inline(_ t: String, font: NSFont, style: NSParagraphStyle?) -> NSAttributedString {
    let parsed = (try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(t)
    let out = NSMutableAttributedString()
    let fm = NSFontManager.shared
    for run in parsed.runs {
        let piece = String(parsed[run.range].characters)
        var f = font
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.labelColor]
        if let intent = run.inlinePresentationIntent {
            if intent.contains(.stronglyEmphasized) { f = fm.convert(f, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { f = fm.convert(f, toHaveTrait: .italicFontMask) }
            if intent.contains(.code) { f = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular) }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        }
        if let link = run.link { attrs[.link] = link }
        attrs[.font] = f
        if let style { attrs[.paragraphStyle] = style }
        out.append(NSAttributedString(string: piece, attributes: attrs))
    }
    return out
}
