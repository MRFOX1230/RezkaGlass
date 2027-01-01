import Foundation
import WebKit
import RezkaCore

/// Автоматически и незаметно для пользователя проходит JS-проверку антибота (Anubis / Cloudflare)
/// на зеркале HDRezka в одноразовом скрытом `WKWebView` (без показа окна и без кликов пользователя).
///
/// - Коалесцирует параллельные вызовы (single-flight): одновременно создаётся не более одного `WKWebView`.
/// - Сразу после прохождения PoW/JS-проверки извлекает свежие cookies (`techaro.lol-anubis-*`, `cf_clearance`, `PHPSESSID`)
///   и `User-Agent`, полностью выгружает `WKWebView` (0 остаточного потребления RAM/VRAM) и возвращает готовую сессию.
/// - Если зеркало требует ручную интерактивную CAPTCHA, завершается с `.captchaRequired`,
///   чтобы показать пользователю резервное встроенное окно `WebAuthChallengeSheet`.
@MainActor
public final class SilentHDRezkaChallengeSolver {
    public struct SolvedSession: Sendable {
        public let cookieHeader: String
        public let userAgent: String
        public let resolvedMirrorURL: URL?
    }

    public enum SolveOutcome: Sendable {
        case solved(SolvedSession)
        case captchaRequired
        case failed
    }

    public static let shared = SilentHDRezkaChallengeSolver()

    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private var inFlightTask: Task<SolveOutcome, Never>?
    private var inFlightHost: String?
    private var lastSuccessByHost: [String: (session: SolvedSession, date: Date)] = [:]

    private init() {}

    /// Проходит JS-проверку антибота зеркала HDRezka в фоне и возвращает свежие cookies + User-Agent.
    public func solveIfNeeded(targetURL: URL, force: Bool = false) async -> SolveOutcome {
        let hostKey = Self.normalizedHost(targetURL)

        if let inFlightTask, inFlightHost == hostKey {
            return await inFlightTask.value
        }

        if !force, let cached = lastSuccessByHost[hostKey], Date().timeIntervalSince(cached.date) < 45 {
            return .solved(cached.session)
        }

        let task = Task<SolveOutcome, Never> { @MainActor [weak self] in
            let runner = HDRezkaChallengeRunner(targetURL: targetURL, userAgent: Self.defaultUserAgent)
            let outcome = await runner.run()
            guard let self else { return outcome }
            if case .solved(let session) = outcome {
                self.lastSuccessByHost[hostKey] = (session, Date())
                if let resolved = session.resolvedMirrorURL {
                    self.lastSuccessByHost[Self.normalizedHost(resolved)] = (session, Date())
                }
            }
            if self.inFlightHost == hostKey {
                self.inFlightTask = nil
                self.inFlightHost = nil
            }
            return outcome
        }

        inFlightHost = hostKey
        inFlightTask = task
        return await task.value
    }

    public func invalidateCache(for url: URL? = nil) {
        if let url {
            lastSuccessByHost.removeValue(forKey: Self.normalizedHost(url))
        } else {
            lastSuccessByHost.removeAll()
        }
    }

    private static func normalizedHost(_ url: URL) -> String {
        (url.host ?? url.absoluteString)
            .lowercased()
            .replacingOccurrences(of: "www.", with: "")
    }
}

/// Одноразовый контроллер скрытого `WKWebView` для автоматического прохождения Anubis / Cloudflare JS-проверки.
@MainActor
private final class HDRezkaChallengeRunner: NSObject, WKNavigationDelegate {
    private let targetURL: URL
    private let userAgent: String
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<SilentHDRezkaChallengeSolver.SolveOutcome, Never>?
    private var isCompleted = false
    private let startedAt = Date()
    private var pollWorkItem: DispatchWorkItem?
    private var timeoutWorkItem: DispatchWorkItem?

    init(targetURL: URL, userAgent: String) {
        self.targetURL = targetURL
        self.userAgent = userAgent
        super.init()
    }

