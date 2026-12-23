import Core
import Foundation
import WebKit

/// Рисует схемы mermaid.js в невидимом `WKWebView` и отдаёт PDF.
///
/// Документ недоверенный: скрипты страницы выключены (скрипт mermaid живёт в отдельном
/// content world), сеть закрыта правилами и CSP, `securityLevel: strict`, навигация и окна
/// запрещены, текст схемы передаётся аргументом. Web view создаётся при первой схеме,
/// освобождается после простоя и заменяется после тайм-аута.
@MainActor
public final class MermaidRenderer: NSObject, DiagramRendering {
    /// Сторона схемы в пунктах и размер PDF, больше которых схема не показывается.
    static let maxSide: Double = 10_000
    static let maxBytes = 8 << 20

    private let scriptURL: URL?
    private let timeout: Duration
    private let idleTimeout: Duration
    private(set) var webView: WKWebView?
    private var loading: CheckedContinuation<Void, any Error>?
    /// Очередь: web view один, рисование идёт по одному.
    private var tail: Task<Void, Never>?
    private var pending = 0
    private var idle: Task<Void, Never>?

    /// - Parameter scriptURL: `mermaid.min.js`; `nil` — движка нет.
    public init(scriptURL: URL?, timeout: Duration = .seconds(10), idleTimeout: Duration = .seconds(30)) {
        self.scriptURL = scriptURL
        self.timeout = timeout
        self.idleTimeout = idleTimeout
    }

    public func render(_ text: String, theme: DiagramTheme) async throws -> DiagramImage {
        pending += 1
        idle?.cancel()
        let previous = tail
        let work = Task { () -> Result<DiagramImage, any Error> in
            await previous?.value
            do {
                try Task.checkCancellation()
                return .success(try await self.draw(text, theme: theme))
            } catch {
                return .failure(error)
            }
        }
        tail = Task { _ = await work.value }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        pending -= 1
        scheduleRelease()
        return try result.get()
    }

    public func releaseIfIdle() {
        guard pending == 0 else { return }
        idle?.cancel()
        discard()
    }

