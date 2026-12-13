import DrakkarCore
import Foundation

/// The preview page's own script and frame.
///
/// The script runs in an isolated content world; the document's scripts never run at all. It
/// swaps the rendered body in place, maps the scroll position to source lines and back, hands
/// link clicks to the app, puts the "not found" frame where an image fails and marks find matches.
enum MarkdownPreviewScript {
    /// Name of the message handler the script posts to.
    static let handler = "drakkar"
    /// URL scheme the page loads the bundled fonts from.
    static let fontScheme = "drakkar-font"
    /// URL scheme of the copy's files: `drakkar-file:///docs/logo.png`, from the copy's root.
    static let fileScheme = "drakkar-file"

    /// The URL of a folder of the copy, empty or ending with `/`, in ``fileScheme``.
    static func fileURL(_ directory: String) -> URL {
        var components = URLComponents()
        components.scheme = fileScheme
        components.host = ""
        components.path = "/" + directory
        return components.url ?? URL(filePath: "/")
    }

    /// A bundled font file and the face it is in the stylesheet.
    struct Face {
        var file: String
        var family: String
        var weight: Int
        var italic = false
    }

    /// The bundled fonts the stylesheet uses.
    static let fonts = [
        Face(file: "JetBrainsMono-Regular.ttf", family: DesignTokens.Font.mono, weight: 400),
        Face(file: "JetBrainsMono-Italic.ttf", family: DesignTokens.Font.mono, weight: 400, italic: true),
        Face(file: "JetBrainsMono-Bold.ttf", family: DesignTokens.Font.mono, weight: 700),
        Face(file: "JetBrainsMono-BoldItalic.ttf", family: DesignTokens.Font.mono, weight: 700, italic: true),
    ]

    /// The page: no script of the document runs; images come from the copy, through ``fileScheme``, or over
    /// https, media only from the copy, and nothing else loads from the network.
    ///
    /// `flush` sets the text on the page without its margins and column, over `background`: a backlog task's
    /// description reads as text under its title.
    static func page(
        body: String,
        page: MarkdownPage,
        base: URL,
        split: Bool,
        flush background: RGBA? = nil,
        style: String = ""
    ) -> String {
        let policy = [
            "default-src 'none'", "img-src \(fileScheme): data: https:", "media-src \(fileScheme):",
            "style-src 'unsafe-inline'",
            "font-src \(fontScheme):",
        ]
        let faces = fonts.map { font in
            "@font-face { font-family: \"\(font.family)\"; src: url(\"\(fontScheme):///\(font.file)\"); "
                + "font-weight: \(font.weight); font-style: \(font.italic ? "italic" : "normal"); }"
        }
        let classes = [split ? "split" : "preview", page.isEmpty ? "empty" : ""].filter { !$0.isEmpty }
        return """
            <!doctype html>
            <html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(policy.joined(separator: "; "))">
            <base href="\(MarkdownHTML.escape(base.absoluteString))">
            <style>\(faces.joined(separator: "\n"))
            \(MarkdownStylesheet.css)\(background.map(flushCSS) ?? "")\(style)</style></head>
            <body class="\(classes.joined(separator: " "))" data-lines="\(page.lineCount)">
            <div id="md-root">\(body)</div>
            <div id="md-empty"><span class="title">Nothing to preview</span>\
            <span class="hint">The file is empty; what you type shows up here.</span></div>
            </body></html>
            """
    }

    /// The rules that set the text flush with the view's edges over `background`, clear of the scroller's strip.
    private static func flushCSS(_ background: RGBA) -> String {
        "\nhtml, body { background: \(background.css); }\n#md-root, body.split #md-root { max-width: none; padding: 0 \(Int(DesignTokens.Space.s12))px 0 0; }"
    }

