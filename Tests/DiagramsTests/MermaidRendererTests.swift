import Core
import Foundation
import Testing
import WebKit

@testable import Diagrams

private let repository = URL(filePath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
private let script = repository.appending(path: "Support/Mermaid/mermaid.min.js")
private let light = DiagramTheme(isDark: false, background: "#FFFFFF")
private let dark = DiagramTheme(isDark: true, background: "#1E1F22")

private let flowchart = """
%%{init: {"flowchart": {"wrappingWidth": 420}}}%%
flowchart TB
    A["🏦 Витрина магазина"] -->|"POST /api/items<br/>Bearer"| B
    subgraph S["⚙️ сервис без состояния"]
        B(["📥 приём запроса"]) --> C{"есть запись?"}
        C -.->|"нет"| D[("💾 таблица заказов")]
    end
    classDef ext fill:#E6E6FA,stroke:#333,stroke-width:2px,color:darkblue
    class A ext
"""

private let sequence = """
sequenceDiagram
    participant A as 🏦 Клиент
    participant B as ⚙️ шлюз
    A->>B: запрос
    par Склад, таймаут 5 с
        B->>B: проверка
    and Оплата
        B--xA: таймаут
    end
    Note over A,B: повторит позже
"""

@MainActor
@Suite(.serialized) struct MermaidRendererTests {
    private let renderer = MermaidRenderer(scriptURL: script)

    private func isPDF(_ data: Data) -> Bool { data.starts(with: Data("%PDF".utf8)) }

    @Test func drawsFlowchartAndSequenceAsVector() async throws {
        #expect(renderer.webView == nil)
        for text in [flowchart, sequence] {
            for theme in [light, dark] {
                let image = try await renderer.render(text, theme: theme)
                #expect(isPDF(image.pdf))
                #expect(image.width > 100 && image.height > 100)
            }
        }
        #expect(renderer.webView != nil)
    }

    @Test func syntaxErrorIsReportedAndRendererSurvives() async throws {
        await #expect {
            try await renderer.render("flowchart TD\n  A --> ", theme: light)
        } throws: { error in
            guard case DiagramFailure.syntax(let message) = error else { return false }
            return !message.isEmpty && !message.contains("\n")
        }
        #expect(isPDF(try await renderer.render("flowchart TD\n A-->B", theme: light).pdf))
    }

    @Test func missingScriptIsUnavailable() async {
        for url in [nil, repository.appending(path: "no-such.js")] {
            let broken = MermaidRenderer(scriptURL: url)
            await #expect(throws: DiagramFailure.unavailable) { try await broken.render("flowchart TD\n A-->B", theme: light) }
            #expect(broken.webView == nil)
        }
    }

    @Test func webViewReleasedAfterIdleAndOnRequest() async throws {
        let short = MermaidRenderer(scriptURL: script, idleTimeout: .milliseconds(200))
        _ = try await short.render("flowchart TD\n A-->B", theme: light)
        #expect(short.webView != nil)
        for _ in 0..<100 where short.webView != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(short.webView == nil)
        _ = try await short.render("flowchart TD\n A-->C", theme: light)
        let process = try #require(short.webView?.value(forKey: "_webProcessIdentifier") as? Int32)
        short.releaseIfIdle()
        #expect(short.webView == nil)
        // Память WebContent возвращается системе, а не остаётся за отпущенным web view.
        for _ in 0..<150 where kill(process, 0) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(kill(process, 0) != 0)
    }

    @Test func hangingScriptTimesOutAndNextDiagramIsDrawn() async throws {
        let fake = FileManager.default.temporaryDirectory.appending(path: "hang-\(UUID().uuidString).js")
        try """
            window.mermaid = {
                initialize() {},
                async render(id, text) {
                    if (text === 'hang') { for (;;) {} }
                    return {svg: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40"><rect width="120" height="40"/></svg>'};
                },
            };
            """.write(to: fake, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fake) }
        let hanging = MermaidRenderer(scriptURL: fake, timeout: .seconds(2))
        _ = try await hanging.render("warm", theme: light)
        let process = try #require(hanging.webView?.value(forKey: "_webProcessIdentifier") as? Int32)
        await #expect(throws: DiagramFailure.timedOut) { try await hanging.render("hang", theme: light) }
        #expect(hanging.webView == nil)
        // Зацикленный WebContent не должен крутиться после замены web view.
        for _ in 0..<100 where kill(process, 0) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(kill(process, 0) != 0)
        let image = try await hanging.render("fine", theme: light)
        #expect(image.width == 120 && image.height == 40)
    }

    @Test func hugeDiagramIsRejected() async throws {
        let fake = FileManager.default.temporaryDirectory.appending(path: "huge-\(UUID().uuidString).js")
        try """
            window.mermaid = { initialize() {}, async render() {
                return {svg: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 99999 10"></svg>'}; } };
            """.write(to: fake, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fake) }
        let renderer = MermaidRenderer(scriptURL: fake)
        await #expect(throws: DiagramFailure.imageTooLarge) { try await renderer.render("x", theme: light) }
    }

    /// Враждебная схема: ссылки, обработчики, удалённые картинки и стили не дают ни
    /// запроса в сеть, ни выполнения кода, ни перехода.
    @Test func hostileDiagramNeitherRunsCodeNorReachesNetwork() async throws {
        let listener = try LocalListener()
        defer { listener.stop() }
        let address = "http://127.0.0.1:\(listener.port)"
        let hostile = """
            %%{init: {"securityLevel": "loose", "themeCSS": ".node rect { fill: url(\(address)/css) }"}}%%
            flowchart TD
                A["<img src='\(address)/img' onerror='window.location=\"\(address)/onerror\"'>"] --> B["<script>fetch('\(address)/script')</script>"]
                B --> C["<a href='\(address)/link'>link</a>"]
                click B call alert("x")
                click C "\(address)/click" _blank
            """
        _ = try? await renderer.render(hostile, theme: light)
        let web = try #require(renderer.webView)
        // Даже если разметка с обработчиком попала в DOM, скрипты страницы не выполняются.
        let state = try await web.callAsyncJavaScript(
            """
            document.body.insertAdjacentHTML('beforeend', '<img src="x:" onerror="document.body.dataset.hit = 1">');
            try { await fetch(address + '/fetch'); } catch (error) {}
            location.href = address + '/navigate';
            await new Promise(resolve => setTimeout(resolve, 500));
            return document.body.dataset.hit ?? 'clean';
            """, arguments: ["address": address], contentWorld: .defaultClient)
        #expect(state as? String == "clean")
        #expect(listener.connections == 0)
        #expect(web.url?.absoluteString == "about:blank")
        // Приёмник действительно считает подключения.
        listener.connectOnce()
        #expect(listener.connections == 1)
    }
}
