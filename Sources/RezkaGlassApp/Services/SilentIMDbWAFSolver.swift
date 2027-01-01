import Foundation
import WebKit

/// Автоматически и незаметно для пользователя проходит JS-проверку AWS WAF на `www.imdb.com`
/// в одноразовом скрытом `WKWebView` (без показа окна и без кликов пользователя).
///
/// - Коалесцирует параллельные вызовы (single-flight): одновременно создаётся не более одного `WKWebView`.
/// - Сразу после получения `aws-waf-token` + загрузки `__NEXT_DATA__` извлекает cookies и `User-Agent`,
///   полностью выгружает `WKWebView` (0 остаточного потребления RAM/VRAM) и возвращает готовую сессию.
/// - Если AWS WAF требует ручную CAPTCHA, немедленно завершается с `.captchaRequired`, чтобы показать
///   пользователю резервное окно проверки.
@MainActor
public final class SilentIMDbWAFSolver {
    public struct SolvedSession: Sendable {
        public let cookieHeader: String
        public let userAgent: String
    }

    public enum SolveOutcome: Sendable {
        case solved(SolvedSession)
        case captchaRequired
        case failed
    }

    public static let shared = SilentIMDbWAFSolver()

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private var inFlightTask: Task<SolveOutcome, Never>?
    private var lastSuccess: (session: SolvedSession, date: Date)?
    private var lastFailure: (outcome: SolveOutcome, date: Date)?

    private init() {}

    /// Проходит JS-проверку AWS WAF в фоне и возвращает свежие cookies + User-Agent.
    public func solveIfNeeded(targetURL: URL, force: Bool = false) async -> SolveOutcome {
        if let inFlightTask {
            return await inFlightTask.value
        }

        let now = Date()
        if !force {
            if let lastSuccess, now.timeIntervalSince(lastSuccess.date) < 45 {
                return .solved(lastSuccess.session)
            }
            if let lastFailure {
                let cooldown: TimeInterval = {
                    if case .captchaRequired = lastFailure.outcome { return 600 }
                    return 180
                }()
                if now.timeIntervalSince(lastFailure.date) < cooldown {
                    return lastFailure.outcome
                }
            }
        }

        // Не привязываем фоновый солвер к отмене вызывающей задачи (например, при быстром переключении вкладок):
        // пусть начатая 3-5-секундная проверка доработает и сохранит свежую сессию для всего приложения.
        let task = Task<SolveOutcome, Never> { @MainActor [weak self] in
            let runner = SingleSolveRunner(targetURL: targetURL, userAgent: Self.defaultUserAgent)
            let outcome = await runner.run()
            guard let self else { return outcome }
            switch outcome {
            case .solved(let session):
                self.lastSuccess = (session, Date())
                self.lastFailure = nil
            case .captchaRequired, .failed:
                self.lastFailure = (outcome, Date())
            }
            self.inFlightTask = nil
            return outcome
        }

        inFlightTask = task
        return await task.value
    }
}

/// Одноразовый контроллер скрытого `WKWebView` для прохождения одной AWS WAF JS-проверки.
@MainActor
private final class SingleSolveRunner: NSObject, WKNavigationDelegate {
    private let targetURL: URL
    private let userAgent: String
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<SilentIMDbWAFSolver.SolveOutcome, Never>?
    private var isCompleted = false
    private let startedAt = Date()
    private var pollWorkItem: DispatchWorkItem?
    private var timeoutWorkItem: DispatchWorkItem?

    init(targetURL: URL, userAgent: String) {
        self.targetURL = targetURL
        self.userAgent = userAgent
        super.init()
    }

    func run() async -> SilentIMDbWAFSolver.SolveOutcome {
        await withCheckedContinuation { cont in
            self.continuation = cont
            self.startWebView()
        }
    }

    private func startWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        wv.navigationDelegate = self
        wv.customUserAgent = userAgent
        self.webView = wv

        var request = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.8", forHTTPHeaderField: "Accept-Language")
        wv.load(request)

        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(.failed)
        }
        timeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 16.0, execute: timeout)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            self?.scheduleCheck(delay: 0.15)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        // -999 (NSURLErrorCancelled) нормален при автоматическом релоаде страницы после прохождения AWS WAF.
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        Task { @MainActor [weak self] in
            self?.scheduleCheck(delay: 0.5)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        Task { @MainActor [weak self] in
            self?.finish(.failed)
        }
    }

    private func scheduleCheck(delay: TimeInterval) {
        guard !isCompleted else { return }
        pollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.inspectPageAndCookies()
        }
        pollWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func inspectPageAndCookies() {
        guard !isCompleted, let webView else { return }
        let js = """
        (function() {
            var hasNext = !!document.getElementById('__NEXT_DATA__');
            var hasCaptcha = !!document.querySelector('#captcha-container, [id*="captcha"], iframe[src*="captcha"], awswaf-captcha');
            return { hasNext: hasNext, hasCaptcha: hasCaptcha, ua: navigator.userAgent || '' };
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isCompleted, let webView = self.webView else { return }
                let dict = result as? [String: Any]
                let hasNext = (dict?["hasNext"] as? Bool) ?? false
                let hasCaptcha = (dict?["hasCaptcha"] as? Bool) ?? false
                let navUA = (dict?["ua"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? self.userAgent

                if hasCaptcha {
                    self.finish(.captchaRequired)
                    return
                }

                let elapsed = Date().timeIntervalSince(self.startedAt)
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard !self.isCompleted else { return }
                let imdbCookies = cookies.filter {
                    let d = $0.domain.lowercased()
                    return d == "imdb.com" || d.hasSuffix(".imdb.com")
                }
                var byName: [String: String] = [:]
                var ordered: [String] = []
                for c in imdbCookies {
                    if byName[c.name] == nil { ordered.append(c.name) }
                    byName[c.name] = c.value
                }
                let cookieHeader = ordered
                    .compactMap { name in byName[name].map { "\(name)=\($0)" } }
                    .joined(separator: "; ")
                let hasWafToken = (byName["aws-waf-token"]?.isEmpty == false)

                if (hasNext && !cookieHeader.isEmpty) || (hasWafToken && elapsed >= 6.0) {
                    for c in imdbCookies {
                        HTTPCookieStorage.shared.setCookie(c)
                    }
                    self.finish(.solved(.init(cookieHeader: cookieHeader, userAgent: navUA)))
                } else {
                    self.scheduleCheck(delay: 0.45)
                }
            }
        }
    }

    private func finish(_ outcome: SilentIMDbWAFSolver.SolveOutcome) {
        guard !isCompleted else { return }
        isCompleted = true
        pollWorkItem?.cancel()
        pollWorkItem = nil
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil

        if let wv = webView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.loadHTMLString("", baseURL: nil)
        }
        webView = nil

        let cont = continuation
        continuation = nil
        cont?.resume(returning: outcome)
    }
}
