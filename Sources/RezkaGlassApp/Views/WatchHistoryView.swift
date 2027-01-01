import SwiftUI
import AppKit
import RezkaCore

/// Экран «История просмотров», загружающий историю напрямую с серверов HDRezka (`/continue/`)
/// и объединяющий её с точным локальным таймкодом на этом Mac.
struct WatchHistoryView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    var isActive: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("История просмотров")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text(subtitleText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                if !appState.isAuthenticated {
                    Button("Войти в аккаунт HDRezka") {
                        appState.presentNativeLoginScreen()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    Task { await appState.refreshWatchHistory(force: true) }
                } label: {
                    HStack(spacing: 6) {
                        if appState.isLoadingHistory {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("Обновить с HDRezka")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(appState.isLoadingHistory)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            if let msg = appState.historyStatusMessage, appState.serverWatchHistory.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: appState.isAuthenticated ? "info.circle.fill" : "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.accent)
                    Text(msg)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    if !appState.isAuthenticated {
                        Button("Открыть экран входа") {
                            appState.presentNativeLoginScreen()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(palette.isDark ? Color(red: 0.09, green: 0.10, blue: 0.13) : Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.8)
                )
                .padding(.horizontal, 26)
                .padding(.bottom, 14)
            }

            if appState.serverWatchHistory.isEmpty && appState.continueWatching.isEmpty && !appState.isLoadingHistory {
                VStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(palette.mutedText)
                    Text("История просмотров пуста")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Войдите в аккаунт HDRezka или начните просмотр любого фильма или сериала.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 70)
            } else {
                // Нативный виртуализированный AppKit NSTableView:
                // переиспользует ~10 видимых ячеек для 850+ записей, не создаёт SwiftUI AccessibilityNode
                // и не вызывает ViewGraph при прокрутке/перетаскивании ползунка — стабильные 120 Гц
                // даже после входа/выхода из системного Fullscreen.
                WatchHistoryNativeTableView(
                    isActive: isActive,
                    isDark: palette.isDark,
                    serverWatchHistory: appState.serverWatchHistory,
                    continueWatching: appState.continueWatching,
                    ratingsByTitleId: appState.ratingsByTitleId,
                    appState: appState
                )
                .equatable()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            if appState.serverWatchHistory.isEmpty {
                await appState.refreshBookmarksAndHistory()
            }
        }
    }

    private var subtitleText: String {
        if appState.isAuthenticated {
            return "Записи с сервера HDRezka: \(appState.serverWatchHistory.count)"
        }
        return "Гостевой режим · Войдите в аккаунт для загрузки серверной истории HDRezka"
    }
}

// MARK: - Нативный AppKit NSTableView (120 Гц, 0 SwiftUI AccessibilityNode)

private enum HistoryTableRow {
    case sectionHeader(title: String, topPadding: CGFloat)
    case serverEntry(index: Int, entry: ServerWatchHistoryEntry, ratings: RatingPair?)
    case localRecord(record: WatchProgressRecord)

    var height: CGFloat {
        switch self {
        case .sectionHeader(_, let topPadding):
            return topPadding + 32
        case .serverEntry:
            return 122 // 112pt карточка + 10pt отступ снизу
        case .localRecord:
            return 116 // 106pt карточка + 10pt отступ снизу
        }
    }
}

private struct WatchHistoryNativeTableView: NSViewRepresentable, Equatable {
    let isActive: Bool
    let isDark: Bool
    let serverWatchHistory: [ServerWatchHistoryEntry]
    let continueWatching: [WatchProgressRecord]
    let ratingsByTitleId: [String: RatingPair]
    let appState: AppState

    static func == (lhs: WatchHistoryNativeTableView, rhs: WatchHistoryNativeTableView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.isDark == rhs.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.isDark == rhs.isDark
            && lhs.serverWatchHistory.count == rhs.serverWatchHistory.count
            && lhs.serverWatchHistory.first?.id == rhs.serverWatchHistory.first?.id
            && lhs.serverWatchHistory.first?.watchedInfo == rhs.serverWatchHistory.first?.watchedInfo
            && lhs.serverWatchHistory.last?.id == rhs.serverWatchHistory.last?.id
            && lhs.continueWatching.count == rhs.continueWatching.count
            && lhs.continueWatching.first?.id == rhs.continueWatching.first?.id
            && lhs.continueWatching.first?.positionSeconds == rhs.continueWatching.first?.positionSeconds
            && lhs.ratingsByTitleId.count == rhs.ratingsByTitleId.count
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic

        let tableView = HistoryNSTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.usesAutomaticRowHeights = false
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.refusesFirstResponder = true
        tableView.focusRingType = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("HistoryMainColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        context.coordinator.tableView = tableView
        context.coordinator.updateData(
            serverWatchHistory: serverWatchHistory,
            continueWatching: continueWatching,
            ratingsByTitleId: ratingsByTitleId,
            isDark: isDark
        )

        scrollView.documentView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.appState = appState
        context.coordinator.updateData(
            serverWatchHistory: serverWatchHistory,
            continueWatching: continueWatching,
            ratingsByTitleId: ratingsByTitleId,
            isDark: isDark
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var tableView: NSTableView?
        var appState: AppState
        private var rows: [HistoryTableRow] = []
        private var serverEntries: [ServerWatchHistoryEntry] = []
        private var isDark: Bool = true
        private var lastFingerprint: String = ""

        init(appState: AppState) {
            self.appState = appState
        }

        func updateData(
            serverWatchHistory: [ServerWatchHistoryEntry],
            continueWatching: [WatchProgressRecord],
            ratingsByTitleId: [String: RatingPair],
            isDark: Bool
        ) {
            let fp = "\(isDark)|\(serverWatchHistory.count)|\(serverWatchHistory.first?.id ?? "")|\(serverWatchHistory.first?.watchedInfo ?? "")|\(serverWatchHistory.last?.id ?? "")|\(continueWatching.count)|\(continueWatching.first?.id ?? "")|\(Int(continueWatching.first?.positionSeconds ?? 0))|\(ratingsByTitleId.count)"
            guard fp != lastFingerprint else { return }
            lastFingerprint = fp
            self.isDark = isDark
            self.serverEntries = serverWatchHistory

            var built: [HistoryTableRow] = []
            built.reserveCapacity(serverWatchHistory.count + continueWatching.count + 2)

            if !serverWatchHistory.isEmpty {
                built.append(.sectionHeader(
                    title: "Синхронизировано с серверов HDRezka (\(serverWatchHistory.count))",
                    topPadding: 6
                ))
                for (idx, entry) in serverWatchHistory.enumerated() {
                    let ratings = ratingsByTitleId[entry.item.id] ?? entry.item.embeddedRatings
                    built.append(.serverEntry(index: idx, entry: entry, ratings: ratings))
                }
            }

            if !continueWatching.isEmpty {
                built.append(.sectionHeader(
                    title: "Недавний прогресс на этом Mac",
                    topPadding: serverWatchHistory.isEmpty ? 6 : 16
                ))
                for record in continueWatching {
                    built.append(.localRecord(record: record))
                }
            }

            self.rows = built
            tableView?.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0 && row < rows.count else { return 122 }
            return rows[row].height
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0 && row < rows.count else { return nil }
            switch rows[row] {
            case .sectionHeader(let title, let topPadding):
                let id = NSUserInterfaceItemIdentifier("HistoryHeaderCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HistorySectionHeaderCell)
                    ?? HistorySectionHeaderCell(identifier: id)
                cell.configure(title: title, topPadding: topPadding, isDark: isDark)
                return cell

            case .serverEntry(let fullIndex, let entry, let ratings):
                if fullIndex % 10 == 0 {
                    let start = fullIndex + 1
                    let end = min(serverEntries.count, start + 30)
                    if start < end {
                        let nextURLs = serverEntries[start..<end].compactMap(\.item.posterURL)
                        PosterImageCache.shared.prefetch(urls: nextURLs, maxPixelSize: 180)
                    }
                }
                let id = NSUserInterfaceItemIdentifier("ServerHistoryCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? ServerHistoryCell)
                    ?? ServerHistoryCell(identifier: id)
                cell.configure(
                    entry: entry,
                    ratings: ratings,
                    isDark: isDark,
                    onOpenDetail: { [weak self] in
                        self?.appState.openServerHistoryEntry(entry, autoPlay: false, enterFullscreen: false)
                    },
                    onOpenInBackgroundTab: { [weak self] in
                        self?.appState.openInTab(entry.item, activate: false)
                    },
                    onRemove: { [weak self] in
                        self?.appState.removeServerHistoryEntry(entry)
                    },
                    onContinueFullscreen: { [weak self] in
                        self?.appState.openServerHistoryEntry(entry, autoPlay: true, enterFullscreen: true)
                    }
                )
                return cell

            case .localRecord(let record):
                let id = NSUserInterfaceItemIdentifier("LocalProgressCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? LocalProgressCell)
                    ?? LocalProgressCell(identifier: id)
                cell.configure(
                    record: record,
                    isDark: isDark,
                    onOpenDetail: { [weak self] in
                        self?.appState.resumeProgress(record, autoPlay: false, enterFullscreen: false)
                    },
                    onRemove: { [weak self] in
                        self?.appState.removeLocalContinueWatching(record)
                    },
                    onContinueFullscreen: { [weak self] in
                        self?.appState.resumeProgress(record, autoPlay: true, enterFullscreen: true)
                    }
                )
                return cell
            }
        }
    }
}

private final class HistoryNSTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

// MARK: - Заголовок секции

private final class HistorySectionHeaderCell: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private var topConstraint: NSLayoutConstraint?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        let top = titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6)
        self.topConstraint = top
        NSLayoutConstraint.activate([
            top,
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 26),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -26)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, topPadding: CGFloat, isDark: Bool) {
        titleLabel.stringValue = title
        titleLabel.textColor = isDark ? .white : NSColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1)
        topConstraint?.constant = topPadding
    }
}

// MARK: - Ячейка серверной истории (1-в-1 с дизайном карточки)

private final class ServerHistoryCell: NSTableCellView {
    private let cardView = ClickableCardView()
    private let posterImageView = NSImageView()
    private let posterPlaceholderLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let yearLabel = NSTextField(labelWithString: "")
    private let kpBadge = RatingPillNSView(accent: NSColor(red: 1.0, green: 0.44, blue: 0.10, alpha: 1))
    private let imdbBadge = RatingPillNSView(accent: NSColor(red: 0.92, green: 0.70, blue: 0.06, alpha: 1))
    private let watchedInfoLabel = NSTextField(labelWithString: "")
    private let dubbingPill = CapsuleLabelNSView()
    private let dateLabel = NSTextField(labelWithString: "")

    private let bgTabButton = HistoryIconButton(symbolName: "plus.rectangle.on.rectangle")
    private let removeButton = HistoryIconButton(symbolName: "trash")
    private let continueButton = HistoryAccentButton(title: "Продолжить")

    private var posterTask: Task<Void, Never>?
    private var currentPosterURL: URL?

    private var onOpenDetail: (() -> Void)?
    private var onOpenInBackgroundTab: (() -> Void)?
    private var onRemove: (() -> Void)?
    private var onContinueFullscreen: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        setupLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        posterTask?.cancel()
        posterTask = nil
        currentPosterURL = nil
        posterImageView.image = nil
    }

    private func setupLayout() {
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 14
        cardView.layer?.cornerCurve = .continuous
        cardView.layer?.borderWidth = 0.75
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.onClick = { [weak self] in self?.onOpenDetail?() }
        addSubview(cardView)

        posterImageView.wantsLayer = true
        posterImageView.layer?.cornerRadius = 9
        posterImageView.layer?.cornerCurve = .continuous
        posterImageView.layer?.masksToBounds = true
        posterImageView.imageScaling = .scaleProportionallyUpOrDown
        posterImageView.translatesAutoresizingMaskIntoConstraints = false

        posterPlaceholderLabel.font = .systemFont(ofSize: 18, weight: .bold)
        posterPlaceholderLabel.alignment = .center
        posterPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.addSubview(posterPlaceholderLabel)

        titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        yearLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        yearLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        yearLabel.setContentHuggingPriority(.required, for: .horizontal)

        let titleRow = NSStackView(views: [titleLabel, yearLabel, kpBadge, imdbBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 8
        titleRow.setHuggingPriority(.defaultLow, for: .horizontal)

        watchedInfoLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        watchedInfoLabel.lineBreakMode = .byTruncatingTail
        watchedInfoLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let statusRow = NSStackView(views: [watchedInfoLabel, dubbingPill])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 10

        dateLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        dateLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [titleRow, statusRow, dateLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 5
        textStack.translatesAutoresizingMaskIntoConstraints = false

        bgTabButton.target = self
        bgTabButton.action = #selector(handleBgTab)
        bgTabButton.toolTip = "Открыть в фоновой вкладке"

        removeButton.target = self
        removeButton.action = #selector(handleRemove)
        removeButton.toolTip = "Удалить из истории"

        continueButton.target = self
        continueButton.action = #selector(handleContinue)
        continueButton.toolTip = "Продолжить во весь экран"

        let actionsStack = NSStackView(views: [bgTabButton, removeButton, continueButton])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 8
        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        actionsStack.setContentHuggingPriority(.required, for: .horizontal)
        actionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        cardView.addSubview(posterImageView)
        cardView.addSubview(textStack)
        cardView.addSubview(actionsStack)

        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 26),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -26),
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            posterImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            posterImageView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            posterImageView.widthAnchor.constraint(equalToConstant: 58),
            posterImageView.heightAnchor.constraint(equalToConstant: 86),

            posterPlaceholderLabel.centerXAnchor.constraint(equalTo: posterImageView.centerXAnchor),
            posterPlaceholderLabel.centerYAnchor.constraint(equalTo: posterImageView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 16),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: actionsStack.leadingAnchor, constant: -14),

            actionsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),
            actionsStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor)
        ])
    }

    func configure(
        entry: ServerWatchHistoryEntry,
        ratings: RatingPair?,
        isDark: Bool,
        onOpenDetail: @escaping () -> Void,
        onOpenInBackgroundTab: @escaping () -> Void,
        onRemove: @escaping () -> Void,
        onContinueFullscreen: @escaping () -> Void
    ) {
        self.onOpenDetail = onOpenDetail
        self.onOpenInBackgroundTab = onOpenInBackgroundTab
        self.onRemove = onRemove
        self.onContinueFullscreen = onContinueFullscreen

        let primaryText = isDark ? NSColor.white : NSColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1)
        let secondaryText = isDark ? NSColor.white.withAlphaComponent(0.74) : NSColor(red: 0.30, green: 0.34, blue: 0.42, alpha: 1)
        let mutedText = isDark ? NSColor.white.withAlphaComponent(0.52) : NSColor(red: 0.46, green: 0.50, blue: 0.58, alpha: 1)
        let accentText = isDark ? NSColor(red: 0.28, green: 0.76, blue: 1.0, alpha: 1) : NSColor(red: 0.07, green: 0.43, blue: 0.86, alpha: 1)
        let cardFill = isDark ? NSColor(red: 0.095, green: 0.105, blue: 0.135, alpha: 1) : NSColor.white
        let borderColor = isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.08)
        let subtleFill = isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)

        cardView.layer?.backgroundColor = cardFill.cgColor
        cardView.layer?.borderColor = borderColor.cgColor

        posterImageView.layer?.backgroundColor = subtleFill.cgColor
        posterPlaceholderLabel.textColor = mutedText

        titleLabel.stringValue = entry.item.title
        titleLabel.textColor = primaryText

        if let year = entry.item.year {
            yearLabel.stringValue = "(\(year))"
            yearLabel.textColor = secondaryText
            yearLabel.isHidden = false
        } else {
            yearLabel.isHidden = true
        }

        if let kp = ratings?.kinopoisk {
            kpBadge.configure(prefix: "КП", score: kp.formattedValue)
            kpBadge.isHidden = false
        } else {
            kpBadge.isHidden = true
        }

        if let imdb = ratings?.imdb {
            imdbBadge.configure(prefix: "IMDb", score: imdb.formattedValue)
            imdbBadge.isHidden = false
        } else {
            imdbBadge.isHidden = true
        }

        watchedInfoLabel.stringValue = entry.watchedInfo
        watchedInfoLabel.textColor = accentText

        if let dub = entry.dubbingName, !dub.isEmpty {
            dubbingPill.configure(text: dub, textColor: secondaryText, bgColor: subtleFill)
            dubbingPill.isHidden = false
        } else {
            dubbingPill.isHidden = true
        }

        if !entry.watchDateText.isEmpty {
            dateLabel.stringValue = "Дата просмотра: \(entry.watchDateText)"
            dateLabel.textColor = mutedText
            dateLabel.isHidden = false
        } else {
            dateLabel.isHidden = true
        }

        bgTabButton.applyStyle(tint: primaryText, bg: subtleFill, border: nil)
        removeButton.applyStyle(tint: secondaryText, bg: subtleFill, border: nil)
        continueButton.applyStyle()

        loadPoster(url: entry.item.posterURL, fallbackTitle: entry.item.title)
    }

    private func loadPoster(url: URL?, fallbackTitle: String) {
        posterTask?.cancel()
        posterTask = nil
        currentPosterURL = url
        posterPlaceholderLabel.stringValue = String(fallbackTitle.prefix(1)).uppercased()

        guard let url else {
            posterImageView.image = nil
            posterPlaceholderLabel.isHidden = false
            return
        }

        if let cached = PosterImageCache.shared.cachedImage(for: url, maxPixelSize: 180)
            ?? PosterImageCache.shared.fallbackCachedPreview(for: url, targetPixelSize: 180) {
            posterImageView.image = cached
            posterPlaceholderLabel.isHidden = true
            return
        }

        posterImageView.image = nil
        posterPlaceholderLabel.isHidden = false
        posterTask = Task { @MainActor [weak self] in
            let loaded = await PosterImageCache.shared.image(for: url, maxPixelSize: 180)
            guard !Task.isCancelled, let self, self.currentPosterURL == url else { return }
            if let loaded {
                self.posterImageView.image = loaded
                self.posterPlaceholderLabel.isHidden = true
            }
        }
    }

    @objc private func handleBgTab() { onOpenInBackgroundTab?() }
    @objc private func handleRemove() { onRemove?() }
    @objc private func handleContinue() { onContinueFullscreen?() }
}

