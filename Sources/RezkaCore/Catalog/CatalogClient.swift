import Foundation

public enum MirrorConnectionStatus: Equatable, Sendable {
    case ok(latencyMs: Int)
    case antiBotRequired(latencyMs: Int)
    case blocked(reason: String)

    public var label: String {
        switch self {
        case .ok(let ms): return "ОК (\(ms) мс)"
        case .antiBotRequired(let ms): return "Антибот (\(ms) мс)"
        case .blocked(let reason): return "Заблокировано: \(reason)"
        }
    }
}

/// Структурированная диагностика причины `loading failed` при открытии видеопотока.
public struct StreamFailureDiagnosis: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case streamFailure
        case unreleased
    }

    public let kind: Kind
    public let title: String
    public let reasonDetail: String
    public let httpStatusCode: Int?
    public let hasSessionCookies: Bool
    public let mirrorHost: String

    public init(
        title: String,
        reasonDetail: String,
        httpStatusCode: Int?,
        hasSessionCookies: Bool,
        mirrorHost: String,
        kind: Kind = .streamFailure
    ) {
        self.kind = kind
        self.title = title
        self.reasonDetail = reasonDetail
        self.httpStatusCode = httpStatusCode
        self.hasSessionCookies = hasSessionCookies
        self.mirrorHost = mirrorHost
    }
}

public enum CatalogClientError: Error, LocalizedError, Equatable {
    case invalidURL
    case networkFailure(String)
    case httpStatus(Int)
    case antiBotChallenge(url: URL)
    case streamUnavailable(String)
    case authenticationFailed
    case siteMessage(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Некорректный адрес зеркала HDRezka."
        case .networkFailure(let msg): return "Ошибка сети: \(msg)"
        case .httpStatus(let code): return "Зеркало вернуло код HTTP \(code)."
        case .antiBotChallenge: return "Зеркало запросило проверку безопасности («Проверяем, что вы не бот!»)."
        case .streamUnavailable(let msg): return "Поток недоступен: \(msg)"
        case .authenticationFailed: return "Не удалось войти в профиль. Проверьте логин и пароль или используйте встроенное окно."
        case .siteMessage(let msg): return msg
        }
    }
}

/// Приоритет запроса внутри строго последовательной очереди (`limit = 1`):
/// пользовательское открытие вкладки и запуск потока идут впереди фоновых комментариев и синка прогресса.
public enum RequestPriority: Int, Comparable, Sendable {
    case low = 0
    case normal = 1
    case high = 2

