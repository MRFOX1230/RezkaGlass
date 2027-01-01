import Foundation
import WebKit
import RezkaCore

/// Загружает пользовательские рецензии с `www.kinopoisk.ru/film/{kpId}/reviews/`
/// используя встроенную сессию WebKit (`WKWebsiteDataStore.default()`), в которой пользователь
/// вошёл в аккаунт Кинопоиска / Яндекса через встроенный браузер приложения.
/// Не требует API-ключей и не держит постоянно открытый `WKWebView` (0 остаточной RAM/VRAM).
@MainActor
public final class KinopoiskWebReviewsService {
    public enum FetchResult: Sendable {
        case loaded([TitleReview])
        case authOrCaptchaRequired(URL)
        case unavailable
    }

    public static let shared = KinopoiskWebReviewsService()

    private static let cookieAccountKey = "rezka.kp.cookies"
    private static let uaAccountKey = "rezka.kp.ua"
    private static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private let credentialStore: CredentialStoring = KeychainStore.shared
    private var memoryCache: [Int: [TitleReview]] = [:]

    private init() {}

    public func hasSavedSession() -> Bool {
        guard let cookie = try? credentialStore.load(account: Self.cookieAccountKey) else { return false }
        return !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func saveSession(cookieHeader: String, userAgent: String?) {
        let cleaned = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            try? credentialStore.save(value: cleaned, account: Self.cookieAccountKey)
        }
        if let ua = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !ua.isEmpty {
            try? credentialStore.save(value: ua, account: Self.uaAccountKey)
        }
        memoryCache.removeAll()
    }

    public func clearSession() async {
        try? credentialStore.delete(account: Self.cookieAccountKey)
        try? credentialStore.delete(account: Self.uaAccountKey)
        memoryCache.removeAll()

        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await store.allCookies()
        for c in cookies {
            let domain = c.domain.lowercased()
            if domain.contains("kinopoisk") {
                await store.deleteCookie(c)
            }
        }
    }

    public func fetchReviews(kpId: Int, forceReload: Bool = false) async -> FetchResult {
        if !forceReload, let cached = memoryCache[kpId] {
            return .loaded(cached)
        }
        guard let reviewsURL = URL(string: "https://www.kinopoisk.ru/film/\(kpId)/reviews/") else {
            return .unavailable
        }

        let ua = (try? credentialStore.load(account: Self.uaAccountKey)) ?? Self.defaultUserAgent
        let runner = KinopoiskReviewsWebRunner(targetURL: reviewsURL, userAgent: ua)
        let result = await runner.run()
        if case .loaded(let reviews) = result {
            memoryCache[kpId] = reviews
        }
        return result
    }
}

/// Одноразовый скрытый `WKWebView` с `WKWebsiteDataStore.default()` для извлечения рецензий Кинопоиска.
@MainActor
private final class KinopoiskReviewsWebRunner: NSObject, WKNavigationDelegate {
    private let targetURL: URL
    private let userAgent: String
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<KinopoiskWebReviewsService.FetchResult, Never>?
    private var isCompleted = false
    private let startedAt = Date()
    private var pollWorkItem: DispatchWorkItem?
    private var timeoutWorkItem: DispatchWorkItem?

    init(targetURL: URL, userAgent: String) {
        self.targetURL = targetURL
        self.userAgent = userAgent
        super.init()
    }

    func run() async -> KinopoiskWebReviewsService.FetchResult {
        await withCheckedContinuation { cont in
            self.continuation = cont
            self.startWebView()
        }
    }

