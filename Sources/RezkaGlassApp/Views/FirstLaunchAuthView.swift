import SwiftUI
import AppKit
import RezkaCore

/// Современный минималистичный экран входа и регистрации аккаунта HDRezka.
/// Поддерживает:
/// - Прямой вход (`POST /ajax/login/`) с автоматическим фоновым обходом Anubis/Cloudflare
/// - Рабочую 2-шаговую регистрацию (`POST /ajax/registration/` с проверкой пароля и 6-значным OTP-кодом)
/// - Компактный сворачиваемый выбор зеркала с автопроверкой при открытии
/// - Резервный вход через встроенный `WKWebView` (на случай ручной CAPTCHA)
struct FirstLaunchAuthView: View {
    private enum AuthMode: String, CaseIterable, Identifiable {
        case login = "Вход"
        case register = "Регистрация"
        var id: String { rawValue }
    }

    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState

    @LocalState private var mode: AuthMode = .login

    // Вход
    @LocalState private var loginName: String = ""
    @LocalState private var password: String = ""
    @LocalState private var showPassword: Bool = false

    // Регистрация
    @LocalState private var regEmail: String = ""
    @LocalState private var regPassword: String = ""
    @LocalState private var showRegPassword: Bool = false
    @LocalState private var regAgreedRules: Bool = true
    @LocalState private var otpCode: String = ""

    // Зеркало и вспомогательные состояния
    @LocalState private var mirrorInput: String = ""
    @LocalState private var mirrorValidationError: String?
    @LocalState private var showMirrorSettings: Bool = false
    @LocalState private var showForgotPasswordHelp: Bool = false
    @LocalState private var copiedSupportEmail: Bool = false

    private let recoveryEmail = "pswd@hdrezka.org"
    private static let cachedAppIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "AppIcon1024", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        ZStack {
            backgroundLayer

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 28)
                    .padding(.top, 22)

                Spacer(minLength: 16)

                authCard

