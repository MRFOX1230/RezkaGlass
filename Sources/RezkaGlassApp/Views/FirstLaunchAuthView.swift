import SwiftUI
import AppKit
import RezkaCore

/// Нативный стартовый экран входа в личный кабинет HDRezka и выбора зеркала (по мотивам `mrgsdev/HDRezka_macOS`),
/// адаптированный под Тёмную (Liquid Glass) и Светлую темы `RezkaGlass`.
/// Работает строго внутри приложения: прямая форма входа + встроенный `WKWebView`-sheet для антибота + гостевой вход.
struct FirstLaunchAuthView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState

    @LocalState private var loginName: String = ""
    @LocalState private var password: String = ""
    @LocalState private var showPassword: Bool = false
    @LocalState private var mirrorInput: String = ""
    @LocalState private var mirrorValidationError: String?
    @LocalState private var showForgotPasswordHelp: Bool = false
    @LocalState private var copiedSupportEmail: Bool = false

    private let recoveryEmail = "pswd@hdrezka.org"
    private static let cachedAppIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "AppIcon1024", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        ZStack {
            // Фон в соответствии с выбранной темой (Liquid Glass или Светлая)
            if palette.isDark {
                VisualEffectBlur(material: .underWindowBackground, blendingMode: .behindWindow)
                    .ignoresSafeArea()
                RadialGradient(
                    colors: [
                        palette.accent.opacity(0.18),
                        Color.purple.opacity(0.10),
                        Color.black.opacity(0.72)
                    ],
                    center: .top,
                    startRadius: 20,
                    endRadius: 680
                )
                .ignoresSafeArea()
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.94, green: 0.96, blue: 0.99),
                        Color(red: 0.97, green: 0.98, blue: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                // Верхняя панель: быстрый переключатель темы прямо на старте
                HStack {
                    HStack(spacing: 10) {
                        if let nsIcon = Self.cachedAppIcon {
                            Image(nsImage: nsIcon)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 30, height: 30)
                        } else {
                            Image(systemName: "play.tv.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(palette.accent)
                        }
                        Text("RezkaGlass")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        ForEach(AppThemeMode.allCases) { mode in
                            let selected = appState.config.appearance.themeMode == mode
                            Button {
                                appState.setThemeMode(mode)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: mode.iconName)
                                        .font(.system(size: 12))
                                    Text(shortThemeTitle(mode))
                                        .font(.system(size: 12.5, weight: selected ? .bold : .medium))
                                }
                                .foregroundStyle(selected ? .white : palette.primaryText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(selected ? palette.accent : palette.subtleFill)
                                )
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 28)

                Spacer(minLength: 16)

                // Центральная карточка входа и зеркала
                VStack(spacing: 22) {
                    // Логотип и приветствие
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(palette.accent.opacity(0.16))
                                .frame(width: 68, height: 68)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                                        .strokeBorder(palette.accent.opacity(0.38), lineWidth: 1)
                                )
                            Image(systemName: "sparkles.tv.fill")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundStyle(palette.accent)
                        }

                        Text("Вход в личный кабинет HDRezka")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(palette.primaryText)

                        Text("Для работы приложения требуется вход в личный аккаунт HDRezka — синхронизация закладок, истории и качества 1080p Ultra / 2K / 4K.")
                            .font(.system(size: 14.5))
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 1. Зеркало и проверка соединения на старте
                    mirrorSetupCard

                    // 2. Форма прямого входа (Email / Логин + Пароль)
                    credentialsCard

                    if let loginErr = appState.directLoginError {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.system(size: 15))
                            Text(loginErr)
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.8)
                        )
                    }

                    // Кнопки входа (Прямой вход + Встроенный WKWebView для Cloudflare/антибота)
                    VStack(spacing: 10) {
                        Button {
                            Task {
                                await appState.performDirectLogin(
                                    loginName: loginName,
                                    password: password,
                                    mirrorInput: mirrorInput
                                )
                            }
                        } label: {
                            HStack(spacing: 9) {
                                if appState.isLoggingInDirect {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "person.badge.key.fill")
                                }
                                Text(appState.isLoggingInDirect ? "Выполняется вход…" : "Войти в аккаунт")
                                    .font(.system(size: 15, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(canSubmitDirectLogin ? palette.accent : palette.accent.opacity(0.42))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSubmitDirectLogin)

                        HStack(spacing: 10) {
                            Button {
                                applyTypedMirrorIfValid()
                                appState.presentWebAuth(forAntiBot: false)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "shield.lefthalf.filled")
                                    Text("Войти / пройти антибот во встроенном окне")
                                        .font(.system(size: 13.5, weight: .semibold))
                                }
                                .foregroundStyle(palette.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.border, lineWidth: 0.8)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Открывает встроенный WKWebView внутри приложения без перехода во внешний браузер")

                            Button {
                                showForgotPasswordHelp = true
                            } label: {
                                Text("Забыли пароль?")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(palette.border, lineWidth: 0.8)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .popover(isPresented: $showForgotPasswordHelp) {
                                forgotPasswordPopover
                            }
                        }
                    }

                    Divider().overlay(palette.divider)

                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("Доступ к каталогу и плееру открывается после входа в аккаунт HDRezka.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(30)
                .frame(width: 540)
                .liquidGlass(cornerRadius: 20, material: .hudWindow, tintOpacity: 0.06)

                Spacer(minLength: 20)
            }
        }
        .onAppear {
            mirrorInput = MirrorConfig.displayHost(of: appState.config.mirror.baseURL)
        }
    }

    private var canSubmitDirectLogin: Bool {
        !appState.isLoggingInDirect
            && !loginName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    // MARK: - Блок выбора зеркала и проверки соединения на старте

    private var mirrorSetupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Зеркало HDRezka (HTTPS)", systemImage: "globe")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                Spacer()

                if let status = appState.mirrorStatus {
                    mirrorStatusPill(status)
                }
            }

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    if !mirrorInput.contains("://") {
                        Text("https://")
                            .font(.system(size: 13.5, design: .monospaced))
                            .foregroundStyle(palette.mutedText)
                    }
                    TextField("rezka.ag", text: $mirrorInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .onSubmit {
                            applyTypedMirrorIfValid()
                            Task { await appState.checkMirrorConnection() }
                        }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(mirrorValidationError != nil ? Color.red : palette.border, lineWidth: 0.8)
                )

                Menu {
                    ForEach(MirrorConfig.builtInMirrors, id: \.self) { m in
                        Button(MirrorConfig.displayHost(of: m)) {
                            mirrorInput = MirrorConfig.displayHost(of: m)
                            _ = appState.applyMirrorAddress(m)
                            mirrorValidationError = nil
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 9)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 34)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .help("Выбрать из списка известных зеркал")

                Button {
                    guard applyTypedMirrorIfValid() else { return }
                    Task { await appState.checkMirrorConnection() }
                } label: {
                    HStack(spacing: 5) {
                        if appState.isCheckingConnection {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "bolt.horizontal.circle")
                        }
                        Text("Проверить")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .foregroundStyle(palette.primaryText)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.8)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(appState.isCheckingConnection)
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        await appState.probeWorkingMirrors()
                        if let first = appState.discoveredWorkingMirrors.first {
                            mirrorInput = MirrorConfig.displayHost(of: first)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if appState.isProbingMirrors {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkle.magnifyingglass")
                        }
                        Text(appState.isProbingMirrors ? "Поиск рабочих зеркал…" : "Найти рабочее зеркало")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(appState.isProbingMirrors)

                if !appState.discoveredWorkingMirrors.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(appState.discoveredWorkingMirrors, id: \.self) { found in
                                let host = MirrorConfig.displayHost(of: found)
                                Button {
                                    mirrorInput = host
                                    _ = appState.applyMirrorAddress(found)
                                    Task { await appState.checkMirrorConnection() }
                                } label: {
                                    Text(host)
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.green.opacity(0.14), in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            if let mirrorValidationError {
                Text(mirrorValidationError)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(palette.subtleFill.opacity(0.7), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.75)
        )
    }

    // MARK: - Поля логина и пароля

    private var credentialsCard: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Логин или Email")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                TextField("name@example.com или логин", text: $loginName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.8)
                    )
                    .onChange(of: loginName) { _, _ in
                        appState.directLoginError = nil
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Пароль")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                HStack(spacing: 8) {
                    Group {
                        if showPassword {
                            TextField("Ваш пароль HDRezka", text: $password)
                        } else {
                            SecureField("Ваш пароль HDRezka", text: $password)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.primaryText)
                    .onSubmit {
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

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help(showPassword ? "Скрыть пароль" : "Показать пароль")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.8)
                )
            }
        }
    }

    // MARK: - Поповер восстановления пароля (из `HDRezka_macOS`)

    private var forgotPasswordPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Восстановление пароля HDRezka")
                .font(.system(size: 15, weight: .bold))
            Text("HDRezka восстанавливает доступ по электронной почте. Напишите с привязанного адреса на:")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(recoveryEmail)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button(copiedSupportEmail ? "Скопировано ✓" : "Скопировать") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(recoveryEmail, forType: .string)
                    copiedSupportEmail = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(10)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(16)
        .frame(width: 330)
    }

    @discardableResult
    private func applyTypedMirrorIfValid() -> Bool {
        if appState.applyMirrorAddress(mirrorInput) {
            mirrorInput = MirrorConfig.displayHost(of: appState.config.mirror.baseURL)
            mirrorValidationError = nil
            return true
        } else {
            mirrorValidationError = "Введите корректный домен зеркала (например, rezka.ag)."
            return false
        }
    }

    private func mirrorStatusPill(_ status: MirrorConnectionStatus) -> some View {
        let color: Color = {
            switch status {
            case .ok: return .green
            case .antiBotRequired: return .orange
            case .blocked: return .red
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(status.label)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
    }

    private func shortThemeTitle(_ mode: AppThemeMode) -> String {
        switch mode {
        case .darkGlass: return "Тёмная"
        case .lightClean: return "Светлая"
        case .system: return "Система"
        }
    }
}