// MARK: - Ячейка локального прогресса

private final class LocalProgressCell: NSTableCellView {
    private let cardView = ClickableCardView()
    private let posterImageView = NSImageView()
    private let posterPlaceholderLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let episodeLabel = NSTextField(labelWithString: "")
    private let dubbingLabel = NSTextField(labelWithString: "")
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var progressFillWidth: NSLayoutConstraint?

    private let removeButton = HistoryIconButton(symbolName: "trash")
    private let continueButton = HistoryAccentButton(title: "Продолжить")

    private var posterTask: Task<Void, Never>?
    private var currentPosterURL: URL?

    private var onOpenDetail: (() -> Void)?
    private var onRemove: (() -> Void)?
    private var onContinueFullscreen: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        setupLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        posterTask?.cancel()
        posterTask = nil
        currentPosterURL = nil
        posterImageView.image = nil
    }

    private func setupLayout() {
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 14
        cardView.layer?.cornerCurve = .continuous
        cardView.layer?.borderWidth = 0.75
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.onClick = { [weak self] in self?.onOpenDetail?() }
        addSubview(cardView)

        posterImageView.wantsLayer = true
        posterImageView.layer?.cornerRadius = 9
        posterImageView.layer?.cornerCurve = .continuous
        posterImageView.layer?.masksToBounds = true
        posterImageView.imageScaling = .scaleProportionallyUpOrDown
        posterImageView.translatesAutoresizingMaskIntoConstraints = false

        posterPlaceholderLabel.font = .systemFont(ofSize: 16, weight: .bold)
        posterPlaceholderLabel.alignment = .center
        posterPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.addSubview(posterPlaceholderLabel)

        titleLabel.font = .systemFont(ofSize: 15.5, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail

        episodeLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        dubbingLabel.font = .systemFont(ofSize: 13, weight: .regular)
        dubbingLabel.lineBreakMode = .byTruncatingTail

        let subRow = NSStackView(views: [episodeLabel, dubbingLabel])
        subRow.orientation = .horizontal
        subRow.alignment = .centerY
        subRow.spacing = 8

        progressTrack.wantsLayer = true
        progressTrack.layer?.cornerRadius = 2
        progressTrack.translatesAutoresizingMaskIntoConstraints = false

        progressFill.wantsLayer = true
        progressFill.layer?.cornerRadius = 2
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        let fillW = progressFill.widthAnchor.constraint(equalToConstant: 4)
        self.progressFillWidth = fillW
        NSLayoutConstraint.activate([
            progressTrack.widthAnchor.constraint(equalToConstant: 240),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            fillW
        ])

        let textStack = NSStackView(views: [titleLabel, subRow, progressTrack])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 6
        textStack.translatesAutoresizingMaskIntoConstraints = false

        removeButton.target = self
        removeButton.action = #selector(handleRemove)
        removeButton.toolTip = "Убрать с локальной полки «Продолжить просмотр»"

        continueButton.target = self
        continueButton.action = #selector(handleContinue)
        continueButton.toolTip = "Сразу продолжить с места остановки во весь экран"

        let actionsStack = NSStackView(views: [removeButton, continueButton])
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 8
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        cardView.addSubview(posterImageView)
        cardView.addSubview(textStack)
        cardView.addSubview(actionsStack)

        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 26),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -26),
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            posterImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            posterImageView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            posterImageView.widthAnchor.constraint(equalToConstant: 54),
            posterImageView.heightAnchor.constraint(equalToConstant: 80),

            posterPlaceholderLabel.centerXAnchor.constraint(equalTo: posterImageView.centerXAnchor),
            posterPlaceholderLabel.centerYAnchor.constraint(equalTo: posterImageView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 16),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: actionsStack.leadingAnchor, constant: -14),

            actionsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),
            actionsStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor)
        ])
    }

    func configure(
        record: WatchProgressRecord,
        isDark: Bool,
        onOpenDetail: @escaping () -> Void,
        onRemove: @escaping () -> Void,
        onContinueFullscreen: @escaping () -> Void
    ) {
        self.onOpenDetail = onOpenDetail
        self.onRemove = onRemove
        self.onContinueFullscreen = onContinueFullscreen

        let primaryText = isDark ? NSColor.white : NSColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1)
        let secondaryText = isDark ? NSColor.white.withAlphaComponent(0.74) : NSColor(red: 0.30, green: 0.34, blue: 0.42, alpha: 1)
        let mutedText = isDark ? NSColor.white.withAlphaComponent(0.52) : NSColor(red: 0.46, green: 0.50, blue: 0.58, alpha: 1)
        let accentText = isDark ? NSColor(red: 0.28, green: 0.76, blue: 1.0, alpha: 1) : NSColor(red: 0.07, green: 0.43, blue: 0.86, alpha: 1)
        let cardFill = isDark ? NSColor(red: 0.095, green: 0.105, blue: 0.135, alpha: 1) : NSColor.white
        let borderColor = isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.08)
        let subtleFill = isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)

        cardView.layer?.backgroundColor = cardFill.cgColor
        cardView.layer?.borderColor = borderColor.cgColor

        posterImageView.layer?.backgroundColor = subtleFill.cgColor
        posterPlaceholderLabel.textColor = mutedText

        titleLabel.stringValue = record.title
        titleLabel.textColor = primaryText

        if record.contentType.isEpisodic {
            episodeLabel.stringValue = "Сезон \(record.season) · Серия \(record.episode)"
            episodeLabel.textColor = accentText
            episodeLabel.isHidden = false
        } else {
            episodeLabel.isHidden = true
        }

        if let dub = record.dubbingName, !dub.isEmpty {
            dubbingLabel.stringValue = dub
            dubbingLabel.textColor = secondaryText
            dubbingLabel.isHidden = false
        } else {
            dubbingLabel.isHidden = true
        }

        progressTrack.layer?.backgroundColor = subtleFill.cgColor
        progressFill.layer?.backgroundColor = accentText.cgColor
        let clamped = min(max(record.progressFraction, 0), 1)
        progressFillWidth?.constant = max(4, 240 * clamped)

        removeButton.applyStyle(tint: secondaryText, bg: subtleFill, border: borderColor)
        continueButton.applyStyle()

        loadPoster(url: record.posterURL, fallbackTitle: record.title)
    }

    private func loadPoster(url: URL?, fallbackTitle: String) {
        posterTask?.cancel()
        posterTask = nil
        currentPosterURL = url
        posterPlaceholderLabel.stringValue = String(fallbackTitle.prefix(1)).uppercased()

        guard let url else {
            posterImageView.image = nil
            posterPlaceholderLabel.isHidden = false
            return
        }

        if let cached = PosterImageCache.shared.cachedImage(for: url, maxPixelSize: 180)
            ?? PosterImageCache.shared.fallbackCachedPreview(for: url, targetPixelSize: 180) {
            posterImageView.image = cached
            posterPlaceholderLabel.isHidden = true
            return
        }

        posterImageView.image = nil
        posterPlaceholderLabel.isHidden = false
        posterTask = Task { @MainActor [weak self] in
            let loaded = await PosterImageCache.shared.image(for: url, maxPixelSize: 180)
            guard !Task.isCancelled, let self, self.currentPosterURL == url else { return }
            if let loaded {
                self.posterImageView.image = loaded
                self.posterPlaceholderLabel.isHidden = true
            }
        }
    }

    @objc private func handleRemove() { onRemove?() }
    @objc private func handleContinue() { onContinueFullscreen?() }
}