    func run() async -> SilentHDRezkaChallengeSolver.SolveOutcome {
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 18.0, execute: timeout)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            self?.scheduleCheck(delay: 0.2)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        // -999 (NSURLErrorCancelled) нормален при авто-редиректе после прохождения Anubis / Cloudflare.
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
            var title = (document.title || '').toLowerCase();
            var bodyText = (document.body ? (document.body.innerText || '') : '').slice(0, 1500).toLowerCase();
            var htmlSnippet = (document.documentElement ? (document.documentElement.innerHTML || '') : '').slice(0, 2500).toLowerCase();
            var isChallenge =
                title.indexOf('just a moment') !== -1 ||
                title.indexOf('проверяем') !== -1 ||
                title.indexOf('making sure') !== -1 ||
                title.indexOf('attention required') !== -1 ||
                bodyText.indexOf('проверяем, что вы не бот') !== -1 ||
                bodyText.indexOf('making sure you') !== -1 ||
                bodyText.indexOf('checking your browser') !== -1 ||
                htmlSnippet.indexOf('anubis_challenge') !== -1 ||
                htmlSnippet.indexOf('cf-browser-verification') !== -1 ||
                htmlSnippet.indexOf('cdn-cgi/challenge-platform') !== -1;
            var hasRezka =
                !!document.querySelector('.b-tophead, .b-content__inline_item, #loginForm, #registerForm, .b-header, .b-wrapper') ||
                htmlSnippet.indexOf('b-tophead') !== -1 ||
                htmlSnippet.indexOf('hdrezka') !== -1;
            var hasManualCaptcha =
                !!document.querySelector('iframe[src*="recaptcha"], iframe[src*="hcaptcha"], .g-recaptcha, .h-captcha');
            var hasTurnstile =
                !!document.querySelector('iframe[src*="challenges.cloudflare.com"], .cf-turnstile');
            return {
                isChallenge: isChallenge,
                hasRezka: hasRezka,
                hasManualCaptcha: hasManualCaptcha,
                hasTurnstile: hasTurnstile,
                ua: navigator.userAgent || ''
            };
        })();
        """

        webView.evaluateJavaScript(js) { [weak self] result, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isCompleted, let webView = self.webView else { return }
                let dict = result as? [String: Any]
                let isChallenge = (dict?["isChallenge"] as? Bool) ?? false
                let hasRezka = (dict?["hasRezka"] as? Bool) ?? false
                let hasManualCaptcha = (dict?["hasManualCaptcha"] as? Bool) ?? false
                let hasTurnstile = (dict?["hasTurnstile"] as? Bool) ?? false
                let navUA = (dict?["ua"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? self.userAgent
                let elapsed = Date().timeIntervalSince(self.startedAt)

                if hasManualCaptcha || (hasTurnstile && elapsed >= 7.5) {
                    self.finish(.captchaRequired)
                    return
                }

                let currentURL = webView.url ?? self.targetURL
                let activeHost = (currentURL.host ?? self.targetURL.host ?? "")
                    .lowercased()
                    .replacingOccurrences(of: "www.", with: "")
                let originalHost = (self.targetURL.host ?? "")
                    .lowercased()
                    .replacingOccurrences(of: "www.", with: "")

                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard !self.isCompleted else { return }

                let relevant = cookies.filter { cookie in
                    let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let matchesActive = !activeHost.isEmpty && (domain == activeHost || activeHost.hasSuffix(".\(domain)") || domain.hasSuffix(activeHost))
                    let matchesOriginal = !originalHost.isEmpty && (domain == originalHost || originalHost.hasSuffix(".\(domain)") || domain.hasSuffix(originalHost))
                    return matchesActive || matchesOriginal
                }

                // Не переносим случайные старые auth-куки — берём только защитные и сессионные куки
                let blockedAuthNames: Set<String> = ["dle_user_id", "dle_password", "dle_hash"]
                var byName: [String: String] = [:]
                var ordered: [String] = []
                for c in relevant where !c.value.isEmpty && c.value != "deleted" && !blockedAuthNames.contains(c.name) {
                    if byName[c.name] == nil { ordered.append(c.name) }
                    byName[c.name] = c.value
                }

                let hasClearanceCookie = ordered.contains { name in
                    let lower = name.lowercased()
                    return lower == "cf_clearance"
                        || lower.contains("anubis-auth")
                        || lower == "__ddg1_"
                        || lower == "__ddg2_"
                }

                let cookieHeader = ordered
                    .compactMap { name in byName[name].map { "\(name)=\($0)" } }
                    .joined(separator: "; ")

                // Считаем проверку пройденной, если:
                // 1) страница уже не является challenge-заглушкой И загрузился HDRezka (или прошло >= 1.2с без challenge),
                //    И получены куки (или хотя бы защита снята)
                if !isChallenge && (hasRezka || hasClearanceCookie || elapsed >= 2.0) {
                    for c in relevant where !blockedAuthNames.contains(c.name) {
                        HTTPCookieStorage.shared.setCookie(c)
                    }
                    let resolvedBase: URL? = {
                        guard let host = currentURL.host, !host.isEmpty else { return nil }
                        var comps = URLComponents()
                        comps.scheme = currentURL.scheme ?? "https"
                        comps.host = host
                        return comps.url
                    }()
                    self.finish(.solved(.init(
                        cookieHeader: cookieHeader,
                        userAgent: navUA,
                        resolvedMirrorURL: resolvedBase
                    )))
                } else {
                    self.scheduleCheck(delay: 0.35)
                }
            }
        }
    }

    private func finish(_ outcome: SilentHDRezkaChallengeSolver.SolveOutcome) {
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
