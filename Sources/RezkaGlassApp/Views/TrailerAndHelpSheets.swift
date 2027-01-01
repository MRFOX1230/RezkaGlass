import SwiftUI
import WebKit
import RezkaCore

/// Встроенное модальное окно просмотра трейлера СТРОГО внутри приложения (без открытия внешнего браузера).
struct InAppTrailerSheet: View {
    @Environment(\.themePalette) private var palette
    let title: String
    let trailerURL: URL
    let onClose: () -> Void

    @LocalState private var isLoading: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "film.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(palette.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Трейлер: \(title)")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text("Воспроизведение внутри приложения")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                if isLoading {
                    ProgressView().controlSize(.small)
                }

                Button {
                    NSWorkspace.shared.open(Self.browserURL(for: trailerURL))
                } label: {
                    Label("В браузере", systemImage: "safari")
                }
                .buttonStyle(.bordered)
                .help("Открыть трейлер в системном браузере")

                Button("Закрыть", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.isDark ? Color(white: 0.09) : Color(red: 0.95, green: 0.96, blue: 0.98))

            Divider()

            SandboxedTrailerWebView(url: trailerURL, isLoading: $isLoading)
                .background(Color.black)
        }
        .frame(minWidth: 880, minHeight: 540)
    }

    static func extractYouTubeVideoID(from url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        let isYouTube = host.contains("youtube.com") || host.contains("youtu.be") || host.contains("youtube-nocookie.com")
        guard isYouTube else { return nil }
        if host.contains("youtu.be") {
            let candidate = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return candidate.isEmpty ? nil : candidate
        }
        let comps = url.pathComponents.filter { $0 != "/" }
        if let idx = comps.firstIndex(where: { $0 == "embed" || $0 == "shorts" || $0 == "live" }),
           idx + 1 < comps.count {
            return comps[idx + 1]
        }
        if let qItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let v = qItems.first(where: { $0.name == "v" })?.value, !v.isEmpty {
            return v
        }
        return nil
    }

    static func browserURL(for url: URL) -> URL {
        if let ytID = extractYouTubeVideoID(from: url),
           let watchURL = URL(string: "https://www.youtube.com/watch?v=\(ytID)") {
            return watchURL
        }
        return url
    }
}