    private func startWebView() {
        let config = WKWebViewConfiguration()
        // Используем общий store, где уже сохранена авторизованная сессия Яндекса/Кинопоиска
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        wv.navigationDelegate = self
        wv.customUserAgent = userAgent
        self.webView = wv

        var request = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 14)
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.8", forHTTPHeaderField: "Accept-Language")
        wv.load(request)

        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(.unavailable)
        }
        timeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 14.0, execute: timeout)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            self?.scheduleInspect(delay: 0.35)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        Task { @MainActor [weak self] in
            self?.finish(.unavailable)
        }
    }

    private func scheduleInspect(delay: TimeInterval) {
        guard !isCompleted else { return }
        pollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.inspectDOM()
        }
        pollWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func inspectDOM() {
        guard !isCompleted, let webView else { return }
        let js = """
        (function() {
            var href = (location.href || '').toLowerCase();
            var title = (document.title || '').toLowerCase();
            var bodyText = (document.body ? (document.body.innerText || '') : '').slice(0, 1200).toLowerCase();
            var isCaptcha =
                href.indexOf('showcaptcha') !== -1 ||
                title.indexOf('вы не робот') !== -1 ||
                bodyText.indexOf('подтвердите, что запросы отправляли вы') !== -1 ||
                !!document.querySelector('.CheckboxCaptcha, .SmartCaptcha, [id*="captcha-form"]');
            var isPassport =
                href.indexOf('passport.yandex') !== -1 && href.indexOf('/push') === -1;

            var items = [];
            var seen = {};
            var cards = document.querySelectorAll('.reviewItem, [itemprop="review"]');
            for (var i = 0; i < cards.length && items.length < 20; i++) {
                var el = cards[i];
                var bodyEl = el.querySelector('.brand_words, [itemprop="reviewBody"], ._reachbanner_');
                var text = bodyEl ? (bodyEl.innerText || bodyEl.textContent || '').trim() : '';
                if (!text || text.length < 10) continue;
                var key = text.slice(0, 60);
                if (seen[key]) continue;
                seen[key] = true;

                var authorEl = el.querySelector('.profile_name a, .profile_name, [itemprop="author"] [itemprop="name"], [itemprop="author"]');
                var author = authorEl ? (authorEl.innerText || authorEl.textContent || '').trim() : 'Кинопоиск';

                var titleEl = el.querySelector('.sub_title, [itemprop="headline"]');
                var summary = titleEl ? (titleEl.innerText || titleEl.textContent || '').trim() : '';

                var dateEl = el.querySelector('.date, time, [itemprop="datePublished"]');
                var dateText = dateEl ? (dateEl.innerText || dateEl.textContent || '').trim() : '';

                var respBox = el.querySelector('.response') || el;
                var cls = (respBox.className || '').toLowerCase();
                var sentiment = '';
                if (cls.indexOf('good') !== -1) sentiment = 'Положительный';
                else if (cls.indexOf('bad') !== -1) sentiment = 'Отрицательный';
                else if (cls.indexOf('neutral') !== -1) sentiment = 'Нейтральный';

                var likes = 0;
                var usefulEl = el.querySelector('.useful, [id^="comment_num_vote"]');
                if (usefulEl) {
                    var m = (usefulEl.innerText || '').match(/(\\d+)/);
                    if (m) likes = parseInt(m[1], 10) || 0;
                }

                items.push({
                    id: 'kp-web-' + i + '-' + text.length,
                    author: author || 'Кинопоиск',
                    summary: summary,
                    text: text,
                    dateText: dateText,
                    sentiment: sentiment,
                    likes: likes
                });
            }

            var isReviewsPage =
                href.indexOf('kinopoisk.ru/film/') !== -1 &&
                (items.length > 0 || bodyText.indexOf('рецензи') !== -1 || !!document.querySelector('.reviewItem, .reviews_list, .navigator'));

            return {
                isCaptcha: isCaptcha,
                isPassport: isPassport,
                isReviewsPage: isReviewsPage,
                items: items
            };
        })();
        """

        webView.evaluateJavaScript(js) { [weak self] result, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isCompleted else { return }
                let dict = result as? [String: Any]
                let isCaptcha = (dict?["isCaptcha"] as? Bool) ?? false
                let isPassport = (dict?["isPassport"] as? Bool) ?? false
                let isReviewsPage = (dict?["isReviewsPage"] as? Bool) ?? false
                let rawItems = (dict?["items"] as? [[String: Any]]) ?? []
                let elapsed = Date().timeIntervalSince(self.startedAt)

                if isCaptcha || (isPassport && elapsed >= 2.5) {
                    self.finish(.authOrCaptchaRequired(self.targetURL))
                    return
                }

                if !rawItems.isEmpty {
                    let parsed: [TitleReview] = rawItems.compactMap { row in
                        let text = (row["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard !text.isEmpty else { return nil }
                        let id = (row["id"] as? String) ?? UUID().uuidString
                        let author = (row["author"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Кинопоиск"
                        let summary = (row["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let dateText = (row["dateText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let sentiment = (row["sentiment"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let likes = (row["likes"] as? Int) ?? 0
                        return TitleReview(
                            id: id,
                            author: author.isEmpty ? "Кинопоиск" : author,
                            dateText: dateText,
                            text: text,
                            parts: [ReviewTextPart(text: text, isSpoiler: false)],
                            likesCount: max(0, likes),
                            isLiked: false,
                            canLike: false,
                            depth: 0,
                            summary: (summary?.isEmpty == false) ? summary : nil,
                            scoreText: (sentiment?.isEmpty == false) ? sentiment : nil
                        )
                    }
                    self.finish(.loaded(parsed))
                    return
                }

                if isReviewsPage && elapsed >= 2.5 {
                    self.finish(.loaded([]))
                    return
                }

                self.scheduleInspect(delay: 0.45)
            }
        }
    }

    private func finish(_ result: KinopoiskWebReviewsService.FetchResult) {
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
        cont?.resume(returning: result)
    }
}
