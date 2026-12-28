import WebKit

// Workaround: WebKit draws every page in one graphics process and kills it when it hangs, as on a machine out of
// memory. A page caught drawing then stays blank, though it answers scripts and frames, and WebKit tells the app
// nothing. The process's id is the private `_gpuProcessIdentifier`. Remove when WebKit draws such a page again.
@MainActor
final class GraphicsProcessWatch {
    private let source: any DispatchSourceProcess

    init?(of webView: WKWebView, onExit: @escaping @MainActor () -> Void) {
        let key = "_gpuProcessIdentifier"
        guard webView.responds(to: NSSelectorFromString(key)),
            let id = (webView.value(forKey: key) as? NSNumber)?.int32Value, id > 0
        else { return nil }
        source = DispatchSource.makeProcessSource(identifier: id, eventMask: .exit, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated(onExit) }
        source.resume()
    }

    isolated deinit {
        source.cancel()
    }
}