    public static func < (lhs: RequestPriority, rhs: RequestPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Строго последовательный ограничитель HTTP-запросов к зеркалу HDRezka (по умолчанию 1 одновременно),
/// чтобы поведение клиента было неотличимо от обычной навигации человека в браузере.
/// Поддерживает приоритеты и мгновенное удаление отменённых ожидающих задач (например, при быстром переключении вкладок).
private actor NetworkRequestGate {
    private struct Waiter {
        let id: UUID
        let priority: RequestPriority
        let continuation: CheckedContinuation<Void, Error>
    }

    private let limit: Int
    private var running: Int = 0
    private var waiters: [Waiter] = []

    init(limit: Int = 1) {
        self.limit = limit
    }

    func acquire(priority: RequestPriority = .normal) async throws {
        try Task.checkCancellation()
        if running < limit {
            running += 1
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if running < limit {
                    running += 1
                    continuation.resume()
                    return
                }
                waiters.append(Waiter(id: waiterID, priority: priority, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let removed = waiters.remove(at: idx)
            removed.continuation.resume(throwing: CancellationError())
        }
    }

    func release() {
        guard !waiters.isEmpty else {
            running = max(0, running - 1)
            return
        }
        var bestIndex = 0
        var bestPriority = waiters[0].priority
        for idx in 1..<waiters.count {
            if waiters[idx].priority > bestPriority {
                bestPriority = waiters[idx].priority
                bestIndex = idx
            }
        }
        let next = waiters.remove(at: bestIndex)
        next.continuation.resume()
    }
}

/// Async HDRezka catalog & stream client with `(account, mirror)` Keychain isolation,
/// anti-bot challenge detection, connection testing, bookmark toggling, and stream failure diagnostics.
public actor CatalogClient {
    private var config: MirrorConfig
    private var session: URLSession
    private let credentialStore: CredentialStoring
    private let requestGate = NetworkRequestGate(limit: 1)
    private var lastRequestStartedAt: Date = .distantPast
    private var accessBlockedUntil: Date?
    private var cachedHomeUpdates: [SeriesUpdateItem] = []

    public init(
        config: MirrorConfig = MirrorConfig(),
        credentialStore: CredentialStoring = KeychainStore.shared
    ) {
        self.config = config
        self.credentialStore = credentialStore
        self.session = Self.makeSession(from: config)
    }

    public func updateConfig(_ newConfig: MirrorConfig) {
        self.config = newConfig
        self.session = Self.makeSession(from: newConfig)
        self.accessBlockedUntil = nil
    }

    public func currentBaseURL() -> URL {
        config.resolvedBaseURL
    }

    public func currentScope() -> AccountMirrorScope {
        config.currentScope
    }

    // MARK: - Scoped Auth & Session Cookies (Keychain)

    public func isAuthenticated() -> Bool {
        guard let cookie = storedCookieHeader() else { return false }
        return cookie.contains("dle_user_id") || cookie.contains("dle_password") || cookie.contains("dle_hash")
    }

    public func hasAnySessionCookies() -> Bool {
        guard let cookie = storedCookieHeader() else { return false }
        return !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func storedCookieHeader() -> String? {
        let scope = config.currentScope
        return try? credentialStore.load(account: scope.keychainCookieAccount)
    }

    public func storedUserAgent() -> String? {
        let scope = config.currentScope
        return try? credentialStore.load(account: scope.keychainUserAgentAccount)
    }

    /// Результат клиентской проверки требований HDRezka к паролю при регистрации.
    public struct RegistrationPasswordChecks: Equatable, Sendable {
        public let hasMinLength: Bool
        public let hasLowerAndUpper: Bool
        public let hasDigit: Bool
        public let hasSpecialChar: Bool

        public var isValid: Bool {
            hasMinLength && hasLowerAndUpper && hasDigit && hasSpecialChar
        }
    }

    public static func validateRegistrationPassword(_ password: String) -> RegistrationPasswordChecks {
        let hasMinLength = password.count >= 8
        let hasLower = password.rangeOfCharacter(from: .lowercaseLetters) != nil
        let hasUpper = password.rangeOfCharacter(from: .uppercaseLetters) != nil
        let hasDigit = password.rangeOfCharacter(from: .decimalDigits) != nil
        let allowedAlnum = CharacterSet.alphanumerics
        let hasSpecialChar = password.unicodeScalars.contains { !allowedAlnum.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }
        return RegistrationPasswordChecks(
            hasMinLength: hasMinLength,
            hasLowerAndUpper: hasLower && hasUpper,
            hasDigit: hasDigit,
            hasSpecialChar: hasSpecialChar
        )
    }

    /// Saves cookies and User-Agent captured from the in-app `WKWebView`
    /// into the `(account, mirror)` Keychain scope.
    public func saveWebSession(cookieHeader: String, userAgent: String?) throws {
        let scope = config.currentScope
        let cleanedCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedCookie.isEmpty {
            try credentialStore.save(value: cleanedCookie, account: scope.keychainCookieAccount)
        }
        if let ua = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !ua.isEmpty {
            try credentialStore.save(value: ua, account: scope.keychainUserAgentAccount)
        }
        self.accessBlockedUntil = nil
    }

    /// Мягко объединяет защитные cookies (Anubis / Cloudflare / PHPSESSID) с существующими в Keychain,
    /// при необходимости очищая устаревшие auth-cookies (`dle_user_id`, `dle_password`, `dle_hash`).
    public func mergeAntiBotCookies(cookieHeader: String, userAgent: String?, stripAuthCookies: Bool = false) throws {
        var merged = parseCookieHeaderMap(storedCookieHeader() ?? "")
        if stripAuthCookies {
            merged.removeValue(forKey: "dle_user_id")
            merged.removeValue(forKey: "dle_password")
            merged.removeValue(forKey: "dle_hash")
        }
        let incoming = parseCookieHeaderMap(cookieHeader)
        for (k, v) in incoming {
            if stripAuthCookies && (k == "dle_user_id" || k == "dle_password" || k == "dle_hash") {
                continue
            }
            merged[k] = v
        }
        let serialized = serializeCookieMap(merged)
        try saveWebSession(cookieHeader: serialized, userAgent: userAgent)
    }

    public func logout() async throws {
        // 1. Отправляем GET /logout/ в изолированной ephemeral-сессии, чтобы ответ сервера
        //    гарантированно НЕ записал старые или новые PHPSESSID обратно в HTTPCookieStorage.shared!
        if let logoutURL = URL(string: "/logout/", relativeTo: config.resolvedBaseURL)?.absoluteURL {
            var req = makeRequest(url: logoutURL, method: "GET")
            req.timeoutInterval = 3.5
            let ephemeralCfg = URLSessionConfiguration.ephemeral
            ephemeralCfg.httpShouldSetCookies = false
            ephemeralCfg.httpCookieAcceptPolicy = .never
            ephemeralCfg.timeoutIntervalForRequest = 3.5
            if config.proxy.enabled {
                ephemeralCfg.connectionProxyDictionary = Self.proxyDictionary(from: config.proxy)
            }
            let ephemeralSession = URLSession(configuration: ephemeralCfg)
            _ = try? await ephemeralSession.data(for: req)
            ephemeralSession.finishTasksAndInvalidate()
        }

        // 2. Тщательно очищаем все куки текущего зеркала и смежных доменов HDRezka из HTTPCookieStorage.shared
        clearMirrorCookiesFromSharedStorage(for: config.resolvedBaseURL, includeSessionCookie: true)

        // 3. Удаляем сохранённую сессию из Keychain и пересоздаём URLSession
        let scope = config.currentScope
        try credentialStore.delete(account: scope.keychainCookieAccount)
        try credentialStore.delete(account: scope.keychainUserAgentAccount)
        self.accessBlockedUntil = nil
        self.session = Self.makeSession(from: config)
    }

    private func clearMirrorCookiesFromSharedStorage(for baseURL: URL, includeSessionCookie: Bool) {
        let authAndSessionNames: Set<String> = includeSessionCookie
            ? ["dle_user_id", "dle_password", "dle_hash", "PHPSESSID"]
            : ["dle_user_id", "dle_password", "dle_hash"]

        let targetHost = (baseURL.host ?? "")
            .lowercased()
            .replacingOccurrences(of: "www.", with: "")

        if let allCookies = HTTPCookieStorage.shared.cookies {
            for c in allCookies {
                let domain = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let matchesMirror = !targetHost.isEmpty
                    && (domain == targetHost || targetHost.hasSuffix(".\(domain)") || domain.hasSuffix(targetHost))
                let matchesRezka = domain.contains("rezka")
                if includeSessionCookie {
                    if matchesMirror || matchesRezka {
                        HTTPCookieStorage.shared.deleteCookie(c)
                    }
                } else if (matchesMirror || matchesRezka) && authAndSessionNames.contains(c.name) {
                    HTTPCookieStorage.shared.deleteCookie(c)
                }
            }
        }
    }

    /// Прямой вход в аккаунт HDRezka по Email/логину и паролю (`POST /ajax/login/`) строго внутри приложения.
    /// Сохраняет выданные cookies (`dle_user_id`, `dle_password`, `PHPSESSID` + существующий `cf_clearance`/Anubis)
    /// в локальный изолированный `KeychainStore` и прокидывает их в `CatalogClient` и `libmpv`.
    @discardableResult
    public func loginDirect(loginName: String, password: String) async throws -> String {
        let trimmedLogin = loginName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLogin.isEmpty, !password.isEmpty else {
            throw CatalogClientError.siteMessage("Введите логин (или Email) и пароль.")
        }
        return try await performLoginDirectAttempt(
            trimmedLogin: trimmedLogin,
            password: password,
            resetPHPSession: false,
            allowRetryOnAlreadyAuthorized: true
        )
    }

    private func performLoginDirectAttempt(
        trimmedLogin: String,
        password: String,
        resetPHPSession: Bool,
        allowRetryOnAlreadyAuthorized: Bool
    ) async throws -> String {
        let base = config.resolvedBaseURL
        // Всегда вычищаем устаревшие auth-куки перед входом, чтобы сервер не отвечал «сперва выйдите из аккаунта»
        clearMirrorCookiesFromSharedStorage(for: base, includeSessionCookie: resetPHPSession)

        var collectedCookies: [String: String] = parseCookieHeaderMap(storedCookieHeader() ?? "")
        collectedCookies.removeValue(forKey: "dle_user_id")
        collectedCookies.removeValue(forKey: "dle_password")
        collectedCookies.removeValue(forKey: "dle_hash")
        if resetPHPSession {
            collectedCookies.removeValue(forKey: "PHPSESSID")
        }

        // Предварительный лёгкий запрос главной страницы для получения свежего PHPSESSID, если его нет
        if collectedCookies["PHPSESSID"] == nil {
            var preReq = makeRequest(url: base, method: "GET")
            preReq.httpShouldHandleCookies = false
            if !collectedCookies.isEmpty {
                preReq.setValue(serializeCookieMap(collectedCookies), forHTTPHeaderField: "Cookie")
            } else {
                preReq.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            if let (preData, preResp) = try? await performGated(preReq, retryGETOnTimeout: true),
               let preHTTP = preResp as? HTTPURLResponse {
                let preHTML = String(data: preData, encoding: .utf8) ?? ""
                if AntiBotDetector.isChallengePage(html: preHTML, statusCode: preHTTP.statusCode) {
                    throw CatalogClientError.antiBotChallenge(url: base)
                }
                mergeResponseCookies(from: preHTTP, for: base, into: &collectedCookies)
                collectedCookies.removeValue(forKey: "dle_user_id")
                collectedCookies.removeValue(forKey: "dle_password")
                collectedCookies.removeValue(forKey: "dle_hash")
            }
        }

        guard let loginURL = URL(string: "/ajax/login/", relativeTo: base)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }

        var request = makeRequest(url: loginURL, method: "POST")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        if let loginReferer = URL(string: "/login/", relativeTo: base)?.absoluteString {
            request.setValue(loginReferer, forHTTPHeaderField: "Referer")
        }
        if !collectedCookies.isEmpty {
            request.setValue(serializeCookieMap(collectedCookies), forHTTPHeaderField: "Cookie")
        } else {
            request.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        let body = [
            "login_name=\(urlEncode(trimmedLogin))",
            "login_password=\(urlEncode(password))",
            "login_not_save=0"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        let (data, response) = try await performGated(request, retryGETOnTimeout: false)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogClientError.networkFailure("Некорректный ответ зеркала при входе")
        }

        let rawText = String(data: data, encoding: .utf8) ?? ""
        if AntiBotDetector.isChallengePage(html: rawText, statusCode: http.statusCode) {
            throw CatalogClientError.antiBotChallenge(url: base)
        }

        mergeResponseCookies(from: http, for: base, into: &collectedCookies)

        let json = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? [String: Any]
        let successFlag = (json?["success"] as? Bool) == true
        let hasAuthCookies = (collectedCookies["dle_user_id"]?.isEmpty == false) && (collectedCookies["dle_password"]?.isEmpty == false)

        guard successFlag || hasAuthCookies else {
            let hasLoggedEmail = (json?["logged_email"] as? String)?.isEmpty == false
            let serverMsg = Self.parseRegistrationErrorMessage(from: json)
            let lowerMsg = (serverMsg ?? "").lowercased()
            let isAlreadyLoggedInError = hasLoggedEmail
                || lowerMsg.contains("выйти из аккаунта")
                || lowerMsg.contains("выйдите из аккаунта")
                || lowerMsg.contains("уже авторизован")
                || lowerMsg.contains("already authorized")

            if allowRetryOnAlreadyAuthorized && isAlreadyLoggedInError {
                return try await performLoginDirectAttempt(
                    trimmedLogin: trimmedLogin,
                    password: password,
                    resetPHPSession: true,
                    allowRetryOnAlreadyAuthorized: false
                )
            }

            let cleanMsg = (serverMsg?.isEmpty == false)
                ? serverMsg!
                : "Не удалось войти. Проверьте логин/Email и пароль."
            throw CatalogClientError.siteMessage(cleanMsg)
        }

        let finalCookieHeader = serializeCookieMap(collectedCookies)
        try saveWebSession(cookieHeader: finalCookieHeader, userAgent: nil)
        return finalCookieHeader
    }

    // MARK: - Регистрация аккаунта HDRezka (`POST /ajax/registration/`, шаги 1 → 2 → 3)

    /// Шаг 1 + Шаг 2 регистрации на HDRezka: проверяет Email/пароль и отправляет 6-значный код подтверждения на почту.
    public func registerStart(email: String, password: String) async throws {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedEmail.contains("@"), trimmedEmail.contains(".") else {
            throw CatalogClientError.siteMessage("Введите корректный адрес электронной почты.")
        }
        let checks = Self.validateRegistrationPassword(password)
        guard checks.isValid else {
            throw CatalogClientError.siteMessage("Пароль должен содержать минимум 8 символов, строчные и заглавные буквы, цифру и спецсимвол.")
        }

        let base = config.resolvedBaseURL
        var cookies = try await prepareRegistrationCookies(for: base)

        // Шаг 1: проверка email, пароля и правил
        let step1 = try await postRegistrationStep(
            base: base,
            step: 1,
            email: trimmedEmail,
            password: password,
            verifyCode: nil,
            cookies: &cookies
        )
        guard (step1["success"] as? Bool) == true else {
            let msg = Self.parseRegistrationErrorMessage(from: step1)
                ?? "Не удалось проверить данные регистрации. Попробуйте ещё раз."
            throw CatalogClientError.siteMessage(msg)
        }

        // Шаг 2: отправка 6-значного OTP-кода на почту
        let step2 = try await postRegistrationStep(
            base: base,
            step: 2,
            email: trimmedEmail,
            password: password,
            verifyCode: nil,
            cookies: &cookies
        )
        let step2Error = Self.parseRegistrationErrorMessage(from: step2)
        guard (step2["success"] as? Bool) == true && (step2Error == nil || step2Error?.isEmpty == true) else {
            throw CatalogClientError.siteMessage(step2Error ?? "Не удалось отправить код подтверждения на почту.")
        }

        // Сохраняем обновлённый PHPSESSID, чтобы шаг 3 выполнился в той же серверной сессии
        let serialized = serializeCookieMap(cookies)
        if !serialized.isEmpty {
            try? saveWebSession(cookieHeader: serialized, userAgent: nil)
        }
    }

    /// Повторная отправка 6-значного кода подтверждения (`step=2`).
    public func registerResendCode(email: String, password: String) async throws {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = config.resolvedBaseURL
        var cookies = try await prepareRegistrationCookies(for: base)

        let step2 = try await postRegistrationStep(
            base: base,
            step: 2,
            email: trimmedEmail,
            password: password,
            verifyCode: nil,
            cookies: &cookies
        )
        let step2Error = Self.parseRegistrationErrorMessage(from: step2)
        guard (step2["success"] as? Bool) == true && (step2Error == nil || step2Error?.isEmpty == true) else {
            throw CatalogClientError.siteMessage(step2Error ?? "Не удалось повторно отправить код подтверждения.")
        }
    }

    /// Шаг 3 регистрации: подтверждает 6-значный код из письма, создаёт аккаунт и авторизует сессию.
    @discardableResult
    public func registerVerifyCode(email: String, password: String, code: String) async throws -> String {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let digitsOnly = code.filter(\.isNumber)
        guard digitsOnly.count == 6 else {
            throw CatalogClientError.siteMessage("Введите 6-значный код подтверждения из письма.")
        }

        let base = config.resolvedBaseURL
        var cookies = try await prepareRegistrationCookies(for: base)

        let step3 = try await postRegistrationStep(
            base: base,
            step: 3,
            email: trimmedEmail,
            password: password,
            verifyCode: digitsOnly,
            cookies: &cookies
        )

        guard (step3["success"] as? Bool) == true else {
            let msg = Self.parseRegistrationErrorMessage(from: step3)
                ?? "Неверный код подтверждения. Проверьте письмо и попробуйте снова."
            throw CatalogClientError.siteMessage(msg)
        }

        let hasAuthCookies = (cookies["dle_user_id"]?.isEmpty == false) && (cookies["dle_password"]?.isEmpty == false)
        if hasAuthCookies {
            let finalCookieHeader = serializeCookieMap(cookies)
            try saveWebSession(cookieHeader: finalCookieHeader, userAgent: nil)
            return finalCookieHeader
        }

        // Если шаг 3 создал аккаунт, но не выставил DLE-куки напрямую — сразу выполняем прямой вход
        return try await loginDirect(loginName: trimmedEmail, password: password)
    }

    private func prepareRegistrationCookies(for base: URL) async throws -> [String: String] {
        clearMirrorCookiesFromSharedStorage(for: base, includeSessionCookie: false)
        var collectedCookies = parseCookieHeaderMap(storedCookieHeader() ?? "")
        collectedCookies.removeValue(forKey: "dle_user_id")
        collectedCookies.removeValue(forKey: "dle_password")
        collectedCookies.removeValue(forKey: "dle_hash")

        if collectedCookies["PHPSESSID"] == nil,
           let regPageURL = URL(string: "/registration/", relativeTo: base)?.absoluteURL {
            var preReq = makeRequest(url: regPageURL, method: "GET")
            preReq.httpShouldHandleCookies = false
            if !collectedCookies.isEmpty {
                preReq.setValue(serializeCookieMap(collectedCookies), forHTTPHeaderField: "Cookie")
            } else {
                preReq.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            if let (preData, preResp) = try? await performGated(preReq, retryGETOnTimeout: true),
               let preHTTP = preResp as? HTTPURLResponse {
                let preHTML = String(data: preData, encoding: .utf8) ?? ""
                if AntiBotDetector.isChallengePage(html: preHTML, statusCode: preHTTP.statusCode) {
                    throw CatalogClientError.antiBotChallenge(url: base)
                }
                mergeResponseCookies(from: preHTTP, for: base, into: &collectedCookies)
            }
        }
        return collectedCookies
    }

    private func postRegistrationStep(
        base: URL,
        step: Int,
        email: String,
        password: String,
        verifyCode: String?,
        cookies: inout [String: String]
    ) async throws -> [String: Any] {
        guard let regURL = URL(string: "/ajax/registration/", relativeTo: base)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: regURL, method: "POST")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        if let regReferer = URL(string: "/registration/", relativeTo: base)?.absoluteString {
            request.setValue(regReferer, forHTTPHeaderField: "Referer")
        }
        if !cookies.isEmpty {
            request.setValue(serializeCookieMap(cookies), forHTTPHeaderField: "Cookie")
        } else {
            request.setValue(nil, forHTTPHeaderField: "Cookie")
        }

        var params = [
            "step=\(step)",
            "email=\(urlEncode(email))",
            "password=\(urlEncode(password))",
            "rules=1"
        ]
        if let verifyCode {
            params.append("verify_code=\(urlEncode(verifyCode))")
        }
        request.httpBody = params.joined(separator: "&").data(using: .utf8)

        let (data, response) = try await performGated(request, retryGETOnTimeout: false)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogClientError.networkFailure("Некорректный ответ зеркала при регистрации")
        }

        let rawText = String(data: data, encoding: .utf8) ?? ""
        if AntiBotDetector.isChallengePage(html: rawText, statusCode: http.statusCode) {
            throw CatalogClientError.antiBotChallenge(url: base)
        }

        mergeResponseCookies(from: http, for: base, into: &cookies)

        if http.statusCode == 404 {
            throw CatalogClientError.siteMessage("Это зеркало не поддерживает прямую регистрацию. Попробуйте другое зеркало (например, rezka.fi или hdrezka.cm).")
        }

        guard let json = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? [String: Any] else {
            throw CatalogClientError.siteMessage("Зеркало вернуло неожиданный ответ при регистрации (HTTP \(http.statusCode)). Попробуйте другое зеркало.")
        }
        return json
    }

    public static func parseRegistrationErrorMessage(from json: [String: Any]?) -> String? {
        guard let raw = json?["message"] else { return nil }
        if let dict = raw as? [String: Any] {
            for key in ["email", "login_name", "password", "login_password", "verify_code", "code", "rules"] {
                if let text = dict[key] as? String {
                    let cleaned = HDRezkaHTMLParser.cleanHTML(text)
                    if !cleaned.isEmpty { return cleaned }
                }
            }
            for value in dict.values {
                if let text = value as? String {
                    let cleaned = HDRezkaHTMLParser.cleanHTML(text)
                    if !cleaned.isEmpty { return cleaned }
                }
            }
            return nil
        }
        if let str = raw as? String {
            let cleaned = HDRezkaHTMLParser.cleanHTML(str)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    private func parseCookieHeaderMap(_ header: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in header.components(separatedBy: ";") {
            let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty && !val.isEmpty && val != "deleted" {
                result[name] = val
            }
        }
        return result
    }

    private func mergeResponseCookies(from http: HTTPURLResponse, for baseURL: URL, into map: inout [String: String]) {
        var headerFields: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                headerFields[ks] = vs
            }
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: baseURL)
        for c in parsed {
            HTTPCookieStorage.shared.setCookie(c)
            if c.value.isEmpty || c.value == "deleted" {
                map.removeValue(forKey: c.name)
            } else {
                map[c.name] = c.value
            }
        }
    }

    private func serializeCookieMap(_ map: [String: String]) -> String {
        map.keys.sorted().compactMap { k in map[k].map { "\(k)=\($0)" } }.joined(separator: "; ")
    }

    /// Headers to forward into `libmpv` and `PosterImageCache`.
    public func playbackHTTPHeaders() -> (userAgent: String, referer: String, cookie: String?, headers: [String: String]) {
        var headers = config.customHeaders
        let ua = storedUserAgent()
            ?? config.customHeaders["User-Agent"]
            ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        let referer = config.resolvedBaseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        let cookie = storedCookieHeader()

        headers["User-Agent"] = ua
        headers["Referer"] = referer
        headers["Origin"] = config.resolvedBaseURL.scheme.map { "\($0)://\(config.resolvedBaseURL.host ?? "rezka.ag")" } ?? referer
        if let cookie, !cookie.isEmpty {
            headers["Cookie"] = cookie
        }
        return (ua, referer, cookie, headers)
    }

    // MARK: - Stream Failure Diagnosis (`loading failed`)

    public func diagnoseStreamFailure(streamURL: URL?, mpvError: String) async -> StreamFailureDiagnosis {
        let mirrorHost = config.currentScope.mirrorHost
        let hasCookies = hasAnySessionCookies()

        guard let streamURL else {
            return StreamFailureDiagnosis(
                title: "Не удалось получить ссылку на поток",
                reasonDetail: hasCookies
                    ? "Зеркало \(mirrorHost) не вернуло прямой поток. Попробуйте сменить озвучку или обновить сессию."
                    : "Отсутствуют cookies сессии для зеркала \(mirrorHost). Откройте встроенное окно входа/проверки.",
                httpStatusCode: nil,
                hasSessionCookies: hasCookies,
                mirrorHost: mirrorHost
            )
        }

        var probe = makeRequest(url: streamURL, method: "GET")
        probe.timeoutInterval = 7
        probe.setValue("bytes=0-1023", forHTTPHeaderField: "Range")

        do {
            let (data, response) = try await session.data(for: probe)
            if let http = response as? HTTPURLResponse {
                let code = http.statusCode
                let bodySample = String(data: data.prefix(512), encoding: .utf8) ?? ""
                if AntiBotDetector.isChallengePage(html: bodySample, statusCode: code) {
                    return StreamFailureDiagnosis(
                        title: "Поток заблокирован антибот-проверкой (HTTP \(code))",
                        reasonDetail: "CDN зеркала \(mirrorHost) требует свежие cookies проверки безопасности (Cloudflare / Anubis).",
                        httpStatusCode: code,
                        hasSessionCookies: hasCookies,
                        mirrorHost: mirrorHost
                    )
                }
                if code == 401 || code == 403 {
                    return StreamFailureDiagnosis(
                        title: "Отказ доступа к потоку (HTTP \(code))",
                        reasonDetail: hasCookies
                            ? "Срок действия токена потока или cookies для \(mirrorHost) истёк. Переоткройте сессию во встроенном окне."
                            : "Отсутствуют cookies сессии для \(mirrorHost). Войдите или пройдите антибот-проверку внутри приложения.",
                        httpStatusCode: code,
                        hasSessionCookies: hasCookies,
                        mirrorHost: mirrorHost
                    )
                }
                if code >= 400 {
                    return StreamFailureDiagnosis(
                        title: "Ошибка сервера потока (HTTP \(code))",
                        reasonDetail: "CDN (\(streamURL.host ?? "сервер")) вернул HTTP \(code). Зеркало: \(mirrorHost).",
                        httpStatusCode: code,
                        hasSessionCookies: hasCookies,
                        mirrorHost: mirrorHost
                    )
                }
                let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "неизвестен"
                return StreamFailureDiagnosis(
                    title: "Ошибка декодирования потока (\(mpvError))",
                    reasonDetail: "HTTP \(code), Content-Type: \(contentType), зеркало: \(mirrorHost), cookies: \(hasCookies ? "есть" : "нет").",
                    httpStatusCode: code,
                    hasSessionCookies: hasCookies,
                    mirrorHost: mirrorHost
                )
            }
        } catch {
            return StreamFailureDiagnosis(
                title: "Сбой соединения с CDN потока",
                reasonDetail: "\(error.localizedDescription) · Зеркало: \(mirrorHost) · Cookies: \(hasCookies ? "есть" : "нет").",
                httpStatusCode: nil,
                hasSessionCookies: hasCookies,
                mirrorHost: mirrorHost
            )
        }

        return StreamFailureDiagnosis(
            title: "Не удалось загрузить видеопоток (\(mpvError))",
            reasonDetail: "Зеркало: \(mirrorHost) · Cookies: \(hasCookies ? "сохранены" : "отсутствуют").",
            httpStatusCode: nil,
            hasSessionCookies: hasCookies,
            mirrorHost: mirrorHost
        )
    }

    // MARK: - Mirror Connection Test

    public func checkConnection(mirrorURL: URL? = nil) async -> MirrorConnectionStatus {
        let target = mirrorURL ?? config.resolvedBaseURL
        let start = CFAbsoluteTimeGetCurrent()
        let request = makeRequest(url: target, method: "GET")

        do {
            let (data, response) = try await performGated(request, retryGETOnTimeout: false)
            let latencyMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return .blocked(reason: "Некорректный ответ сервера")
            }
            let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) ?? ""
            if http.statusCode == 403 || http.statusCode == 429
                || html.contains("ОШИБКА ДОСТУПА")
                || html.contains("причина: Breakdown") {
                accessBlockedUntil = Date().addingTimeInterval(300)
                return .antiBotRequired(latencyMs: latencyMs)
            }
            if AntiBotDetector.isChallengePage(html: html, statusCode: http.statusCode) {
                return .antiBotRequired(latencyMs: latencyMs)
            }
            if (200..<300).contains(http.statusCode) {
                return .ok(latencyMs: latencyMs)
            }
            return .blocked(reason: "HTTP \(http.statusCode)")
        } catch {
            return .blocked(reason: error.localizedDescription)
        }
    }

    /// Последовательно и вежливо проверяет известные зеркала HDRezka (без массовых параллельных запросов)
    /// и возвращает до 3 рабочих адресов без антибота. Вызывается только вручную пользователем в Настройках.
    public func findWorkingMirrors() async -> [String] {
        var seenHosts = Set<String>()
        var candidates: [URL] = []
        let allInputs = [config.baseURL] + MirrorConfig.builtInMirrors + MirrorConfig.knownProbeMirrors
        for raw in allInputs {
            if let norm = MirrorConfig.normalizeMirrorURLString(raw),
               let url = URL(string: norm),
               let host = url.host?.lowercased(),
               seenHosts.insert(host).inserted {
                candidates.append(url)
            }
        }

        let ua = playbackHTTPHeaders().userAgent
        let probeCfg = URLSessionConfiguration.ephemeral
        probeCfg.timeoutIntervalForRequest = 7
        probeCfg.httpAdditionalHeaders = [
            "User-Agent": ua,
            "Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.5"
        ]
        if config.proxy.enabled {
            probeCfg.connectionProxyDictionary = Self.proxyDictionary(from: config.proxy)
        }
        let probeSession = URLSession(configuration: probeCfg)
        defer { probeSession.finishTasksAndInvalidate() }

        var uniqueFinalHosts = Set<String>()
        var found: [String] = []
        for (idx, candidateURL) in candidates.enumerated() {
            if Task.isCancelled || found.count >= 3 { break }
            if idx > 0 {
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
            guard let (data, resp) = try? await probeSession.data(from: candidateURL),
                  let http = resp as? HTTPURLResponse,
                  http.statusCode == 200 else {
                continue
            }
            let html = String(data: data, encoding: .utf8) ?? ""
            guard !AntiBotDetector.isChallengePage(html: html, statusCode: http.statusCode),
                  !html.contains("ОШИБКА ДОСТУПА"),
                  !html.contains("причина: Breakdown"),
                  html.contains("b-content__inline_item") || html.contains("loginForm") || html.contains("b-topnav") else {
                continue
            }
            let finalURLString = resp.url?.absoluteString ?? candidateURL.absoluteString
            if let normalized = MirrorConfig.normalizeMirrorURLString(finalURLString),
               uniqueFinalHosts.insert(MirrorConfig.displayHost(of: normalized)).inserted {
                found.append(normalized)
            }
        }
        return found
    }

    /// Читает никнейм пользователя, признак подписки HDRezka Premium и URL аватарки со страницы `/settings/`.
    public func fetchAccountProfile() async -> (nickname: String?, isPremium: Bool, avatarURL: URL?) {
        guard isAuthenticated(),
              let url = URL(string: "/settings/", relativeTo: config.resolvedBaseURL)?.absoluteURL,
              let html = try? await fetchHTML(url: url) else {
            return (nil, false, nil)
        }
        let nick = HDRezkaHTMLParser.parseAccountNickname(from: html)
        let isPrem = html.contains("b-tophead-premuser")
        let avatar = HDRezkaHTMLParser.parseAccountAvatarURL(from: html, baseURL: config.resolvedBaseURL)
        return (nick, isPrem, avatar)
    }

    // MARK: - Discovery, Search & Autocomplete (with Pagination)

    public func fetchCatalog(filter: CatalogFilter) async throws -> [MediaItem] {
        try await fetchCatalogPage(filter: filter).items
    }

    public func fetchCatalogPage(filter: CatalogFilter) async throws -> (items: [MediaItem], hasMore: Bool) {
        let base = config.resolvedBaseURL
        var pathParts: [String] = []
        if let type = filter.contentType {
            pathParts.append(type.rawValue)
        }
        if let genre = filter.genre, !genre.isEmpty {
            pathParts.append(genre)
        }
        if let year = filter.year {
            pathParts.append("best/\(year)")
        }

        var path = "/" + pathParts.joined(separator: "/")
        if !path.hasSuffix("/") { path += "/" }
        if filter.page > 1 {
            path += "page/\(filter.page)/"
        }

        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        var queryItems: [URLQueryItem] = [URLQueryItem(name: "filter", value: filter.sort.rawValue)]
        if let country = filter.country, !country.isEmpty {
            queryItems.append(URLQueryItem(name: "country", value: country))
        }
        components?.queryItems = queryItems

        guard let url = components?.url else { throw CatalogClientError.invalidURL }
        do {
            let html = try await fetchHTML(url: url)
            if filter.contentType == nil && filter.genre == nil && filter.year == nil && filter.page == 1 {
                let homeUpdates = HDRezkaHTMLParser.parseSeriesUpdates(from: html, baseURL: config.resolvedBaseURL)
                if !homeUpdates.isEmpty {
                    self.cachedHomeUpdates = homeUpdates
                }
            }
            let items = HDRezkaHTMLParser.parseCatalogItems(from: html, baseURL: config.resolvedBaseURL)
            let hasMore = !items.isEmpty && HDRezkaHTMLParser.hasNextPage(in: html, currentPage: filter.page)
            return (items, hasMore)
        } catch CatalogClientError.httpStatus(404) {
            return ([], false)
        }
    }

    public func fetchCollections(page: Int = 1) async throws -> (items: [CollectionItem], hasMore: Bool) {
        let base = config.resolvedBaseURL
        let path = page > 1 ? "/collections/page/\(page)/" : "/collections/"
        let url = base.appendingPathComponent(path)
        do {
            let html = try await fetchHTML(url: url)
            let items = HDRezkaHTMLParser.parseCollections(from: html, baseURL: base)
            let hasMore = !items.isEmpty && HDRezkaHTMLParser.hasNextPage(in: html, currentPage: page)
            return (items, hasMore)
        } catch CatalogClientError.httpStatus(404) {
            return ([], false)
        }
    }

    public func fetchCollectionItems(
        collectionURL: URL,
        page: Int = 1,
        sort: CatalogSort = .popular
    ) async throws -> (items: [MediaItem], hasMore: Bool) {
        let base = config.resolvedBaseURL
        var path = collectionURL.path
        if !path.hasPrefix("/") { path = "/" + path }
        if !path.hasSuffix("/") { path += "/" }
        if page > 1 {
            path += "page/\(page)/"
        }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "filter", value: sort.rawValue)]
        guard let url = components?.url else { throw CatalogClientError.invalidURL }
        do {
            let html = try await fetchHTML(url: url)
            let items = HDRezkaHTMLParser.parseCatalogItems(from: html, baseURL: base)
            let hasMore = !items.isEmpty && HDRezkaHTMLParser.hasNextPage(in: html, currentPage: page)
            return (items, hasMore)
        } catch CatalogClientError.httpStatus(404) {
            return ([], false)
        }
    }

    public func search(query: String, page: Int = 1) async throws -> [MediaItem] {
        try await searchPage(query: query, page: page).items
    }

    public func searchPage(query: String, page: Int = 1) async throws -> (items: [MediaItem], hasMore: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], false) }

