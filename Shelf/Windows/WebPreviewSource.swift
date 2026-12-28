import WebKit

/// One reader per page. A slow volume must not hold up the next arrow key or its preview.
private actor WebPreviewReader {
    private nonisolated let queue = DispatchSerialQueue(label: "dev.keimvm.Shelf.preview", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let page: WebPreviewFile
    private let folders: [PreviewFolder]
    private var remaining = 48 * 1024 * 1024

    init(page: WebPreviewFile, folders: [PreviewFolder]) {
        self.page = page
        self.folders = folders
    }

    func read(_ url: URL) throws -> WebPreviewFile.Resource {
        try Task.checkCancellation()
        let result = try page.read(url, folders: folders, remaining: remaining)
        remaining -= result.data.count
        return result
    }
}

/// The web process receives bytes, never a file URL or a sandbox grant.
@MainActor
final class WebPreviewSource: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
    private let page: WebPreviewFile
    private let reader: WebPreviewReader
    private var pending: [ObjectIdentifier: (task: any WKURLSchemeTask, work: Task<Void, Never>)] = [:]
    private var requestCount = 0
    private var resourcesExpired = false
    private var stopped = false
    var onFailure: ((WebPreviewFile.Failure, _ isPage: Bool) -> Void)?
    var onLink: ((URL?) -> Void)?

    init(page: WebPreviewFile, folders: [PreviewFolder]) {
        self.page = page
        reader = WebPreviewReader(page: page, folders: folders)
    }

    func stop() {
        stopped = true
        pending.values.forEach { $0.work.cancel() }
        pending.removeAll()
    }

    /// End slow subrequests in time for WebKit to finish layout and show the document itself.
    func expireResources() {
        resourcesExpired = true
        for (id, entry) in pending where entry.task.request.url != page.url {
            guard let active = pending.removeValue(forKey: id) else { continue }
            active.work.cancel()
            active.task.didFailWithError(URLError(.timedOut))
            onFailure?(.unavailable, false)
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard !stopped, let url = task.request.url else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        // The initial navigation is the only request allowed to read the main file.
        let isPage = url == page.url
        guard isPage ? requestCount == 0 : (requestCount <= 256 && !resourcesExpired) else {
            task.didFailWithError(URLError(.resourceUnavailable))
            onFailure?(.unavailable, false)
            return
        }
        requestCount += 1
        let id = ObjectIdentifier(task)
        let work = Task { [weak self, reader] in
            let resource: WebPreviewFile.Resource
            do {
                resource = try await reader.read(url)
            } catch {
                guard let self, pending.removeValue(forKey: id) != nil else { return }
                task.didFailWithError(URLError(.resourceUnavailable))
                onFailure?(error as? WebPreviewFile.Failure ?? .unavailable, isPage)
                return
            }
            // WebKit throws an exception on *any* reply after stop, including an error.
            guard let self, pending.removeValue(forKey: id) != nil else { return }
            var type = resource.mimeType
            if let encoding = resource.encoding { type += "; charset=" + encoding }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                "Content-Type": type,
                "Content-Length": String(resource.data.count),
                "Content-Security-Policy": Self.policy,
                "X-DNS-Prefetch-Control": "off",
                "X-Content-Type-Options": "nosniff",
                "Cache-Control": "no-store",
            ])!
            task.didReceive(response)
            if !resource.data.isEmpty { task.didReceive(resource.data) }
            task.didFinish()
        }
        pending[id] = (task, work)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        pending.removeValue(forKey: ObjectIdentifier(task))?.work.cancel()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !stopped, message.frameInfo.isMainFrame, let value = message.body as? String else { return }
        onLink?(Self.browserLink(value))
    }

    /// WebKit leaves e.g. [] and | in a query. Escape the path and query without changing the
    /// authority or double-escaping % sequences that WebKit already encoded.
    static func browserLink(_ href: String) -> URL? {
        if let url = ShelfItem.webURL(href) { return url }
        guard let scheme = href.range(of: "://"), let slash = href[scheme.upperBound...].firstIndex(of: "/") else {
            return nil
        }
        let suffix = href[slash...].replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression)
        let allowed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "%#"))
        guard let rest = suffix.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return ShelfItem.webURL(String(href[..<slash]) + rest)
    }

    private static let policy = """
        default-src 'none'; base-uri 'none'; form-action 'none'; \
        img-src okineko-preview: data:; style-src 'unsafe-inline' okineko-preview: data:; \
        font-src okineko-preview: data:
        """

    // A navigation delegate alone is too late to prevent speculative connections on clicks (§74).
    // Only our isolated world can send the link to the app. Nothing supplied by the page runs.
    private static let controls = #"""
        for (const type of ['mousedown', 'click', 'auxclick', 'dragstart', 'contextmenu', 'submit']) {
            window.addEventListener(type, event => {
                const path = event.composedPath();
                const link = path.find(node => node.localName === 'a' || node.localName === 'area');
                if (type === 'mousedown' && !link) return;
                if (type === 'click' && !link &&
                    path.find(node => node.matches?.('summary, input, label, select, button'))?.localName === 'summary') return;
                event.preventDefault();
                if (!link || type !== 'click' || !event.isTrusted || event.button !== 0) return;
                const value = link.getAttribute('href') ?? link.getAttribute('xlink:href');
                if (!value) return;
                if (value.startsWith('#')) {
                    let id = value.slice(1);
                    try { id = decodeURIComponent(id); } catch {}
                    const target = document.getElementById(id) ?? document.getElementsByName(id)[0];
                    if (target) target.scrollIntoView();
                    else if (!id || id.toLowerCase() === 'top') window.scrollTo(0, 0);
                    return;
                }
                const url = URL.parse(value, document.baseURI);
                if (!url) return window.webkit.messageHandlers.openLink.postMessage('');
                if (url.protocol === 'https:' || url.protocol === 'http:')
                    window.webkit.messageHandlers.openLink.postMessage(url.href);
            }, true);
        }
        document.addEventListener('DOMContentLoaded', () => {
            const root = document.documentElement;
            if (!(root instanceof SVGSVGElement)) return;
            if (!root.hasAttribute('viewBox')) {
                const w = root.width.baseVal, h = root.height.baseVal;
                if (w.unitType === SVGLength.SVG_LENGTHTYPE_PERCENTAGE ||
                    h.unitType === SVGLength.SVG_LENGTHTYPE_PERCENTAGE || w.value <= 0 || h.value <= 0) return;
                root.setAttribute('viewBox', '0 0 ' + w.value + ' ' + h.value);
            }
            root.style.width = root.style.height = '100%';
        });
        """#

    private static var rules: WKContentRuleList?

    func configuration() async throws -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        config.writingToolsBehavior = .none
        config.setURLSchemeHandler(self, forURLScheme: WebPreviewFile.scheme)
        let content = config.userContentController
        content.add(self, contentWorld: .defaultClient, name: "openLink")
        content.addUserScript(WKUserScript(source: Self.controls, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false, in: .defaultClient))
        if Self.rules == nil {
            let json = #"""
                [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
                 {"trigger":{"url-filter":"^okineko-preview:"},"action":{"type":"ignore-previous-rules"}},
                 {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]
                """#
            Self.rules = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "OkinekoPreview", encodedContentRuleList: json)
        }
        guard let rules = Self.rules else { throw WebPreviewFile.Failure.unavailable }
        content.add(rules)
        return config
    }
}
