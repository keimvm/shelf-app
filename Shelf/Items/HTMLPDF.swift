import WebKit

/// A screen rendering. Only a separate, explicit request may run the document's scripts.
/// No window, print panel, file URL or temporary PDF is needed.
@MainActor
final class HTMLPDF: NSObject, WKNavigationDelegate {
    struct Capture: Sendable {
        // Bytes already read count against the selection's budget even if layout fails.
        let pages: Result<[Data], any Error>
        let bytesRead: Int
        let missingResources: Bool
        let scriptFailed: Bool
    }

    private let page: WebPreviewFile
    private let source: WebPreviewSource
    private var web: WKWebView?
    private var work: Task<Void, Never>?
    private var pending: CheckedContinuation<Result<[Data], any Error>, Never>?
    private var missingResources = false
    private var scriptFailed = false
    private var strips: [Data] = []
    private var remaining = FormBudget.fileLimit

    init(page: WebPreviewFile, folders: [PreviewFolder], limit: Int, runsScripts: Bool = false) {
        self.page = page
        source = WebPreviewSource(page: page, folders: folders, limit: limit, runsScripts: runsScripts)
    }

    func render(clock: MainClock = MainClock()) async -> Capture {
        let resources = clock.after(4) { [weak source] in source?.expireResources() }
        let timeout = clock.after(6) { [weak self] in self?.fail(.problem(.unanswered)) }
        defer {
            resources.cancel()
            timeout.cancel()
            work?.cancel()
            source.stop()
            web?.navigationDelegate = nil
            web?.stopLoading()
            web = nil
        }
        source.onFailure = { [weak self] failure, isPage in
            if isPage {
                self?.fail(failure == .tooLarge ? .tooLarge : .damaged)
            } else {
                self?.missingResources = true
            }
        }
        let pages = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = continuation
                work = Task {
                    do {
                        let config = try await source.configuration()
                        guard !Task.isCancelled else { return }
                        if source.runsScripts {
                            config.userContentController.addUserScript(WKUserScript(
                                source: Self.watchScripts, injectionTime: .atDocumentStart,
                                forMainFrameOnly: true, in: .defaultClient))
                        }
                        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 720, height: 1018), configuration: config)
                        web = view
                        view.navigationDelegate = self
                        if source.runsScripts { view.setAllMediaPlaybackSuspended(true, completionHandler: nil) }
                        view.load(URLRequest(url: page.url))
                    } catch { fail(.damaged) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
        return Capture(pages: pages, bytesRead: source.bytesRead, missingResources: missingResources,
                       scriptFailed: scriptFailed)
    }

    private func finish(_ result: Result<[Data], any Error>) {
        pending?.resume(returning: result)
        pending = nil
    }

    private func fail(_ reason: FormOmission) { finish(.failure(reason)) }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        source.policy(for: action)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(.damaged) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(.damaged)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail(.damaged) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A script can stop responding even after navigation finishes. Neither callback should
        // keep the web view alive once the user cancels or the deadline expires.
        let arguments: [String: Any] = ["limit": PDFProduct.pageLimit, "runsScripts": source.runsScripts]
        webView.callAsyncJavaScript(Self.layout, arguments: arguments, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, pending != nil else { return }
            guard case .success(let value) = result, let layout = value as? [String: Any],
                  let sizes = layout["sizes"] as? [Int] else { return fail(.damaged) }
            scriptFailed = layout["scriptFailed"] as? Bool == true
            guard let width = sizes.first, sizes.count > 1 else { return fail(.tooLarge) }
            capture(width: width, top: 0, bottoms: sizes.dropFirst())
        }
    }

    private func capture(width: Int, top: Int, bottoms: ArraySlice<Int>) {
        guard let bottom = bottoms.first else { return finish(.success(strips)) }
        let config = WKPDFConfiguration()
        config.rect = CGRect(x: 0, y: top, width: width, height: bottom - top)
        web?.createPDF(configuration: config) { [weak self] result in
            guard let self, pending != nil else { return }
            guard case .success(let data) = result else { return fail(.damaged) }
            guard data.count <= remaining else { return fail(.tooLarge) }
            remaining -= data.count
            strips.append(data)
            capture(width: width, top: bottom, bottoms: bottoms.dropFirst())
        }
    }

    // Keep only the fact that execution failed, never an exception, script text or URL.
    private static let watchScripts = """
        window.addEventListener('error', event => {
            if (event.target === window || event.target instanceof HTMLScriptElement) globalThis.scriptFailed = true;
        }, true);
        window.addEventListener('unhandledrejection', () => { globalThis.scriptFailed = true; });
        window.addEventListener('securitypolicyviolation', event => {
            if (event.effectiveDirective.startsWith('script-src')) globalThis.scriptFailed = true;
        });
        """

    // Measure after fonts and lazy images have loaded. Capture adjacent strips of the original layout,
    // moving a cut up to the start of a text line or image when it fits on the next sheet.
    private static let layout = """
        if (runsScripts) {
            // Canvas draws do not fire DOM mutation events. Give charts a bounded interval
            // after load, including their first second of animation, before measuring.
            await new Promise(resolve => setTimeout(resolve, 1200));
        }
        const images = Array.from(document.images);
        for (const image of images) image.loading = 'eager';
        await Promise.allSettled(images.map(image => image.decode()));
        await document.fonts.ready;
        const root = document.scrollingElement || document.documentElement;
        const width = Math.max(innerWidth, root.scrollWidth);
        const height = Math.max(innerHeight, root.scrollHeight);
        const sheet = Math.floor(width * innerHeight / innerWidth);
        const result = sizes => ({ sizes, scriptFailed: runsScripts && globalThis.scriptFailed === true });
        if (width > 8192 || height > sheet * limit) return result([]);
        if (height <= sheet) return result([width, height]);

        const lines = [];
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const range = document.createRange();
        for (let node; node = walker.nextNode();) {
            range.selectNodeContents(node);
            for (const rect of range.getClientRects())
                if (rect.height > 0 && rect.height < sheet) lines.push(rect);
        }
        for (const image of root.querySelectorAll('img, svg, canvas')) {
            const rect = image.getBoundingClientRect();
            if (rect.height > 0 && rect.height < sheet) lines.push(rect);
        }
        lines.sort((a, b) => a.top - b.top);
        const sizes = [width];
        let next = 0;
        for (let top = 0; top < height;) {
            if (sizes.length > limit) return result([]);
            let bottom = Math.min(top + sheet, height);
            while (next < lines.length && lines[next].top < bottom) {
                const line = lines[next++];
                if (line.bottom > bottom && Math.floor(line.top) > top) bottom = Math.floor(line.top);
            }
            sizes.push(bottom);
            top = bottom;
        }
        return result(sizes);
        """
}