private struct SandboxedTrailerWebView: NSViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoadingChanged: { loading in
            isLoading = loading
        })
    }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

        // Для YouTube используем официальный embed-iframe на youtube-nocookie.com с корректным
        // Referer/origin, иначе YouTube в WKWebView показывает «Этот браузер не поддерживается» / Error 153.
        if let ytID = InAppTrailerSheet.extractYouTubeVideoID(from: url) {
            let safeID = ytID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            let embedOrigin = "https://www.youtube-nocookie.com"
            let embedSrc = "\(embedOrigin)/embed/\(safeID)?autoplay=1&rel=0&playsinline=1&modestbranding=1&enablejsapi=1&origin=\(embedOrigin)"
            let html = """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta name="referrer" content="strict-origin-when-cross-origin">
            <style>
              html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: #000; overflow: hidden; }
              iframe { position: fixed; inset: 0; width: 100%; height: 100%; border: 0; }
            </style>
            </head>
            <body>
              <iframe
                src="\(embedSrc)"
                referrerpolicy="strict-origin-when-cross-origin"
                allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen"
                allowfullscreen>
              </iframe>
            </body>
            </html>
            """
            webView.loadHTMLString(html, baseURL: URL(string: embedOrigin))
        } else {
            var request = URLRequest(url: url)
            if let scheme = url.scheme, let host = url.host {
                request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
            }
            webView.load(request)
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onLoadingChanged: (Bool) -> Void

        init(onLoadingChanged: @escaping (Bool) -> Void) {
            self.onLoadingChanged = onLoadingChanged
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" || scheme == "about" || scheme == "blob" else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.targetFrame == nil {
                // Никаких всплывающих окон во внешний браузер
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { self.onLoadingChanged(true) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { self.onLoadingChanged(false) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async { self.onLoadingChanged(false) }
        }
    }
}

/// Быстрый предпросмотр описания и рейтингов по правому клику на карточке (`quick_content.php` из `HDRezka_macOS`).
struct QuickPreviewSheet: View {
    @Environment(\.themePalette) private var palette
    let item: MediaItem
    let info: QuickPreviewInfo?
    let isLoading: Bool
    let onOpen: () -> Void
    let onOpenNewTab: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                CachedPosterView(url: item.posterURL, title: item.title, cornerRadius: 12, maxPixelSize: 360)
                    .frame(width: 120, height: 180)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )

                VStack(alignment: .leading, spacing: 10) {
                    Text(info?.title.isEmpty == false ? info!.title : item.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(palette.primaryText)

                    HStack(spacing: 8) {
                        if let year = item.year {
                            Text("\(year)")
                        }
                        if let country = item.country {
                            Text("· \(country)")
                        }
                        Text("· \(item.contentType.displayName)")
                    }
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.secondaryText)

                    HStack(spacing: 10) {
                        if let kp = info?.kpScore {
                            scorePill(label: "КП", value: kp, color: .orange)
                        }
                        if let imdb = info?.imdbScore {
                            scorePill(label: "IMDb", value: imdb, color: .yellow)
                        }
                        if let site = info?.ratingText {
                            scorePill(label: "HDRezka", value: site, color: palette.accent)
                        }
                    }

                    if let genres = info?.genres, !genres.isEmpty {
                        Text("Жанры: \(genres.joined(separator: ", "))")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                Spacer()
            }

            Divider().overlay(palette.divider)

            if isLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Загрузка описания с зеркала HDRezka…")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.vertical, 12)
            } else if let desc = info?.description, !desc.isEmpty {
                Text(desc)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.primaryText.opacity(0.92))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Краткое описание недоступно в предпросмотре — откройте страницу тайтла.")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)
            }

            HStack {
                Button("Закрыть", action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("В фоновую вкладку", action: onOpenNewTab)
                    .buttonStyle(.bordered)
                Button("Открыть страницу", action: onOpen)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private func scorePill(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(palette.primaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(palette.subtleFill, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
    }
}

/// Окно всех горячих клавиш `RezkaGlass` (`⌘/` — по мотивам `ShortcutsView` из `HDRezka_macOS`).
struct ShortcutsHelpSheet: View {
    @Environment(\.themePalette) private var palette
    let onClose: () -> Void

    private struct Item: Identifiable {
        let id = UUID()
        let keys: [String]
        let title: String
    }

    private let navItems: [Item] = [
        Item(keys: ["⌘", "0"], title: "Каталог / Главная"),
        Item(keys: ["⌘", "1"], title: "Все категории (Главная)"),
        Item(keys: ["⌘", "2"], title: "Фильмы"),
        Item(keys: ["⌘", "3"], title: "Сериалы"),
        Item(keys: ["⌘", "4"], title: "Мультфильмы"),
        Item(keys: ["⌘", "5"], title: "Аниме"),
        Item(keys: ["⌘", "6"], title: "Последние обновления сериалов"),
        Item(keys: ["⌘", "7"], title: "Папки закладок"),
        Item(keys: ["⌘", "8"], title: "История просмотров"),
        Item(keys: ["⌘", "F"], title: "Поиск по названию"),
        Item(keys: ["⌘", "R"], title: "Обновить текущий раздел"),
        Item(keys: ["⌘", "Клик"], title: "Открыть карточку в новой вкладке"),
        Item(keys: ["⌘", "W"], title: "Закрыть активную вкладку"),
        Item(keys: ["⇧", "⌘", "T"], title: "Восстановить закрытую вкладку")
    ]

    private let playerItems: [Item] = [
        Item(keys: ["Пробел"], title: "Пауза / Воспроизведение (удержание — скорость 2x)"),
        Item(keys: ["ЛКМ удерж."], title: "Ускорение видео до 2x на время зажатия"),
        Item(keys: ["F"], title: "Плеер на весь экран и обратно (или ⌃⌘F)"),
        Item(keys: ["Esc"], title: "Выйти из полного экрана"),
        Item(keys: ["⇧", "⌘", "N"], title: "Следующая серия"),
        Item(keys: ["M"], title: "Выключить / включить звук"),
        Item(keys: [".", ","], title: "Кадр вперёд / кадр назад"),
        Item(keys: ["⇧", "⌘", "L"], title: "Окно входа и проверки антибота"),
        Item(keys: ["⌘", "/"], title: "Справка по горячим клавишам")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("Горячие клавиши RezkaGlass", systemImage: "keyboard.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button("Готово", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }

            Divider().overlay(palette.divider)

            HStack(alignment: .top, spacing: 28) {
                shortcutColumn(heading: "Навигация и вкладки", items: navItems)
                Divider().overlay(palette.divider)
                shortcutColumn(heading: "Плеер libmpv и сессия", items: playerItems)
            }
        }
        .padding(24)
        .frame(width: 820)
    }

    private func shortcutColumn(heading: String, items: [Item]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(palette.accent)
                .padding(.bottom, 2)

            ForEach(items) { item in
                HStack(spacing: 10) {
                    Text(item.title)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 8)
                    HStack(spacing: 4) {
                        ForEach(item.keys, id: \.self) { k in
                            Text(k)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(palette.primaryText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(palette.border, lineWidth: 0.75)
                                )
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