    /// The script, run in the app's content world when the page has loaded.
    static var source: String {
        let icon = MarkdownStylesheet.missingImageIcon.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
        return """
            (() => {
              const root = () => document.getElementById('md-root');
              const post = (message) => window.webkit.messageHandlers.\(handler).postMessage(message);
              const icon = `\(icon)`;
              let expectedTop = null;
              let hits = [];

              // Blocks with their source line and the scroll offset that puts them at the top, less
              // the column's top padding, so the first block shows at the page's start.
              const blocks = () => {
                const out = [];
                const pad = parseFloat(getComputedStyle(root()).paddingTop) || 0;
                for (const el of root().querySelectorAll('[data-line]')) {
                  const line = Number(el.dataset.line);
                  const top = el.getBoundingClientRect().top + window.scrollY - pad;
                  out.push({ line, top });
                }
                out.sort((a, b) => a.line - b.line || a.top - b.top);
                const kept = [];
                for (const b of out) {
                  const last = kept[kept.length - 1];
                  if (last && (b.line === last.line || b.top < last.top)) continue;
                  kept.push(b);
                }
                return kept;
              };
              const end = () => ({
                line: Number(document.body.dataset.lines || 1) + 1,
                top: document.documentElement.scrollHeight
              });
              const lineAt = (y) => {
                let prev = { line: 1, top: 0 }, next = end();
                for (const b of blocks()) {
                  if (b.top > y) { next = b; break; }
                  prev = b;
                }
                const span = Math.max(1, next.top - prev.top);
                const part = Math.min(1, Math.max(0, (y - prev.top) / span));
                return prev.line + part * (next.line - prev.line);
              };
              const topOf = (line) => {
                let prev = { line: 1, top: 0 }, next = end();
                for (const b of blocks()) {
                  if (b.line > line) { next = b; break; }
                  prev = b;
                }
                const span = Math.max(1, next.line - prev.line);
                return prev.top + (line - prev.line) / span * (next.top - prev.top);
              };
              const scrollTo = (y) => {
                const max = document.documentElement.scrollHeight - window.innerHeight;
                const top = Math.round(Math.max(0, Math.min(max, y)));
                if (top === Math.round(window.scrollY)) return;
                expectedTop = top;
                window.scrollTo(0, top);
              };

              const missing = (img) => {
                const path = img.dataset.mdPath || img.getAttribute('src') || '';
                const frame = document.createElement('span');
                frame.className = 'md-missing';
                frame.setAttribute('role', 'img');
                const alt = img.getAttribute('alt') || 'Image';
                const reason = 'mdExternal' in img.dataset ? 'not loaded' : 'not found';
                frame.setAttribute('aria-label', alt + ': image ' + reason);
                frame.title = reason === 'not loaded' ? path + ' could not be loaded' : path + ' is not in this copy';
                frame.innerHTML = icon;
                frame.append(alt);
                const where = document.createElement('span');
                where.className = 'md-missing-path';
                where.textContent = path + ' · ' + reason;
                frame.append(where);
                img.replaceWith(frame);
              };

              // Text nodes of the body with where each starts in the joined text.
              const textNodes = () => {
                const walker = document.createTreeWalker(root(), NodeFilter.SHOW_TEXT, {
                  acceptNode: (node) => ['STYLE', 'SCRIPT'].includes(node.parentNode.nodeName)
                    ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
                });
                const nodes = [];
                let offset = 0;
                for (let node = walker.nextNode(); node; node = walker.nextNode()) {
                  nodes.push({ node, start: offset });
                  offset += node.data.length;
                }
                return nodes;
              };
              const clearFind = () => {
                for (const mark of root().querySelectorAll('mark.md-hit')) {
                  mark.replaceWith(...mark.childNodes);
                }
                root().normalize();
                hits = [];
              };

              window.drakkar = {
                update(html, empty, lines) {
                  clearFind();
                  root().innerHTML = html;
                  document.body.classList.toggle('empty', empty);
                  document.body.dataset.lines = String(lines);
                },
                setSplit(split) {
                  document.body.classList.toggle('split', split);
                  document.body.classList.toggle('preview', !split);
                },
                setControls(rects) {
                  for (const area of document.querySelectorAll('.md-control')) area.remove();
                  for (const [x, y, width, height] of rects) {
                    const area = document.createElement('div');
                    area.className = 'md-control';
                    Object.assign(area.style, {
                      position: 'fixed', left: x + 'px', top: y + 'px', width: width + 'px',
                      height: height + 'px', cursor: 'pointer', zIndex: '2147483647',
                    });
                    document.body.appendChild(area);
                  }
                },
                scrollToLine(line) { scrollTo(topOf(line)); },
                scrollToPosition(position) {
                  window.scrollTo(0, position * (document.documentElement.scrollHeight - window.innerHeight));
                },
                topLine() { return lineAt(window.scrollY); },
                anchor(id) {
                  const target = document.getElementById(id) || document.getElementsByName(id)[0];
                  const pad = parseFloat(getComputedStyle(root()).paddingTop) || 0;
                  if (target) scrollTo(target.getBoundingClientRect().top + window.scrollY - pad);
                },
                findText() {
                  clearFind();
                  return textNodes().map((item) => item.node.data).join('');
                },
                // Wraps each [start, length] range in marks; later ranges first so earlier offsets hold.
                mark(ranges) {
                  const nodes = textNodes();
                  hits = ranges.map(() => []);
                  for (let index = ranges.length - 1; index >= 0; index--) {
                    const [start, length] = ranges[index];
                    const stop = start + length;
                    for (let n = nodes.length - 1; n >= 0; n--) {
                      const { node, start: from } = nodes[n];
                      const to = from + node.data.length;
                      if (to <= start || from >= stop) continue;
                      const head = Math.max(start, from) - from;
                      const tail = Math.min(stop, to) - from;
                      const middle = node.splitText(head);
                      middle.splitText(tail - head);
                      const mark = document.createElement('mark');
                      mark.className = 'md-hit';
                      middle.replaceWith(mark);
                      mark.append(middle);
                      hits[index].unshift(mark);
                    }
                  }
                },
                current(index) {
                  for (const mark of root().querySelectorAll('mark.md-current')) mark.classList.remove('md-current');
                  const marks = hits[index] || [];
                  for (const mark of marks) mark.classList.add('md-current');
                  if (marks[0]) {
                    const box = marks[0].getBoundingClientRect();
                    if (box.top < 0 || box.bottom > window.innerHeight) {
                      scrollTo(box.top + window.scrollY - window.innerHeight / 2);
                    }
                  }
                },
                clearFind
              };

              // The page has no scroller of its own: the app's lies over it and shows where the page is.
              let shownScroller = '';
              const reportScroller = (byUser) => {
                const whole = document.documentElement.scrollHeight;
                const max = whole - window.innerHeight;
                const proportion = whole > 0 ? window.innerHeight / whole : 1;
                const position = max > 0 ? window.scrollY / max : 0;
                const shown = `${proportion} ${position}`;
                if (shown === shownScroller && !byUser) return;
                shownScroller = shown;
                post({ kind: 'scroller', proportion, position, byUser });
              };
              new ResizeObserver(() => reportScroller(false)).observe(document.documentElement);
              window.addEventListener('resize', () => reportScroller(false), { passive: true });
              reportScroller(false);

              window.addEventListener('scroll', () => {
                if (expectedTop !== null && Math.abs(window.scrollY - expectedTop) < 2) {
                  expectedTop = null;
                  reportScroller(false);
                  return;
                }
                expectedTop = null;
                reportScroller(true);
                post({ kind: 'scroll', line: lineAt(window.scrollY) });
              }, { passive: true });
              // The pasteboard is written by the app: the page has no clipboard access of its own.
              let copiedTimer = null;
              document.addEventListener('click', (event) => {
                const button = event.target.closest && event.target.closest('button.md-copy');
                if (!button) return;
                post({ kind: 'copy', text: button.dataset.mdCopy });
                for (const other of root().querySelectorAll('.md-copy[data-state]')) delete other.dataset.state;
                button.dataset.state = 'copied';
                clearTimeout(copiedTimer);
                copiedTimer = setTimeout(() => delete button.dataset.state, 1500);
              }, true);
              document.addEventListener('click', (event) => {
                const link = event.target.closest && event.target.closest('a[href]');
                if (!link) return;
                event.preventDefault();
                const href = link.getAttribute('href');
                if (href.startsWith('#')) {
                  window.drakkar.anchor(decodeURIComponent(href.slice(1)));
                } else {
                  post({ kind: 'link', href });
                }
              }, true);
              document.addEventListener('dblclick', (event) => {
                if (event.target.closest && event.target.closest('a[href], button')) return;
                post({ kind: 'doubleClick' });
              });
              document.addEventListener('error', (event) => {
                if (event.target.tagName === 'IMG') missing(event.target);
              }, true);
              for (const img of document.images) {
                if (img.complete && img.naturalWidth === 0 && img.getAttribute('src')) missing(img);
              }
            })();
            """
    }
}
