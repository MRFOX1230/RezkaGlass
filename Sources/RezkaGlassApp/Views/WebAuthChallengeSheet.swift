import SwiftUI
import WebKit
import RezkaCore

/// Встроенное окно авторизации и прохождения антибот-проверки СТРОГО внутри приложения.
/// Никаких редиректов во внешний браузер: все ссылки и `target="_blank"` открываются
/// в этом же `WKWebView`. Оснащено кнопками Назад/Вперёд, Обновить, адресом зеркала
/// и автоматическим захватом cookies + User-Agent в Keychain.
struct WebAuthChallengeSheet: View {
    @Environment(\.themePalette) private var palette

    let targetURL: URL
    let mirrorHost: String
    let modeTitle: String
    let startAtLogin: Bool
    var showLoginHelperButton: Bool = true
    var autoCloseOnIMDbReady: Bool = false
    let onSessionCaptured: (_ cookieHeader: String, _ userAgent: String?, _ resolvedMirrorURL: URL?, _ closeSheet: Bool) -> Void
    let onCancel: () -> Void

    @LocalState private var currentURLString: String = ""
    @LocalState private var pageTitle: String = ""
    @LocalState private var canGoBack: Bool = false
    @LocalState private var canGoForward: Bool = false
    @LocalState private var isLoading: Bool = true
    @LocalState private var capturedCookiesCount: Int = 0
    @LocalState private var isSignedInDetected: Bool = false
    @LocalState private var isExtracting: Bool = false
    @LocalState private var didAutoClose: Bool = false
    @LocalState private var webViewRef: WKWebView?