                Spacer(minLength: 24)
            }
        }
        .onAppear {
            mirrorInput = MirrorConfig.displayHost(of: appState.config.mirror.baseURL)
            Task {
                await appState.prepareAuthScreenMirror()
            }
        }
        .onChange(of: appState.config.mirror.baseURL) { _, newValue in
            mirrorInput = MirrorConfig.displayHost(of: newValue)
        }
        .onChange(of: mode) { _, _ in
            appState.directLoginError = nil
            appState.registrationError = nil
        }
    }

    // MARK: - Фон

    @ViewBuilder
    private var backgroundLayer: some View {
        if palette.isDark {
            VisualEffectBlur(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()
            RadialGradient(
                colors: [
                    palette.accent.opacity(0.16),
                    Color.indigo.opacity(0.08),
                    Color.black.opacity(0.68)
                ],
                center: UnitPoint(x: 0.5, y: 0.12),
                startRadius: 20,
                endRadius: 720
            )
            .ignoresSafeArea()
        } else {
            LinearGradient(
                colors: [
                    Color(red: 0.95, green: 0.96, blue: 0.99),
                    Color(red: 0.98, green: 0.985, blue: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Верхняя панель

    private var topBar: some View {
        HStack {
            HStack(spacing: 9) {
                if let nsIcon = Self.cachedAppIcon {
                    Image(nsImage: nsIcon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.accent)
                }
                Text("RezkaGlass")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText.opacity(0.9))
            }

            Spacer()

            HStack(spacing: 2) {
                ForEach(AppThemeMode.allCases) { themeMode in
                    let selected = appState.config.appearance.themeMode == themeMode
                    Button {
                        appState.setThemeMode(themeMode)
                    } label: {
                        Image(systemName: themeMode.iconName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(selected ? .white : palette.secondaryText)
                            .frame(width: 30, height: 26)
                            .background(
                                Capsule().fill(selected ? palette.accent : Color.clear)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(themeMode.displayName)
                }
            }
            .padding(3)
            .background(palette.subtleFill, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
        }
    }

    // MARK: - Центральная карточка

    private var authCard: some View {
        VStack(spacing: 20) {
            headerSection

            if !(mode == .register && appState.registrationStep == .verifyCode) {
                modeSwitcher
                compactMirrorRow
            }

            if mode == .login {
                loginFormSection
            } else if appState.registrationStep == .verifyCode {
                registrationOtpSection
            } else {
                registrationCredentialsSection
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 26)
        .frame(width: 420)
        .liquidGlass(cornerRadius: 24, material: .hudWindow, tintOpacity: 0.05)
        .animation(.easeInOut(duration: 0.2), value: mode)
        .animation(.easeInOut(duration: 0.2), value: appState.registrationStep)
        .animation(.easeInOut(duration: 0.2), value: showMirrorSettings)
    }

    // MARK: - Шапка карточки

    private var headerSection: some View {
        VStack(spacing: 10) {
            if let nsIcon = Self.cachedAppIcon {
                Image(nsImage: nsIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.35 : 0.14), radius: 10, y: 4)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(palette.accent.opacity(0.15))
                        .frame(width: 52, height: 52)
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }

            VStack(spacing: 4) {
                Text(headerTitle)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                Text(headerSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var headerTitle: String {
        if mode == .login {
            return "Вход в HDRezka"
        }
        return appState.registrationStep == .verifyCode
            ? "Подтвердите почту"
            : "Создать аккаунт"
    }

    private var headerSubtitle: String {
        if mode == .login {
            return "Закладки, история просмотра и 1080p Ultra / 4K"
        }
        if appState.registrationStep == .verifyCode {
            return "Мы отправили 6-значный код на \(appState.registrationPendingEmail)"
        }
        return "Регистрация нового аккаунта на выбранном зеркале"
    }

    // MARK: - Переключатель Вход / Регистрация

    private var modeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(AuthMode.allCases) { tab in
                let isSelected = mode == tab
                Button {
                    mode = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.primaryText : palette.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? (palette.isDark ? Color.white.opacity(0.14) : Color.white) : Color.clear)
                                .shadow(color: isSelected && !palette.isDark ? Color.black.opacity(0.08) : .clear, radius: 4, y: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.7)
        )
    }

    // MARK: - Компактная строка зеркала (сворачиваемая)

    private var compactMirrorRow: some View {
        VStack(spacing: 10) {
            Button {
                showMirrorSettings.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)

                    Text(mirrorInput.isEmpty ? MirrorConfig.displayHost(of: appState.config.mirror.baseURL) : mirrorInput)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    Spacer()

                    mirrorCompactStatusBadge

                    Image(systemName: showMirrorSettings ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.mutedText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(palette.subtleFill.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.7)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            if showMirrorSettings {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            if !mirrorInput.contains("://") {
                                Text("https://")
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .foregroundStyle(palette.mutedText)
                            }
                            TextField("rezka.ag", text: $mirrorInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                                .onSubmit {
                                    if applyTypedMirrorIfValid() {
                                        Task { await appState.checkMirrorConnection() }
                                    }
                                }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(mirrorValidationError != nil ? Color.red : palette.border, lineWidth: 0.8)
                        )

                        Menu {
                            ForEach(MirrorConfig.builtInMirrors, id: \.self) { m in
                                Button(MirrorConfig.displayHost(of: m)) {
                                    mirrorInput = MirrorConfig.displayHost(of: m)
                                    _ = appState.applyMirrorAddress(m)
                                    mirrorValidationError = nil
                                    Task { await appState.checkMirrorConnection() }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11.5, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 30)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .help("Выбрать из списка зеркал")

                        Button {
                            guard applyTypedMirrorIfValid() else { return }
                            Task { await appState.checkMirrorConnection() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 30, height: 30)
                                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(palette.border, lineWidth: 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isCheckingConnection || appState.isSolvingMirrorChallenge)
                        .help("Проверить соединение")
                    }

                    HStack(spacing: 8) {
                        Button {
                            Task {
                                await appState.probeWorkingMirrors()
                                if let first = appState.discoveredWorkingMirrors.first {
                                    mirrorInput = MirrorConfig.displayHost(of: first)
                                    _ = appState.applyMirrorAddress(first)
                                    await appState.checkMirrorConnection()
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if appState.isProbingMirrors {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "sparkle.magnifyingglass")
                                        .font(.system(size: 11.5))
                                }
                                Text(appState.isProbingMirrors ? "Поиск зеркал…" : "Найти рабочее")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isProbingMirrors)

                        if !appState.discoveredWorkingMirrors.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    ForEach(appState.discoveredWorkingMirrors, id: \.self) { found in
                                        let host = MirrorConfig.displayHost(of: found)
                                        Button {
                                            mirrorInput = host
                                            _ = appState.applyMirrorAddress(found)
                                            Task { await appState.checkMirrorConnection() }
                                        } label: {
                                            Text(host)
                                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                .foregroundStyle(.green)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(Color.green.opacity(0.14), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    if let mirrorValidationError {
                        Text(mirrorValidationError)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }
                }
                .padding(11)
                .background(palette.subtleFill.opacity(0.5), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.7)
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private var mirrorCompactStatusBadge: some View {
        if appState.isSolvingMirrorChallenge {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Защита…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
        } else if appState.isCheckingConnection {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Проверка…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
        } else if let status = appState.mirrorStatus {
            switch status {
            case .ok(let latencyMs):
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("\(latencyMs) мс")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                }
            case .antiBotRequired:
                HStack(spacing: 5) {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                    Text("Антибот")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                }
            case .blocked:
                HStack(spacing: 5) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("Недоступно")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - Форма входа

    private var loginFormSection: some View {
        VStack(spacing: 14) {
            VStack(spacing: 11) {
                styledTextField(
                    label: "Email или логин",
                    placeholder: "name@example.com",
                    icon: "envelope",
                    text: $loginName
                )
                .onChange(of: loginName) { _, _ in
                    appState.directLoginError = nil
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Пароль")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        Button("Забыли пароль?") {
                            showForgotPasswordHelp = true
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.accent)
                        .popover(isPresented: $showForgotPasswordHelp) {
                            forgotPasswordPopover
                        }
                    }

                    styledPasswordField(
                        placeholder: "Введите пароль",
                        text: $password,
                        isRevealed: $showPassword
                    ) {
                        if canSubmitDirectLogin {
                            Task {
                                await appState.performDirectLogin(
                                    loginName: loginName,
                                    password: password,
                                    mirrorInput: mirrorInput
                                )
                            }
                        }
                    }
                    .onChange(of: password) { _, _ in
                        appState.directLoginError = nil
                    }
                }
            }

            if let loginErr = appState.directLoginError {
                errorBanner(loginErr)
            }

            primaryActionButton(
                title: appState.isLoggingInDirect ? (appState.authProgressText ?? "Выполняется вход…") : "Войти",
                isLoading: appState.isLoggingInDirect,
                isEnabled: canSubmitDirectLogin
            ) {
                Task {
                    await appState.performDirectLogin(
                        loginName: loginName,
                        password: password,
                        mirrorInput: mirrorInput
                    )
                }
            }
            .keyboardShortcut(.defaultAction)

            Button {
                applyTypedMirrorIfValid()
                appState.presentWebAuth(forAntiBot: false)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "safari")
                        .font(.system(size: 12))
                    Text("Войти через встроенный браузер")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(palette.secondaryText)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Открывает встроенный WKWebView внутри приложения (полезно при ручной CAPTCHA)")
        }
    }

    // MARK: - Форма регистрации (Шаг 1: Email + Пароль)

    private var registrationCredentialsSection: some View {
        let checks = CatalogClient.validateRegistrationPassword(regPassword)

        return VStack(spacing: 14) {
            VStack(spacing: 11) {
                styledTextField(
                    label: "Электронная почта",
                    placeholder: "name@example.com",
                    icon: "envelope",
                    text: $regEmail
                )
                .onChange(of: regEmail) { _, _ in
                    appState.registrationError = nil
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Придумайте пароль")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)

                    styledPasswordField(
                        placeholder: "Минимум 8 символов",
                        text: $regPassword,
                        isRevealed: $showRegPassword
                    ) {
                        if canSubmitRegistrationStep1 {
                            Task {
                                await appState.performRegistrationStart(
                                    email: regEmail,
                                    password: regPassword,
                                    mirrorInput: mirrorInput
                                )
                            }
                        }
                    }
                    .onChange(of: regPassword) { _, _ in
                        appState.registrationError = nil
                    }

                    // Компактные живые индикаторы требований HDRezka к паролю
                    HStack(spacing: 6) {
                        passwordRuleChip("8+ симв.", ok: checks.hasMinLength)
                        passwordRuleChip("A-z", ok: checks.hasLowerAndUpper)
                        passwordRuleChip("Цифра", ok: checks.hasDigit)
                        passwordRuleChip("!@#", ok: checks.hasSpecialChar)
                    }
                    .padding(.top, 2)
                }

                // Согласие с правилами HDRezka
                HStack(spacing: 8) {
                    Button {
                        regAgreedRules.toggle()
                    } label: {
                        Image(systemName: regAgreedRules ? "checkmark.square.fill" : "square")
                            .font(.system(size: 15))
                            .foregroundStyle(regAgreedRules ? palette.accent : palette.mutedText)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 4) {
                        Text("Соглашаюсь с")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                        Button("правилами сервиса") {
                            if let url = URL(string: "/rules/", relativeTo: appState.config.mirror.resolvedBaseURL)?.absoluteURL {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.accent)
                    }
                    Spacer()
                }
                .padding(.top, 2)
            }

            if let regErr = appState.registrationError {
                errorBanner(regErr)
            }

            primaryActionButton(
                title: appState.isRegistering ? (appState.authProgressText ?? "Отправляем код…") : "Продолжить",
                isLoading: appState.isRegistering,
                isEnabled: canSubmitRegistrationStep1
            ) {
                Task {
                    await appState.performRegistrationStart(
                        email: regEmail,
                        password: regPassword,
                        mirrorInput: mirrorInput
                    )
                }
            }
            .keyboardShortcut(.defaultAction)

            Text("На указанную почту придёт 6-значный код подтверждения.")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.mutedText)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Форма регистрации (Шаг 2: Ввод 6-значного OTP-кода)

    private var registrationOtpSection: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Код из письма")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Button("Изменить почту") {
                        otpCode = ""
                        appState.resetRegistrationFlow()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.accent)
                }

                TextField("000000", text: $otpCode)
                    .textFieldStyle(.plain)
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.primaryText)
                    .padding(.vertical, 12)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(otpCode.count == 6 ? palette.accent : palette.border, lineWidth: otpCode.count == 6 ? 1.3 : 0.8)
                    )
                    .onChange(of: otpCode) { _, newValue in
                        let filtered = String(newValue.filter(\.isNumber).prefix(6))
                        if filtered != newValue {
                            otpCode = filtered
                        }
                        appState.registrationError = nil
                        if filtered.count == 6 && !appState.isRegistering {
                            Task {
                                await appState.performRegistrationVerify(code: filtered)
                            }
                        }
                    }
            }

            if let regErr = appState.registrationError {
                errorBanner(regErr)
            }

            primaryActionButton(
                title: appState.isRegistering ? (appState.authProgressText ?? "Подтверждаем…") : "Подтвердить и войти",
                isLoading: appState.isRegistering,
                isEnabled: !appState.isRegistering && otpCode.count == 6
            ) {
                Task {
                    await appState.performRegistrationVerify(code: otpCode)
                }
            }
            .keyboardShortcut(.defaultAction)

            VStack(spacing: 6) {
                if appState.registrationResendCooldown > 0 {
                    Text("Выслать код повторно через \(formatCooldown(appState.registrationResendCooldown))")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.mutedText)
                } else {
                    Button("Выслать код повторно") {
                        otpCode = ""
                        Task {
                            await appState.performRegistrationResend()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .disabled(appState.isRegistering)
                }

                Text("Не нашли письмо? Проверьте папку «Спам».")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.mutedText)
            }
        }
    }

    // MARK: - Переиспользуемые UI-компоненты

    private func styledTextField(
        label: String,
        placeholder: String,
        icon: String,
        text: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.mutedText)
                    .frame(width: 16)

                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.primaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.8)
            )
        }
    }

    private func styledPasswordField(
        placeholder: String,
        text: Binding<String>,
        isRevealed: Binding<Bool>,
        onSubmit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "lock")
                .font(.system(size: 13))
                .foregroundStyle(palette.mutedText)
                .frame(width: 16)

            Group {
                if isRevealed.wrappedValue {
                    TextField(placeholder, text: text)
                } else {
                    SecureField(placeholder, text: text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(palette.primaryText)
            .onSubmit(onSubmit)

            Button {
                isRevealed.wrappedValue.toggle()
            } label: {
                Image(systemName: isRevealed.wrappedValue ? "eye.slash" : "eye")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.mutedText)
            }
            .buttonStyle(.plain)
            .help(isRevealed.wrappedValue ? "Скрыть пароль" : "Показать пароль")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.8)
        )
    }

    private func passwordRuleChip(_ title: String, ok: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 10))
            Text(title)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(ok ? Color.green : palette.mutedText)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(
            Capsule().fill(ok ? Color.green.opacity(0.13) : palette.subtleFill.opacity(0.7))
        )
    }

    private func primaryActionButton(
        title: String,
        isLoading: Bool,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isEnabled ? palette.accent : palette.accent.opacity(0.38))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 14))
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
        )
    }

    // MARK: - Поповер восстановления пароля

    private var forgotPasswordPopover: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Восстановление пароля")
                .font(.system(size: 14.5, weight: .bold))
            Text("Напишите с привязанной почты на адрес поддержки HDRezka (в теме и тексте укажите «пароль»):")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text(recoveryEmail)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button(copiedSupportEmail ? "Скопировано" : "Копировать") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(recoveryEmail, forType: .string)
                    copiedSupportEmail = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(9)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(16)
        .frame(width: 310)
    }

    // MARK: - Валидация и хелперы

    private var canSubmitDirectLogin: Bool {
        !appState.isLoggingInDirect
            && !loginName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    private var canSubmitRegistrationStep1: Bool {
        let trimmed = regEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        return !appState.isRegistering
            && trimmed.contains("@")
            && trimmed.contains(".")
            && CatalogClient.validateRegistrationPassword(regPassword).isValid
            && regAgreedRules
    }

    @discardableResult
    private func applyTypedMirrorIfValid() -> Bool {
        let trimmed = mirrorInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            mirrorValidationError = nil
            return true
        }
        if appState.applyMirrorAddress(trimmed) {
            mirrorValidationError = nil
            return true
        } else {
            mirrorValidationError = "Некорректный адрес зеркала. Пример: rezka.ag"
            return false
        }
    }

    private func formatCooldown(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}