    private func scheduleRelease() {
        idle?.cancel()
        guard pending == 0, webView != nil else { return }
        let delay = idleTimeout
        idle = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.releaseIfIdle()
        }
    }

    private func discard() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
        loading?.resume(throwing: DiagramFailure.unavailable)
        loading = nil
    }

    /// Зацикленный WebContent переживает освобождение web view и продолжает занимать ядро.
    /// Публичного способа остановить его нет; без этого метода WebKit остаётся только `discard`.
    private func killContentProcess(of web: WKWebView) {
        let selector = NSSelectorFromString("_killWebContentProcessAndResetState")
        if web.responds(to: selector) { web.perform(selector) }
    }

    // MARK: - Рисование

    private func draw(_ text: String, theme: DiagramTheme) async throws -> DiagramImage {
        let web = try await preparedWebView()
        do {
            return try await limited(to: timeout) { try await self.draw(text, theme: theme, in: web) }
        } catch let failure as DiagramFailure {
            // Зависший скрипт прерывается только вместе с web view.
            if failure == .timedOut { killContentProcess(of: web) }
            if failure == .timedOut || failure == .unavailable { discard() }
            throw failure
        }
    }

    private func draw(_ text: String, theme: DiagramTheme, in web: WKWebView) async throws -> DiagramImage {
        let size: [Double]
        do {
            let value = try await web.callAsyncJavaScript(
                Self.drawScript, arguments: ["text": text, "dark": theme.isDark, "background": theme.background],
                contentWorld: .defaultClient)
            guard let numbers = value as? [Double], numbers.count == 2 else { throw DiagramFailure.unavailable }
            size = numbers
        } catch let error as WKError where error.code == .javaScriptExceptionOccurred {
            let message = error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""
            throw DiagramFailure.syntax(Self.firstLine(message))
        } catch let failure as DiagramFailure {
            throw failure
        } catch {
            throw DiagramFailure.unavailable
        }
        let width = size[0].rounded(.up), height = size[1].rounded(.up)
        guard width >= 1, height >= 1, width <= Self.maxSide, height <= Self.maxSide else {
            throw DiagramFailure.imageTooLarge
        }
        web.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let configuration = WKPDFConfiguration()
        configuration.rect = web.frame
        let pdf: Data
        do {
            // Кадр после смены размера: без него PDF берёт прежнюю раскладку.
            _ = try await web.callAsyncJavaScript(
                "await new Promise(resolve => setTimeout(resolve, 30));", contentWorld: .defaultClient)
            pdf = try await web.pdf(configuration: configuration)
            _ = try await web.callAsyncJavaScript("document.body.replaceChildren();", contentWorld: .defaultClient)
        } catch {
            throw DiagramFailure.unavailable
        }
        guard pdf.count <= Self.maxBytes else { throw DiagramFailure.imageTooLarge }
        return DiagramImage(pdf: pdf, width: width, height: height)
    }

    private static func firstLine(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return String(line.prefix(200))
    }

    private static let drawScript = """
        mermaid.initialize({
            startOnLoad: false, securityLevel: 'strict', theme: dark ? 'dark' : 'default',
            suppressErrorRendering: true,
            secure: ['secure', 'securityLevel', 'startOnLoad', 'maxTextSize', 'suppressErrorRendering', 'maxEdges'],
        });
        document.body.style.background = background;
        const host = document.createElement('div');
        document.body.replaceChildren(host);
        const {svg} = await mermaid.render('diagram', text, host);
        host.innerHTML = svg;
        const element = host.querySelector('svg');
        const box = element.viewBox.baseVal;
        element.style.maxWidth = 'none';
        element.style.display = 'block';
        element.setAttribute('width', box.width);
        element.setAttribute('height', box.height);
        await document.fonts.ready;
        return [box.width, box.height];
        """

    /// Результат `operation` или `.timedOut`; зависшую операцию не ждёт.
    private func limited<Value: Sendable>(
        to limit: Duration, _ operation: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let race = Race<Value>()
        return try await withCheckedThrowingContinuation { continuation in
            race.continuation = continuation
            let timer = Task {
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                race.finish(.failure(DiagramFailure.timedOut))
            }
            Task {
                do {
                    let value = try await operation()
                    race.finish(.success(value))
                } catch {
                    race.finish(.failure(error))
                }
                timer.cancel()
            }
        }
    }

    @MainActor
    private final class Race<Value: Sendable> {
        var continuation: CheckedContinuation<Value, any Error>?

        func finish(_ result: Result<Value, any Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    // MARK: - Web view

    private func preparedWebView() async throws -> WKWebView {
        if let webView { return webView }
        guard let scriptURL, let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            throw DiagramFailure.unavailable
        }
        let rules: WKContentRuleList
        do {
            guard
                let compiled = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "MeatProxyIDE.diagrams",
                    encodedContentRuleList: #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#)
            else { throw DiagramFailure.unavailable }
            rules = compiled
        } catch {
            // Без правил блокировки сети не рисуем.
            throw DiagramFailure.unavailable
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(rules)
        configuration.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        do {
            try await limited(to: timeout) { try await self.loadPage(in: web) }
        } catch {
            web.navigationDelegate = nil
            // Ожидающая загрузки задача не должна остаться без ответа.
            finishLoading(DiagramFailure.unavailable)
            throw DiagramFailure.unavailable
        }
        webView = web
        return web
    }

    private func loadPage(in web: WKWebView) async throws {
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:"
            web.loadHTMLString(
                "<!DOCTYPE html><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
                    + "<body style=\"margin:0\"></body>", baseURL: nil)
        }
    }

    private func finishLoading(_ error: (any Error)?) {
        if let error { loading?.resume(throwing: error) } else { loading?.resume() }
        loading = nil
    }
}

extension MermaidRenderer: WKNavigationDelegate, WKUIDelegate {
    /// Только первая загрузка пустой страницы; любые переходы запрещены.
    public func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let initial = loading != nil && navigationAction.request.url?.absoluteString == "about:blank"
        decisionHandler(initial ? .allow : .cancel)
    }

    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(nil)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishLoading(error)
    }

    public func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        finishLoading(error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { discard() }
    }
}