// MARK: - Лёгкие AppKit-контролы ячеек (без SwiftUI overhead)

private final class ClickableCardView: NSView {
    var onClick: (() -> Void)?
    private var isPressed = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // Правые кнопки (NSButton) обрабатывают клики сами;
        // любая остальная точка карточки по всей ширине (постер, текст, бейджи, пустая область) открывает тайтл.
        var cur: NSView? = hit
        while let v = cur, v !== self {
            if v is NSButton { return hit }
            cur = v.superview
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        alphaValue = 0.86
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPressed else { return }
        let loc = convert(event.locationInWindow, from: nil)
        alphaValue = bounds.contains(loc) ? 0.86 : 1.0
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        alphaValue = 1.0
        guard wasPressed else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick?()
        }
    }
}

private final class CapsuleLabelNSView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        label.font = .systemFont(ofSize: 12.5, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, textColor: NSColor, bgColor: NSColor) {
        label.stringValue = text
        label.textColor = textColor
        layer?.backgroundColor = bgColor.cgColor
    }
}

private final class RatingPillNSView: NSView {
    private let prefixLabel = NSTextField(labelWithString: "")
    private let scoreLabel = NSTextField(labelWithString: "")
    private let accent: NSColor

    init(accent: NSColor) {
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        layer?.borderWidth = 0.6
        layer?.borderColor = accent.withAlphaComponent(0.42).cgColor

        prefixLabel.font = .systemFont(ofSize: 10.5, weight: .bold)
        prefixLabel.textColor = accent
        scoreLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        scoreLabel.textColor = .white

        let stack = NSStackView(views: [prefixLabel, scoreLabel])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(prefix: String, score: String) {
        prefixLabel.stringValue = prefix
        scoreLabel.stringValue = score
    }
}

private final class HistoryIconButton: NSButton {
    init(symbolName: String) {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        focusRingType = .none
        refusesFirstResponder = true
        imagePosition = .imageOnly
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            image = img.withSymbolConfiguration(cfg)
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 32),
            heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyStyle(tint: NSColor, bg: NSColor, border: NSColor?) {
        contentTintColor = tint
        layer?.backgroundColor = bg.cgColor
        if let border {
            layer?.borderWidth = 0.6
            layer?.borderColor = border.cgColor
        } else {
            layer?.borderWidth = 0
        }
    }
}

private final class HistoryAccentButton: NSButton {
    init(title: String) {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        focusRingType = .none
        refusesFirstResponder = true
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        attributedTitle = NSAttributedString(string: title, attributes: attrs)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 102),
            heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyStyle() {
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }
}