        var components = URLComponents(url: config.resolvedBaseURL.appendingPathComponent("/search/"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "do", value: "search"),
            URLQueryItem(name: "subaction", value: "search"),
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "page", value: "\(page)")
        ]
        guard let url = components?.url else { throw CatalogClientError.invalidURL }
        do {
            let html = try await fetchHTML(url: url)
            let items = HDRezkaHTMLParser.parseCatalogItems(from: html, baseURL: config.resolvedBaseURL)
            let hasMore = !items.isEmpty && HDRezkaHTMLParser.hasNextPage(in: html, currentPage: page)
            return (items, hasMore)
        } catch CatalogClientError.httpStatus(404) {
            return ([], false)
        }
    }

    public func fetchSearchSuggestions(query: String) async throws -> [MediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        guard let url = URL(string: "/engine/ajax/search.php", relativeTo: config.resolvedBaseURL) else {
            throw CatalogClientError.invalidURL
        }

        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = "q=\(urlEncode(trimmed))".data(using: .utf8)

        let (data, response) = try await performGated(request, retryGETOnTimeout: false)
        guard let http = response as? HTTPURLResponse else { return [] }
        let html = String(data: data, encoding: .utf8) ?? ""
        if http.statusCode == 403 || http.statusCode == 429
            || html.contains("ОШИБКА ДОСТУПА")
            || html.contains("причина: Breakdown") {
            accessBlockedUntil = Date().addingTimeInterval(300)
            throw CatalogClientError.antiBotChallenge(url: config.resolvedBaseURL)
        }
        if AntiBotDetector.isChallengePage(html: html, statusCode: http.statusCode) {
            throw CatalogClientError.antiBotChallenge(url: config.resolvedBaseURL)
        }
        return HDRezkaHTMLParser.parseSearchSuggestions(from: html, baseURL: config.resolvedBaseURL)
    }

    // MARK: - Bookmark Folders & Favorites Synchronization (`/favorites/` + `/ajax/favorites/`)

    public func fetchBookmarkFolders() async throws -> [BookmarkFolder] {
        guard let url = URL(string: "/favorites/", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        let html = try await fetchHTML(url: url)
        return HDRezkaHTMLParser.parseBookmarkFolders(from: html)
    }

    public func fetchBookmarks(folderId: String? = nil, page: Int = 1) async throws -> [MediaItem] {
        try await fetchBookmarksPage(folderId: folderId, page: page).items
    }

    public func fetchBookmarksPage(folderId: String? = nil, page: Int = 1) async throws -> (items: [MediaItem], hasMore: Bool) {
        if let folderId, !folderId.isEmpty {
            var path = "/favorites/\(folderId)/"
            if page > 1 { path += "page/\(page)/" }
            guard let url = URL(string: path, relativeTo: config.resolvedBaseURL)?.absoluteURL else {
                throw CatalogClientError.invalidURL
            }
            do {
                let html = try await fetchHTML(url: url)
                let items = HDRezkaHTMLParser.parseCatalogItems(from: html, baseURL: config.resolvedBaseURL)
                let hasMore = !items.isEmpty && HDRezkaHTMLParser.hasNextPage(in: html, currentPage: page)
                return (items, hasMore)
            } catch CatalogClientError.httpStatus(404) {
                return ([], false)
            }
        }

        guard let url = URL(string: "/favorites/", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        let html = try await fetchHTML(url: url)
        let directItems = HDRezkaHTMLParser.parseCatalogItems(from: html, baseURL: config.resolvedBaseURL)
        if !directItems.isEmpty {
            let hasMore = HDRezkaHTMLParser.hasNextPage(in: html, currentPage: page)
            return (directItems, hasMore)
        }
        let folders = HDRezkaHTMLParser.parseBookmarkFolders(from: html)
        if let firstFolder = folders.first {
            return try await fetchBookmarksPage(folderId: firstFolder.id, page: page)
        }
        return ([], false)
    }

    @discardableResult
    private func postFavoritesAction(params: [(String, String)], fallbackError: String) async throws -> [String: Any] {
        guard let url = URL(string: "/ajax/favorites/", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        request.httpBody = params.map { "\($0.0)=\(urlEncode($0.1))" }.joined(separator: "&").data(using: .utf8)

        let (data, response) = try await performGated(request, retryGETOnTimeout: false)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogClientError.networkFailure("Пустой ответ от сервера закладок")
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        if AntiBotDetector.isChallengePage(html: raw, statusCode: http.statusCode) {
            throw CatalogClientError.antiBotChallenge(url: config.resolvedBaseURL)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? [String: Any] else {
            throw CatalogClientError.siteMessage(fallbackError)
        }
        guard (json["success"] as? Bool) == true else {
            let msg = (json["message"] as? String).map(HDRezkaHTMLParser.cleanHTML)
            throw CatalogClientError.siteMessage((msg?.isEmpty == false) ? msg! : fallbackError)
        }
        return json
    }

    public func createBookmarkFolder(name: String) async throws -> BookmarkFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CatalogClientError.siteMessage("Введите название папки закладок.")
        }
        let json = try await postFavoritesAction(
            params: [("name", trimmed), ("action", "add_cat")],
            fallbackError: "Не удалось создать папку закладок."
        )
        let id = (json["id"] as? Int).map(String.init) ?? (json["id"] as? String) ?? ""
        guard !id.isEmpty, id != "0" else {
            throw CatalogClientError.siteMessage("Сервер не вернул идентификатор новой папки.")
        }
        let serverName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return BookmarkFolder(id: id, name: (serverName?.isEmpty == false) ? serverName! : trimmed, count: 0)
    }

    public func renameBookmarkFolder(id: String, name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await postFavoritesAction(
            params: [("cat_id", id), ("name", trimmed), ("action", "change_cat_name")],
            fallbackError: "Не удалось переименовать папку."
        )
    }

    public func deleteBookmarkFolder(id: String) async throws {
        try await postFavoritesAction(
            params: [("cat_id", id), ("action", "remove_cat")],
            fallbackError: "Не удалось удалить папку."
        )
    }

    public func toggleBookmarkInFolder(postId: String, folderId: String) async throws {
        try await postFavoritesAction(
            params: [("post_id", postId), ("cat_id", folderId), ("action", "add_post")],
            fallbackError: "Не удалось изменить закладку в папке."
        )
    }

    public func removeBookmarkFromFolder(postId: String, folderId: String) async throws {
        try await postFavoritesAction(
            params: [("items[]", postId), ("cat_id", folderId), ("action", "remove_items")],
            fallbackError: "Не удалось убрать тайтл из папки закладок."
        )
    }

    public func moveBookmark(postId: String, fromFolderId: String, toFolderId: String) async throws {
        try await postFavoritesAction(
            params: [
                ("items[]", postId),
                ("from_cat_id", fromFolderId),
                ("to_cat_id", toFolderId),
                ("action", "change_items_cat")
            ],
            fallbackError: "Не удалось перенести закладку в другую папку."
        )
    }

    public func toggleBookmarkRemote(postId: String, folderId: String? = nil) async throws {
        guard let url = URL(string: "/ajax/favorites/", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        var body = "post_id=\(urlEncode(postId))&action=add_post"
        if let folderId, !folderId.isEmpty {
            body += "&cat_id=\(urlEncode(folderId))"
        }
        request.httpBody = body.data(using: .utf8)
        _ = try? await performGated(request, retryGETOnTimeout: false)
    }

    public func removeContinueWatchingEntry(saveId: String) async throws {
        guard let url = URL(string: "/engine/ajax/cdn_saves_remove.php", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = "id=\(urlEncode(saveId))".data(using: .utf8)
        let (data, _) = try await performGated(request, retryGETOnTimeout: false)
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           (json["success"] as? Bool) == false {
            let msg = (json["message"] as? String).map(HDRezkaHTMLParser.cleanHTML) ?? "Не удалось удалить запись из истории."
            throw CatalogClientError.siteMessage(msg)
        }
    }

    // MARK: - Trailer, Site Rating Vote, Schedule Watched Sync, Comments & QuickInfo

    public func fetchTrailerURL(postId: String) async throws -> URL? {
        guard let url = URL(string: "/engine/ajax/gettrailervideo.php", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = "id=\(urlEncode(postId))".data(using: .utf8)

        let (data, _) = try await performGated(request, retryGETOnTimeout: false, priority: .high)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (json["success"] as? Bool) == true,
              let code = json["code"] as? String else {
            return nil
        }
        return HDRezkaHTMLParser.parseTrailerURL(fromCode: code)
    }

    public func voteSiteRating(postId: String, score: Int) async throws -> SiteRatingInfo {
        let clamped = min(max(score, 1), 10)
        var components = URLComponents(url: config.resolvedBaseURL.appendingPathComponent("/engine/ajax/rating.php"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "news_id", value: postId),
            URLQueryItem(name: "go_rate", value: "\(clamped)"),
            URLQueryItem(name: "skin", value: "hdrezka")
        ]
        guard let url = components?.url else { throw CatalogClientError.invalidURL }
        var request = makeRequest(url: url, method: "GET")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")

        let (data, _) = try await performGated(request, retryGETOnTimeout: false)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CatalogClientError.siteMessage("Не удалось отправить оценку.")
        }
        guard (json["success"] as? Bool) == true else {
            let msg = (json["message"] as? String).map(HDRezkaHTMLParser.cleanHTML)
            throw CatalogClientError.siteMessage((msg?.isEmpty == false) ? msg! : "Сайт не принял оценку (возможно, вы уже голосовали).")
        }
        let numStr = (json["num"] as? NSNumber)?.stringValue ?? (json["num"] as? String) ?? "0"
        let votesStr = (json["votes"] as? NSNumber)?.stringValue ?? (json["votes"] as? String) ?? "0"
        return SiteRatingInfo(
            value: Double(numStr.replacingOccurrences(of: ",", with: ".")) ?? 0,
            votes: Int(votesStr.filter(\.isNumber)) ?? 0,
            canVote: false
        )
    }

    public func toggleScheduleEpisodeWatched(scheduleWatchId: String) async throws {
        guard let url = URL(string: "/engine/ajax/schedule_watched.php", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = "id=\(urlEncode(scheduleWatchId))".data(using: .utf8)

        let (data, _) = try await performGated(request, retryGETOnTimeout: false)
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           (json["success"] as? Bool) != true {
            let msg = (json["message"] as? String).map(HDRezkaHTMLParser.cleanHTML) ?? "Не удалось синхронизировать отметку просмотра."
            throw CatalogClientError.siteMessage(msg)
        }
    }

    public func fetchCommentsPage(postId: String, page: Int) async throws -> (reviews: [TitleReview], hasMore: Bool) {
        var components = URLComponents(url: config.resolvedBaseURL.appendingPathComponent("/ajax/get_comments/"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "t", value: "\(Int(Date().timeIntervalSince1970 * 1000))"),
            URLQueryItem(name: "news_id", value: postId),
            URLQueryItem(name: "cstart", value: "\(page)"),
            URLQueryItem(name: "type", value: "0"),
            URLQueryItem(name: "comment_id", value: "0"),
            URLQueryItem(name: "skin", value: "hdrezka")
        ]
        guard let url = components?.url else { throw CatalogClientError.invalidURL }
        var request = makeRequest(url: url, method: "GET")
        request.timeoutInterval = min(config.requestTimeoutSeconds, 10)
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")

        let (data, _) = try await performGated(request, retryGETOnTimeout: false, priority: .low)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ([], false)
        }
        let commentsHTML = (json["comments"] as? String) ?? ""
        let navHTML = (json["navigation"] as? String) ?? ""
        let parsed = HDRezkaHTMLParser.parseReviews(from: commentsHTML, limit: 40)
        let hasMore = !parsed.isEmpty && HDRezkaHTMLParser.parseCommentsAJAXHasNextPage(navigationHTML: navHTML, currentPage: page)
        return (parsed, hasMore)
    }

    public func toggleCommentLike(commentId: String) async throws -> (likesCount: Int, isLiked: Bool) {
        var components = URLComponents(url: config.resolvedBaseURL.appendingPathComponent("/engine/ajax/comments_like.php"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "id", value: commentId)]
        guard let url = components?.url else { throw CatalogClientError.invalidURL }
        var request = makeRequest(url: url, method: "GET")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")

        let (data, _) = try await performGated(request, retryGETOnTimeout: false)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (json["success"] as? Bool) == true,
              let count = (json["count"] as? NSNumber)?.intValue else {
            let msg = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String).map(HDRezkaHTMLParser.cleanHTML)
            throw CatalogClientError.siteMessage(msg ?? "Войдите в аккаунт, чтобы оценивать отзывы.")
        }
        let isLiked = (json["type"] as? String) != "minus"
        return (count, isLiked)
    }

    public func fetchQuickInfo(postId: String) async throws -> QuickPreviewInfo? {
        guard let url = URL(string: "/engine/ajax/quick_content.php", relativeTo: config.resolvedBaseURL)?.absoluteURL else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = "id=\(urlEncode(postId))&is_touch=1".data(using: .utf8)

        let (data, response) = try await performGated(request, retryGETOnTimeout: true, priority: .high)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        return HDRezkaHTMLParser.parseQuickInfo(from: html)
    }

    public func fetchWatchHistoryEntries() async throws -> [ServerWatchHistoryEntry] {
        guard let url = URL(string: "/continue/", relativeTo: config.resolvedBaseURL) else {
            throw CatalogClientError.invalidURL
        }
        let html = try await fetchHTML(url: url)
        return HDRezkaHTMLParser.parseWatchHistory(from: html, baseURL: config.resolvedBaseURL)
    }

    public func fetchWatchHistory() async throws -> [MediaItem] {
        let entries = try await fetchWatchHistoryEntries()
        return entries.map(\.item)
    }

    public func lastCachedHomeSeriesUpdates() -> [SeriesUpdateItem] {
        cachedHomeUpdates
    }

    public func fetchLatestSeriesUpdates() async throws -> [SeriesUpdateItem] {
        // На HDRezka виджет «Последние обновления сериалов» (`b-seriesupdate__block`) находится на главной странице `/`
        let homeHTML = try await fetchHTML(url: config.resolvedBaseURL)
        let homeParsed = HDRezkaHTMLParser.parseSeriesUpdates(from: homeHTML, baseURL: config.resolvedBaseURL)
        if !homeParsed.isEmpty {
            self.cachedHomeUpdates = homeParsed
            return homeParsed
        }
        guard let seriesURL = URL(string: "/series/", relativeTo: config.resolvedBaseURL) else {
            throw CatalogClientError.invalidURL
        }
        let seriesHTML = try await fetchHTML(url: seriesURL)
        let seriesParsed = HDRezkaHTMLParser.parseSeriesUpdates(from: seriesHTML, baseURL: config.resolvedBaseURL)
        if !seriesParsed.isEmpty {
            self.cachedHomeUpdates = seriesParsed
        }
        return seriesParsed
    }

    // MARK: - Detail, Streams & Progress Sync

    public func fetchDetail(for pageURL: URL) async throws -> MediaDetail {
        let html = try await fetchHTML(url: pageURL, priority: .high)
        return HDRezkaHTMLParser.parseDetailPage(from: html, pageURL: pageURL, baseURL: config.resolvedBaseURL)
    }

    public func fetchPersonProfile(personURL: URL) async throws -> PersonProfile {
        let html = try await fetchHTML(url: personURL, priority: .high)
        return HDRezkaHTMLParser.parsePersonProfile(from: html, pageURL: personURL, baseURL: config.resolvedBaseURL)
    }

    public struct StreamFetchResult: Sendable {
        public let bundle: StreamBundle
        public let updatedSeasons: [SeasonInfo]?
        public let resolvedSeason: Int
        public let resolvedEpisode: Int
    }

    public func fetchStream(
        titleId: String,
        translatorId: String,
        dubbing: DubbingTrack? = nil,
        isSeries: Bool,
        season: Int = 1,
        episode: Int = 1,
        favs: String? = nil,
        refererPageURL: URL? = nil
    ) async throws -> StreamBundle {
        let res = try await fetchStreamWithSeasons(
            titleId: titleId,
            translatorId: translatorId,
            dubbing: dubbing,
            isSeries: isSeries,
            season: season,
            episode: episode,
            favs: favs,
            refererPageURL: refererPageURL
        )
        return res.bundle
    }

    /// Fetches CDN stream URLs for a movie (`get_movie` with camrip/ads/director flags)
    /// or series (`get_stream`, falling back to `get_episodes` if the chosen dubbing has a different episode list).
    public func fetchStreamWithSeasons(
        titleId: String,
        translatorId: String,
        dubbing: DubbingTrack? = nil,
        isSeries: Bool,
        season: Int = 1,
        episode: Int = 1,
        favs: String? = nil,
        refererPageURL: URL? = nil
    ) async throws -> StreamFetchResult {
        if isSeries {
            var streamParams: [(String, String)] = [
                ("id", titleId),
                ("translator_id", translatorId),
                ("season", "\(season)"),
                ("episode", "\(episode)")
            ]
            if let favs, !favs.isEmpty {
                streamParams.append(("favs", favs))
            }
            streamParams.append(("action", "get_stream"))

            if let json = try? await postCDNRequest(params: streamParams, refererPageURL: refererPageURL),
               let rawStreams = json["url"] as? String, !rawStreams.isEmpty {
                let subs = json["subtitle"] as? String
                let bundle = StreamDeobfuscator.parseStreams(from: rawStreams, subtitlesRaw: subs)
                if !bundle.sources.isEmpty {
                    let updatedSeasons = (json["episodes"] as? String).map(HDRezkaHTMLParser.parseSeasons)
                    return StreamFetchResult(
                        bundle: bundle,
                        updatedSeasons: (updatedSeasons?.isEmpty == false) ? updatedSeasons : nil,
                        resolvedSeason: season,
                        resolvedEpisode: episode
                    )
                }
            }

            // Fallback: request `action=get_episodes` for this dubbing (discovers available seasons/episodes + default stream)
            var epParams: [(String, String)] = [
                ("id", titleId),
                ("translator_id", translatorId)
            ]
            if let favs, !favs.isEmpty {
                epParams.append(("favs", favs))
            }
            epParams.append(("action", "get_episodes"))

            let epJSON = try await postCDNRequest(params: epParams, refererPageURL: refererPageURL)
            let episodesHTML = (epJSON["episodes"] as? String) ?? ""
            let parsedSeasons = HDRezkaHTMLParser.parseSeasons(from: episodesHTML)
            let targetSeason = parsedSeasons.first(where: { $0.number == season }) ?? parsedSeasons.first
            let targetEpisode = targetSeason?.episodes.first(where: { $0.episode == episode }) ?? targetSeason?.episodes.first
            let resolvedS = targetSeason?.number ?? season
            let resolvedE = targetEpisode?.episode ?? episode

            // Используем `epJSON["url"]` ТОЛЬКО если HTML явно подтверждает, что активная серия в ответе == (resolvedS, resolvedE).
            // Иначе HDRezka могла вернуть поток последней/другой серии — тогда обязательно запрашиваем точный `action=get_stream`.
            let activeInResp = HDRezkaHTMLParser.parseInitialStreamSeasonEpisode(from: episodesHTML)
            if activeInResp.season == resolvedS,
               activeInResp.episode == resolvedE,
               let rawStreams = epJSON["url"] as? String, !rawStreams.isEmpty {
                let subs = epJSON["subtitle"] as? String
                let bundle = StreamDeobfuscator.parseStreams(from: rawStreams, subtitlesRaw: subs)
                if !bundle.sources.isEmpty {
                    return StreamFetchResult(
                        bundle: bundle,
                        updatedSeasons: parsedSeasons.isEmpty ? nil : parsedSeasons,
                        resolvedSeason: resolvedS,
                        resolvedEpisode: resolvedE
                    )
                }
            }

            // Final request for the resolved valid season/episode of this dubbing
            var retryParams: [(String, String)] = [
                ("id", titleId),
                ("translator_id", translatorId),
                ("season", "\(resolvedS)"),
                ("episode", "\(resolvedE)")
            ]
            if let favs, !favs.isEmpty {
                retryParams.append(("favs", favs))
            }
            retryParams.append(("action", "get_stream"))

            let retryJSON = try await postCDNRequest(params: retryParams, refererPageURL: refererPageURL)
            guard let rawStreams = retryJSON["url"] as? String, !rawStreams.isEmpty else {
                let msg = retryJSON["message"] as? String ?? "Озвучка недоступна для выбранной серии"
                throw CatalogClientError.streamUnavailable(msg)
            }
            let subs = retryJSON["subtitle"] as? String
            return StreamFetchResult(
                bundle: StreamDeobfuscator.parseStreams(from: rawStreams, subtitlesRaw: subs),
                updatedSeasons: parsedSeasons.isEmpty ? nil : parsedSeasons,
                resolvedSeason: resolvedS,
                resolvedEpisode: resolvedE
            )
        } else {
            // Movie / standalone Cartoon / standalone Anime film (`action=get_movie`)
            var movieParams: [(String, String)] = [
                ("id", titleId),
                ("translator_id", translatorId),
                ("is_camrip", (dubbing?.isCamrip == true) ? "1" : "0"),
                ("is_ads", (dubbing?.isAds == true) ? "1" : "0"),
                ("is_director", (dubbing?.isDirector == true) ? "1" : "0")
            ]
            if let favs, !favs.isEmpty {
                movieParams.append(("favs", favs))
            }
            movieParams.append(("action", "get_movie"))

            let json = try await postCDNRequest(params: movieParams, refererPageURL: refererPageURL)
            if let success = json["success"] as? Bool, !success {
                let msg = json["message"] as? String ?? "Зеркало отклонило смену озвучки"
                throw CatalogClientError.streamUnavailable(msg)
            }
            guard let rawStreams = json["url"] as? String, !rawStreams.isEmpty else {
                throw CatalogClientError.streamUnavailable("Пустой список потоков для выбранной озвучки")
            }
            let subs = json["subtitle"] as? String
            return StreamFetchResult(
                bundle: StreamDeobfuscator.parseStreams(from: rawStreams, subtitlesRaw: subs),
                updatedSeasons: nil,
                resolvedSeason: 1,
                resolvedEpisode: 1
            )
        }
    }

    private func postCDNRequest(
        params: [(String, String)],
        refererPageURL: URL?
    ) async throws -> [String: Any] {
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: "/ajax/get_cdn_series/?t=\(timestamp)", relativeTo: config.resolvedBaseURL) else {
            throw CatalogClientError.invalidURL
        }

        var request = makeRequest(url: url, method: "POST")
        if let refererPageURL {
            request.setValue(refererPageURL.absoluteString, forHTTPHeaderField: "Referer")
        }
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.httpBody = params
            .map { "\($0.0)=\(urlEncode($0.1))" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await performGated(request, retryGETOnTimeout: false, priority: .high)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogClientError.networkFailure("Пустой ответ от сервера")
        }
        let rawString = String(data: data, encoding: .utf8) ?? ""
        if http.statusCode == 403 || http.statusCode == 429
            || rawString.contains("ОШИБКА ДОСТУПА")
            || rawString.contains("причина: Breakdown") {
            accessBlockedUntil = Date().addingTimeInterval(300)
            throw CatalogClientError.antiBotChallenge(url: config.resolvedBaseURL)
        }
        if AntiBotDetector.isChallengePage(html: rawString, statusCode: http.statusCode) {
            throw CatalogClientError.antiBotChallenge(url: config.resolvedBaseURL)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogClientError.httpStatus(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CatalogClientError.streamUnavailable("Некорректный JSON от зеркала")
        }
        return json
    }

    public func syncProgress(_ item: PendingProgressSyncItem) async throws {
        guard isAuthenticated() else { return }
        guard let url = URL(string: "/ajax/send_save/", relativeTo: config.resolvedBaseURL) else {
            throw CatalogClientError.invalidURL
        }
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let body = [
            "post_id=\(urlEncode(item.titleId))",
            "translator_id=\(urlEncode(item.dubbingId ?? "0"))",
            "season=\(item.season)",
            "episode=\(item.episode)",
            "current_time=\(Int(item.positionSeconds))",
            "duration=\(Int(max(item.durationSeconds, 0)))"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        let (_, response) = try await performGated(request, retryGETOnTimeout: false, priority: .low)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogClientError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    // MARK: - Networking

    private func performGated(
        _ request: URLRequest,
        retryGETOnTimeout: Bool = true,
        priority: RequestPriority = .normal
    ) async throws -> (Data, URLResponse) {
        if Task.isCancelled {
            throw CancellationError()
        }
        if let blockedUntil = accessBlockedUntil, blockedUntil > Date() {
            throw CatalogClientError.antiBotChallenge(url: request.url ?? config.resolvedBaseURL)
        }
        try await requestGate.acquire(priority: priority)
        if Task.isCancelled {
            await requestGate.release()
            throw CancellationError()
        }
        // Строго последовательная подача запросов к зеркалу HDRezka (1 одновременно) с мягкой паузой (180–260 мс),
        // чтобы не создавать всплески нагрузки и при этом сохранять быстрые переходы между страницами.
        let minSpacing = Double.random(in: 0.18...0.26)
        let elapsed = Date().timeIntervalSince(lastRequestStartedAt)
        if elapsed < minSpacing {
            try? await Task.sleep(nanoseconds: UInt64((minSpacing - elapsed) * 1_000_000_000))
        }
        if Task.isCancelled {
            await requestGate.release()
            throw CancellationError()
        }
        lastRequestStartedAt = Date()
        do {
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch let err as URLError where retryGETOnTimeout
                && (request.httpMethod ?? "GET") == "GET"
                && err.code == .networkConnectionLost {
                try? await Task.sleep(nanoseconds: 650_000_000)
                result = try await session.data(for: request)
            }
            await requestGate.release()
            // Единый предохранитель (circuit breaker) для ВСЕХ запросов (GET и POST):
            // при получении 403/429 или страницы Error 101 мгновенно останавливаем запросы на 5 минут.
            if let http = result.1 as? HTTPURLResponse {
                if http.statusCode == 403 || http.statusCode == 429 {
                    accessBlockedUntil = Date().addingTimeInterval(300)
                } else if result.0.count < 24_000,
                          let text = String(data: result.0, encoding: .utf8),
                          (text.contains("ОШИБКА ДОСТУПА") || text.contains("причина: Breakdown")) {
                    accessBlockedUntil = Date().addingTimeInterval(300)
                }
            }
            return result
        } catch {
            await requestGate.release()
            throw error
        }
    }

    private func fetchHTML(url: URL, priority: RequestPriority = .normal) async throws -> String {
        let request = makeRequest(url: url, method: "GET")
        let (data, response) = try await performGated(request, retryGETOnTimeout: true, priority: priority)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogClientError.networkFailure("Ответ не является HTTP")
        }
        let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1251)
            ?? ""

        if http.statusCode == 403 || http.statusCode == 429
            || html.contains("ОШИБКА ДОСТУПА")
            || html.contains("причина: Breakdown") {
            accessBlockedUntil = Date().addingTimeInterval(300)
            throw CatalogClientError.antiBotChallenge(url: url)
        }
        if AntiBotDetector.isChallengePage(html: html, statusCode: http.statusCode) {
            throw CatalogClientError.antiBotChallenge(url: url)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogClientError.httpStatus(http.statusCode)
        }
        return html
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: config.requestTimeoutSeconds)
        request.httpMethod = method
        let (ua, _, _, headers) = playbackHTTPHeaders()
        let isPost = method.uppercased() == "POST"
        for (key, value) in headers {
            // В обычном браузере заголовок Origin отправляется только для POST/AJAX, а не для GET-навигации.
            if !isPost && key.lowercased() == "origin" { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        if request.value(forHTTPHeaderField: "Accept-Language") == nil {
            request.setValue("ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        }
        return request
    }

    private static func makeSession(from config: MirrorConfig) -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = config.requestTimeoutSeconds
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always

        if config.proxy.enabled {
            cfg.connectionProxyDictionary = Self.proxyDictionary(from: config.proxy)
        }

        return URLSession(configuration: cfg)
    }

    private static func proxyDictionary(from proxy: ProxyConfig) -> [AnyHashable: Any] {
        var proxyDict: [AnyHashable: Any] = [:]
        switch proxy.type {
        case .http:
            proxyDict[kCFNetworkProxiesHTTPEnable] = true
            proxyDict[kCFNetworkProxiesHTTPProxy] = proxy.host
            proxyDict[kCFNetworkProxiesHTTPPort] = proxy.port
        case .https:
            proxyDict[kCFNetworkProxiesHTTPSEnable] = true
            proxyDict[kCFNetworkProxiesHTTPSProxy] = proxy.host
            proxyDict[kCFNetworkProxiesHTTPSPort] = proxy.port
        case .socks5:
            proxyDict[kCFNetworkProxiesSOCKSEnable] = true
            proxyDict[kCFNetworkProxiesSOCKSProxy] = proxy.host
            proxyDict[kCFNetworkProxiesSOCKSPort] = proxy.port
        }
        return proxyDict
    }

    private static let formURLEncodeAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"
    )

    public static func formURLEncode(_ str: String) -> String {
        str.addingPercentEncoding(withAllowedCharacters: formURLEncodeAllowed) ?? str
    }

    private func urlEncode(_ str: String) -> String {
        Self.formURLEncode(str)
    }
}