    var body: some View {
        VStack(spacing: 0) {
            // Верхняя панель управления встроенного браузера
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: isSignedInDetected ? "checkmark.seal.fill" : "shield.lefthalf.filled")
                        .font(.system(size: 20))
                        .foregroundStyle(isSignedInDetected ? .green : palette.accent)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(modeTitle)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                        Text(statusSubtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(isSignedInDetected ? .green : palette.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer()

                    if showLoginHelperButton {
                        Button("Открыть форму входа") {
                            triggerInPageLoginModal()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }

                    Button("Отмена", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                    Button(isExtracting ? "Сохранение..." : "Сохранить сессию и закрыть") {
                        extractCookies(closeAfter: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(isExtracting)
                }

                // Навигационная строка: Назад / Вперёд / Обновить / Адрес зеркала
                HStack(spacing: 8) {
                    Button {
                        webViewRef?.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canGoBack)
                    .help("Назад")

                    Button {
                        webViewRef?.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canGoForward)
                    .help("Вперёд")

                    Button {
                        if isLoading {
                            webViewRef?.stopLoading()
                        } else {
                            webViewRef?.reload()
                        }
                    } label: {
                        Image(systemName: isLoading ? "xmark" : "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .help(isLoading ? "Остановить" : "Обновить страницу")

                    // Адрес зеркала (только чтение / выделение)
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                        Text(currentURLString.isEmpty ? targetURL.absoluteString : currentURLString)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Spacer()
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else if capturedCookiesCount > 0 {
                            Text("Cookies: \(capturedCookiesCount)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(palette.isDark ? Color(white: 0.10) : Color(red: 0.95, green: 0.96, blue: 0.98))

            Divider()

            StrictInAppWKWebView(
                initialURL: targetURL,
                startAtLogin: startAtLogin,
                onCreated: { webView in
                    self.webViewRef = webView
                },
                onNavigationStateChanged: { urlStr, title, back, fwd, loading in
                    self.currentURLString = urlStr
                    self.pageTitle = title
                    self.canGoBack = back
                    self.canGoForward = fwd
                    self.isLoading = loading
                    if !loading {
                        // Автоматически синхронизируем свежие cookies в фоновом режиме после каждой загрузки страницы
                        self.extractCookies(closeAfter: false)
                    }
                }
            )
        }
        .frame(minWidth: 900, minHeight: 640)
    }

    private var statusSubtitle: String {
        if isSignedInDetected {
            return "Аккаунт авторизован, cookies синхронизированы. Нажмите «Сохранить сессию и закрыть»."
        }
        if !pageTitle.isEmpty {
            return "Страница: \(pageTitle) · Выполните вход или проверку прямо в этом окне."
        }
        return "Встроенное окно зеркала \(mirrorHost) (без перехода во внешний браузер)"
    }

    private func triggerInPageLoginModal() {
        guard let webView = webViewRef else { return }
        // Открывает штатное окно входа HDRezka прямо на странице либо переходит на форму логина внутри WKWebView
        let js = """
        (function() {
            var loginBtn = document.querySelector('.b-tophead__login') || document.querySelector('a[href*="login"]');
            if (loginBtn) { loginBtn.click(); return true; }
            return false;
        })();
        """
        webView.evaluateJavaScript(js) { result, _ in
            if (result as? Bool) != true {
                if let url = URL(string: "/index.php?do=login", relativeTo: targetURL)?.absoluteURL {
                    webView.load(URLRequest(url: url))
                }
            }
        }
    }

    private func extractCookies(closeAfter: Bool) {
        guard let webView = webViewRef else {
            if closeAfter { onCancel() }
            return
        }
        if closeAfter { isExtracting = true }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let activeHost = (webView.url?.host ?? mirrorHost).lowercased().replacingOccurrences(of: "www.", with: "")
        let targetHost = mirrorHost.lowercased().replacingOccurrences(of: "www.", with: "")
        let redirectedMirrorURL: URL? = {
            guard let url = webView.url,
                  url.scheme?.lowercased() == "https",
                  !activeHost.isEmpty,
                  activeHost != targetHost,
                  !activeHost.contains("cloudflare"),
                  !activeHost.contains("google"),
                  !activeHost.contains("hcaptcha") else {
                return nil
            }
            return URL(string: "https://\(activeHost)")
        }()

        let jsInspect = """
        (function() {
            return {
                ua: navigator.userAgent || '',
                hasNextData: !!document.getElementById('__NEXT_DATA__')
            };
        })();
        """
        webView.evaluateJavaScript(jsInspect) { jsResult, _ in
            let info = jsResult as? [String: Any]
            let userAgent = (info?["ua"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let hasNextData = (info?["hasNextData"] as? Bool) ?? false
            store.getAllCookies { cookies in
                let relevant = cookies.filter { cookie in
                    let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    return domain == targetHost
                        || targetHost.hasSuffix(".\(domain)")
                        || domain.hasSuffix(targetHost)
                        || domain == activeHost
                        || activeHost.hasSuffix(".\(domain)")
                }
                // Cookies от активного (редиректнутого) зеркала идут последними, чтобы гарантированно победить при дедупликации
                let chosen = (relevant.isEmpty ? cookies : relevant).sorted { lhs, rhs in
                    let lDom = lhs.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let rDom = rhs.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let lIsActive = (lDom == activeHost || activeHost.hasSuffix(".\(lDom)"))
                    let rIsActive = (rDom == activeHost || activeHost.hasSuffix(".\(rDom)"))
                    return !lIsActive && rIsActive
                }

                // Прокидываем cookies также в общий HTTPCookieStorage процесса для редиректов URLSession
                for c in chosen {
                    HTTPCookieStorage.shared.setCookie(c)
                }

                // Дедуплицируем имена cookies (последнее значение побеждает)
                var byName: [String: String] = [:]
                var orderedNames: [String] = []
                for c in chosen {
                    if byName[c.name] == nil {
                        orderedNames.append(c.name)
                    }
                    byName[c.name] = c.value
                }

                let cookieHeader = orderedNames
                    .compactMap { name in byName[name].map { "\(name)=\($0)" } }
                    .joined(separator: "; ")

                let hasLogin = byName["dle_user_id"] != nil || byName["dle_password"] != nil
                let shouldAutoCloseIMDb = self.autoCloseOnIMDbReady && !closeAfter && hasNextData && !cookieHeader.isEmpty

                DispatchQueue.main.async {
                    self.capturedCookiesCount = orderedNames.count
                    self.isSignedInDetected = hasLogin || shouldAutoCloseIMDb
                    if closeAfter {
                        self.isExtracting = false
                        self.didAutoClose = true
                        self.onSessionCaptured(cookieHeader, userAgent, redirectedMirrorURL, true)
                    } else if shouldAutoCloseIMDb && !self.didAutoClose {
                        self.didAutoClose = true
                        self.onSessionCaptured(cookieHeader, userAgent, redirectedMirrorURL, true)
                    } else if !cookieHeader.isEmpty {
                        // Тихо обновляем Keychain, не закрывая окно, чтобы сессия никогда не терялась
                        self.onSessionCaptured(cookieHeader, userAgent, redirectedMirrorURL, false)
                    }
                }
            }
        }
    }
}

/// `WKWebView` с блокировкой любых внешних редиректов (`NSWorkspace` не используется):
/// все popup-окна (`target="_blank"`) перехватываются через `WKUIDelegate` и открываются внутри того же `WKWebView`.
private struct StrictInAppWKWebView: NSViewRepresentable {
    let initialURL: URL
    let startAtLogin: Bool
    let onCreated: (WKWebView) -> Void
    let onNavigationStateChanged: (_ url: String, _ title: String, _ canBack: Bool, _ canForward: Bool, _ isLoading: Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(startAtLogin: startAtLogin, onNavigationStateChanged: onNavigationStateChanged)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        webView.load(URLRequest(url: initialURL))

        DispatchQueue.main.async {
            onCreated(webView)
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var didAutoOpenLoginOnce = false
        let startAtLogin: Bool
        let onNavigationStateChanged: (String, String, Bool, Bool, Bool) -> Void

        init(
            startAtLogin: Bool,
            onNavigationStateChanged: @escaping (String, String, Bool, Bool, Bool) -> Void
        ) {
            self.startAtLogin = startAtLogin
            self.onNavigationStateChanged = onNavigationStateChanged
        }

        private func publish(_ webView: WKWebView, isLoading: Bool) {
            let urlStr = webView.url?.absoluteString ?? ""
            let title = webView.title ?? ""
            let back = webView.canGoBack
            let fwd = webView.canGoForward
            DispatchQueue.main.async {
                self.onNavigationStateChanged(urlStr, title, back, fwd, isLoading)
            }
        }

        // СТРОГО внутри приложения: перехватываем `target="_blank"` и не выпускаем наружу в Safari
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" {
                if navigationAction.targetFrame == nil {
                    webView.load(navigationAction.request)
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.allow)
            } else {
                // Блокируем любые внешние custom-scheme редиректы в системные приложения
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let req = navigationAction.request.url,
               (req.scheme == "http" || req.scheme == "https") {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            publish(webView, isLoading: true)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            publish(webView, isLoading: true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            publish(webView, isLoading: false)
            if startAtLogin && !didAutoOpenLoginOnce {
                // Если страница HDRezka уже открылась без антибота, мягко раскрываем попап логина внутри страницы
                let js = """
                (function() {
                    var btn = document.querySelector('.b-tophead__login');
                    if (btn) { btn.click(); return true; }
                    return false;
                })();
                """
                webView.evaluateJavaScript(js) { res, _ in
                    if (res as? Bool) == true {
                        self.didAutoOpenLoginOnce = true
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            publish(webView, isLoading: false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            publish(webView, isLoading: false)
        }
    }
}
