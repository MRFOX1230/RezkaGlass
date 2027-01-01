import SwiftUI
import RezkaCore

struct CatalogGridView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState

    let title: String
    let items: [MediaItem]
    let showFilters: Bool
    let isHomeMode: Bool
    var isActive: Bool = true

    var body: some View {
        CatalogGridContentView(
            title: title,
            items: items,
            showFilters: showFilters,
            isHomeMode: isHomeMode,
            isActive: isActive,
            palette: palette,
            appState: appState
        )
        .equatable()
    }
}

/// Тяжёлая лента каталога вынесена в `Equatable`-представление:
/// пока раздел «Главная» скрыт под другим разделом, любые обновления `AppState` не пересобирают ряды,
/// маски реакций и ленивые страницы. При активном разделе обновления проходят без задержек.
private struct CatalogGridContentView: View, Equatable {
    let title: String
    let items: [MediaItem]
    let showFilters: Bool
    let isHomeMode: Bool
    let isActive: Bool
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: CatalogGridContentView, rhs: CatalogGridContentView) -> Bool {
        if !lhs.isActive && !rhs.isActive {
            return lhs.palette.isDark == rhs.palette.isDark
        }
        return false
    }

    @LocalState private var isSearchFocused: Bool = false
    private let gridColumnCount: Int = 6
    @LocalState private var cardPosterHeight: CGFloat = 240
    @LocalState private var recScrollResetToken: Int = 0

    private let years: [Int?] = [nil, 2026, 2025, 2024, 2023, 2022, 2021, 2020, 2019, 2018]

    var body: some View {
        VStack(spacing: 0) {
            // Верхняя панель фильтров и поиска
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                Spacer()

                if showFilters {
                    Picker("Сортировка", selection: Binding(
                        get: { appState.filter.sort },
                        set: { appState.filter.sort = $0 }
                    )) {
                        ForEach(CatalogSort.allCases) { sort in
                            Text(sort.displayName).tag(sort)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 164)
                    .onChange(of: appState.filter.sort) { _, _ in
                        Task { await appState.refreshCatalog() }
                    }

                    Picker("Жанр", selection: Binding(
                        get: { appState.filter.genre ?? "" },
                        set: {
                            appState.filter.genre = $0.isEmpty ? nil : $0
                            Task { await appState.refreshCatalog() }
                        }
                    )) {
                        ForEach(GenreOption.allRussian) { genre in
                            Text(genre.title).tag(genre.slug)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 145)

                    Picker("Год", selection: Binding(
                        get: { appState.filter.year },
                        set: { appState.filter.year = $0 }
                    )) {
                        Text("Любой год").tag(Optional<Int>.none)
                        ForEach(years.compactMap { $0 }, id: \.self) { y in
                            Text(String(y)).tag(Optional(y))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 118)
                    .onChange(of: appState.filter.year) { _, _ in
                        Task { await appState.refreshCatalog() }
                    }
                }

                searchField
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            if appState.antiBotChallengeURL != nil {
                antiBotBanner
                    .padding(.horizontal, 26)
                    .padding(.bottom, 14)
            } else if let banner = appState.statusBanner {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(banner)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Button("Повторить") {
                        Task { await appState.refreshCatalog() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .liquidGlass(cornerRadius: 12, material: .hudWindow, tintOpacity: 0.05)
                .padding(.horizontal, 26)
                .padding(.bottom, 14)
            }

            if isSearchFocused && (!appState.searchSuggestions.isEmpty || (appState.searchQuery.isEmpty && !appState.searchHistory.isEmpty)) {
                searchDropdown
                    .padding(.horizontal, 26)
                    .padding(.bottom, 12)
            }

            // Единый нативный ScrollView без NSTableView (SwiftUI.List):
            // 1) Верхние полки (Рекомендации, Продолжить просмотр, Новинки, Анонсы) и первые 8 рядов карточек (40 тайтлов)
            //    постоянно удерживаются в CoreAnimation-слоях GPU — 0 пересозданий NSScrollView/NSHostingView и 0 скачков высоты при скролле Главной вверх-вниз!
            // 2) Последующие страницы бесконечной ленты рендерятся лениво через LazyVStack с точным шагом высоты 329pt.
            let rowChunks = chunkItems(items, columns: gridColumnCount)
            GeometryReader { scrollGeo in
                let viewportW = max(320, scrollGeo.size.width)
                let computedPosterH = round(max(100, (viewportW - 52 - 16 * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount)) * 1.5)
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                    if isHomeMode && appState.searchQuery.isEmpty && appState.filter.contentType == nil {
                        personalizedRecommendationsShelf
                            .padding(.top, 4)
                            .padding(.bottom, 24)
                    }

                    if isHomeMode && !appState.continueWatching.isEmpty && appState.searchQuery.isEmpty {
                        continueWatchingShelf
                            .padding(.bottom, 24)
                    }

                    if isHomeMode && !appState.newestItems.isEmpty && appState.searchQuery.isEmpty && appState.filter.contentType == nil {
                        CatalogHorizontalShelfView(
                            isActive: isActive,
                            title: "Новинки",
                            items: appState.newestItems,
                            ratingsCount: appState.ratingsByTitleId.count,
                            reactionsVersion: appState.titleReactionsVersion,
                            bookmarkFoldersCount: appState.bookmarkFolders.count,
                            palette: palette,
                            appState: appState
                        )
                        .equatable()
                        .padding(.bottom, 28)
                    }

                    if isHomeMode && !appState.upcomingItems.isEmpty && appState.searchQuery.isEmpty && appState.filter.contentType == nil {
                        CatalogHorizontalShelfView(
                            isActive: isActive,
                            title: "Анонсы",
                            items: appState.upcomingItems,
                            ratingsCount: appState.ratingsByTitleId.count,
                            reactionsVersion: appState.titleReactionsVersion,
                            bookmarkFoldersCount: appState.bookmarkFolders.count,
                            palette: palette,
                            appState: appState
                        )
                        .equatable()
                        .padding(.bottom, 28)
                    }

                    if appState.isLoadingCatalog && items.isEmpty {
                        VStack(spacing: 16) {
                            ForEach(0..<2, id: \.self) { _ in
                                HStack(spacing: 18) {
                                    ForEach(0..<gridColumnCount, id: \.self) { _ in
                                        Color.gray.opacity(0.14)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 266)
                                            .cornerRadius(13)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    } else if items.isEmpty && appState.antiBotChallengeURL == nil {
                        VStack(spacing: 12) {
                            Image(systemName: "film.stack")
                                .font(.system(size: 38, weight: .light))
                                .foregroundStyle(palette.mutedText)
                            Text("Ничего не найдено")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(palette.primaryText)
                            Text("Измените фильтры, поисковый запрос или проверьте зеркало в разделе «Настройки».")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    } else if !rowChunks.isEmpty {
                        if isHomeMode && appState.searchQuery.isEmpty {
                            Text(appState.filter.contentType == nil
                                 ? (appState.filter.sort == .popular ? "Популярное сейчас" : appState.filter.sort.displayName)
                                 : (appState.filter.contentType?.displayName ?? "Каталог"))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(palette.primaryText)
                                .padding(.top, 6)
                                .padding(.bottom, 16)
                        }

                        let foldersCount = appState.bookmarkFolders.count
                        let eagerCount = min(8, rowChunks.count)

                        // Первые 8 рядов (до 48 карточек первой страницы) монтируются сразу в VStack без пересоздания при скролле
                        VStack(spacing: 16) {
                            ForEach(rowChunks.prefix(eagerCount)) { chunk in
                                CatalogCardChunkRowView(
                                    isActive: isActive,
                                    chunkID: chunk.id,
                                    items: chunk.items,
                                    gridColumnCount: gridColumnCount,
                                    posterHeight: computedPosterH,
                                    rowRatings: chunk.items.map { appState.ratingsByTitleId[$0.id] ?? $0.embeddedRatings },
                                    rowReactionsMask: Self.reactionsMask(for: chunk.items, appState: appState),
                                    bookmarkFoldersCount: foldersCount,
                                    palette: palette,
                                    appState: appState
                                )
                                .equatable()
                            }
                        }

                        // Дополнительные страницы бесконечной ленты — лениво с точными 2:3 пропорциями постеров
                        if rowChunks.count > eagerCount {
                            LazyVStack(spacing: 16) {
                                ForEach(Array(rowChunks.dropFirst(eagerCount).enumerated()), id: \.element.id) { offset, chunk in
                                    let rowIndex = eagerCount + offset
                                    CatalogCardChunkRowView(
                                        isActive: isActive,
                                        chunkID: chunk.id,
                                        items: chunk.items,
                                        gridColumnCount: gridColumnCount,
                                        posterHeight: computedPosterH,
                                        rowRatings: chunk.items.map { appState.ratingsByTitleId[$0.id] ?? $0.embeddedRatings },
                                        rowReactionsMask: Self.reactionsMask(for: chunk.items, appState: appState),
                                        bookmarkFoldersCount: foldersCount,
                                        palette: palette,
                                        appState: appState
                                    )
                                    .equatable()
                                    .onAppear {
                                        // Плавный скролл: пока текущий ряд на экране, заранее декодируем постеры
                                        // следующих двух рядов (12 карточек) в память, чтобы они появлялись без вспышек.
                                        if rowIndex % 2 == 0 {
                                            let prefetchStart = rowIndex + 1
                                            let prefetchEnd = min(rowChunks.count, prefetchStart + 2)
                                            if prefetchStart < prefetchEnd {
                                                let urls = rowChunks[prefetchStart..<prefetchEnd]
                                                    .flatMap(\.items)
                                                    .compactMap(\.posterURL)
                                                if !urls.isEmpty {
                                                    PosterImageCache.shared.prefetch(urls: urls, maxPixelSize: 720)
                                                }
                                            }
                                        }
                                        if rowIndex >= max(0, rowChunks.count - 3) && appState.hasMoreCatalogPages && !appState.isLoadingMoreCatalog {
                                            Task { await appState.loadMoreCatalogItems() }
                                        }
                                    }
                                }
                            }
                            .padding(.top, 16)
                        }

                        // Изолированный футер автоподгрузки: анимация ProgressView включается строго во время сетевой загрузки
                        if appState.hasMoreCatalogPages || appState.isLoadingMoreCatalog {
                            CatalogAutoloadFooterView(itemCount: items.count, palette: palette)
                        }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 28)
                .frame(width: viewportW, alignment: .leading)
                .background(
                    VerticalScrollElasticityLock()
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                )
            }
            .frame(width: scrollGeo.size.width, height: scrollGeo.size.height)
            }
        }
    }

    private struct CatalogRowChunk: Identifiable {
        let id: String
        let items: [MediaItem]
    }

    private func updateGridColumns(for width: CGFloat) {
        let available = max(320, width - 52)
        let spacing: CGFloat = 16
        let cardWidth = max(100, (available - spacing * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount))
        let computedHeight = round(cardWidth * 1.5)
        if abs(computedHeight - cardPosterHeight) >= 1 {
            cardPosterHeight = computedHeight
        }
    }

    private static func reactionsMask(for items: [MediaItem], appState: AppState) -> Int {
        var mask = 0
        for (idx, item) in items.enumerated() where idx < 16 {
            let base = idx * 3
            if appState.isTitleLiked(item) { mask |= (1 << base) }
            if appState.isTitleDisliked(item) { mask |= (1 << (base + 1)) }
            if appState.isTitleBookmarked(item) { mask |= (1 << (base + 2)) }
        }
        return mask
    }

    private func chunkItems(_ source: [MediaItem], columns: Int) -> [CatalogRowChunk] {
        guard !source.isEmpty, columns > 0 else { return [] }
        var result: [CatalogRowChunk] = []
        result.reserveCapacity((source.count + columns - 1) / columns)
        var idx = 0
        while idx < source.count {
            let end = min(idx + columns, source.count)
            let slice = Array(source[idx..<end])
            let id = "\(slice[0].id)-\(idx)-\(columns)"
            result.append(CatalogRowChunk(id: id, items: slice))
            idx = end
        }
        return result
    }

    // MARK: - Персональные рекомендации (крупная витрина: 10 якорей → 20 рекомендаций)

    private var personalizedRecommendationsShelf: some View {
        VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 9) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(palette.accent)
                            Text("Рекомендации для вас")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(palette.primaryText)

                            if !appState.personalizedRecommendations.isEmpty {
                                Text("\(appState.personalizedRecommendations.count)")
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(palette.accent.opacity(0.14), in: Capsule())
                            }
                        }

                        if !appState.personalizedSeedTitles.isEmpty {
                            Text("Рекомендации составлены на основе \(appState.personalizedSeedTitles.count) тайтлов из вашей истории и оценок")
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        } else if appState.isLoadingPersonalizedRecommendations {
                            Text("Анализируем историю, оценки и подбираем 20 рекомендаций…")
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.accent)
                        } else {
                            Text("Популярное и свежие релизы — по мере просмотра лента подстроится под ваш вкус")
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }

                    Spacer()

                    if appState.needsIMDbVerificationForHome {
                        Button {
                            appState.presentIMDbVerification()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("Подключить IMDb")
                                    .font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Пройти проверку IMDb один раз, чтобы рекомендации загружались не только с AniList, но и с IMDb")
                    }

                    Button {
                        recScrollResetToken += 1
                        appState.refreshPersonalizedRecommendations(force: true)
                    } label: {
                        HStack(spacing: 7) {
                            if appState.isLoadingPersonalizedRecommendations {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            Text(appState.isLoadingPersonalizedRecommendations ? "Подбираем…" : "Обновить рекомендации")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.subtleFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.isLoadingPersonalizedRecommendations)
                    .help("Выбрать 10 новых якорей из истории и пересобрать 20 рекомендаций")
                }

                if appState.isLoadingPersonalizedRecommendations && appState.personalizedRecommendations.isEmpty {
                    PassthroughHorizontalScrollView {
                        HStack(spacing: 16) {
                            ForEach(0..<7, id: \.self) { idx in
                                VStack(alignment: .leading, spacing: 8) {
                                    RecShimmerCard(width: 192, height: 288, cornerRadius: 16, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                    RecShimmerCard(width: 156, height: 15, cornerRadius: 5, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                    RecShimmerCard(width: 112, height: 12, cornerRadius: 4, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .transition(.opacity)
                } else if !appState.personalizedRecommendations.isEmpty {
                    HorizontalArrowCarousel(arrowVerticalOffset: -30, resetScrollToken: recScrollResetToken) {
                        // Все 20 рекомендаций держим в готовом HStack (0 создания карточек во время горизонтального 120 Гц скролла)
                        HStack(alignment: .top, spacing: 16) {
                            let _ = appState.titleReactionsVersion
                            ForEach(appState.personalizedRecommendations) { rec in
                                PersonalizedRecommendationCardView(
                                    rec: rec,
                                    isAlreadyLiked: appState.isRecommendationAlreadyLiked(rec),
                                    isBookmarked: appState.isRecommendationBookmarked(rec),
                                    palette: palette,
                                    onOpen: {
                                        let openInBackground = NSEvent.modifierFlags.contains(.command)
                                        appState.openPersonalizedRecommendation(rec, activate: !openInBackground)
                                    },
                                    onDislike: {
                                        appState.dismissPersonalizedRecommendation(rec)
                                    },
                                    onLike: {
                                        appState.likePersonalizedRecommendation(rec)
                                    },
                                    onHideLiked: {
                                        appState.hideLikedRecommendationTemporarily(rec)
                                    },
                                    onQuickBookmark: {
                                        appState.quickToggleBookmark(for: rec)
                                    }
                                )
                                .equatable()
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.vertical, 2)
                    }
                    .frame(height: 360)
                    .opacity(appState.isLoadingPersonalizedRecommendations ? 0.55 : 1.0)
                    .animation(.easeOut(duration: 0.22), value: appState.isLoadingPersonalizedRecommendations)
                    .onChange(of: appState.isLoadingPersonalizedRecommendations) { wasLoading, isNowLoading in
                        if wasLoading && !isNowLoading && appState.selectedSection == .home {
                            recScrollResetToken += 1
                        }
                    }
                } else {
                    PassthroughHorizontalScrollView {
                        HStack(spacing: 16) {
                            ForEach(0..<7, id: \.self) { idx in
                                VStack(alignment: .leading, spacing: 8) {
                                    RecShimmerCard(width: 192, height: 288, cornerRadius: 16, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                    RecShimmerCard(width: 156, height: 15, cornerRadius: 5, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                    RecShimmerCard(width: 112, height: 12, cornerRadius: 4, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(20)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: palette.isDark
                                ? [Color(red: 0.11, green: 0.13, blue: 0.19).opacity(0.88), Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.72)]
                                : [Color.white.opacity(0.95), Color(red: 0.94, green: 0.96, blue: 0.99).opacity(0.92)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.9)
            )
            .animation(.easeOut(duration: 0.25), value: appState.personalizedRecommendations.isEmpty)
        .task {
            if appState.personalizedRecommendations.isEmpty && (!appState.serverWatchHistory.isEmpty || !appState.continueWatching.isEmpty || !appState.catalogItems.isEmpty) {
                appState.refreshPersonalizedRecommendations(force: false)
            }
        }
    }

    // MARK: - Hero Banner

    private func heroBanner(for item: MediaItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geo in
                ZStack {
                    Color(white: 0.08)
                    PreblurredBackdropView(url: item.posterURL)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.50)
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.86),
                            Color.black.opacity(0.50),
                            Color.black.opacity(0.22)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    LinearGradient(
                        colors: [Color.clear, Color.black.opacity(0.78)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .drawingGroup()
            }

            HStack(alignment: .bottom, spacing: 26) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 10) {
                        Text("ВЫБОР РЕДАКЦИИ")
                            .font(.system(size: 11.5, weight: .bold))
                            .tracking(1.1)
                            .foregroundStyle(.white.opacity(0.78))
                        RatingBadgesView(
                            ratings: appState.ratingsByTitleId[item.id] ?? item.embeddedRatings,
                            compact: false,
                            forceDarkBackdrop: true
                        )
                    }

                    Text(item.title)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        if let year = item.year {
                            Text(String(year))
                        }
                        if let country = item.country {
                            Text("· \(country)")
                        }
                        if !item.genres.isEmpty {
                            Text("· \(item.genres.prefix(3).joined(separator: ", "))")
                        }
                    }
                    .font(.system(size: 14.5))
                    .foregroundStyle(.white.opacity(0.80))

                    HStack(spacing: 12) {
                        Button {
                            appState.openInTab(item, activate: true)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                Text("Открыть и смотреть")
                                    .font(.system(size: 14.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.22), in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.36), lineWidth: 0.8)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            appState.openInTab(item, activate: false)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "plus.rectangle.on.rectangle")
                                Text("В новую вкладку")
                                    .font(.system(size: 13.5, weight: .medium))
                            }
                            .foregroundStyle(.white.opacity(0.90))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.10), in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }

                Spacer()

                CachedPosterView(url: item.posterURL, title: item.title, cornerRadius: 12)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .frame(height: 200)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                    )
            }
            .padding(26)
        }
        .frame(height: 256)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.8)
        )
    }

    // MARK: - Полка «Продолжить просмотр»

    private var continueWatchingShelf: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Продолжить просмотр")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.primaryText)

            HorizontalArrowCarousel {
                HStack(spacing: 16) {
                    ForEach(Array(appState.continueWatching.prefix(20))) { record in
                        Button {
                            appState.resumeProgress(record, autoPlay: false, enterFullscreen: false)
                        } label: {
                            HStack(spacing: 14) {
                                CachedPosterView(url: record.posterURL, title: record.title, cornerRadius: 9, maxPixelSize: 180)
                                    .frame(width: 64, height: 96)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(record.title)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    if record.contentType.isEpisodic {
                                        Text("Сезон \(record.season) · Серия \(record.episode)")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    if let dub = record.dubbingName {
                                        Text(dub)
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.mutedText)
                                            .lineLimit(1)
                                    }
                                    // Лёгкая Metal-полоска прогресса вместо AppKit NSProgressIndicator (0 тормозов в ScrollView)
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(palette.subtleFill)
                                        Capsule()
                                            .fill(palette.accent)
                                            .frame(width: max(4, 145 * min(max(record.progressFraction, 0), 1)))
                                    }
                                    .frame(width: 145, height: 4)
                                }
                            }
                            .padding(12)
                            .frame(width: 256, height: 120, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(palette.isDark ? Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.88) : Color.white.opacity(0.94))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(palette.border, lineWidth: 0.7)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Продолжить просмотр") {
                                appState.resumeProgress(record)
                            }
                            Button("Открыть в фоновой вкладке") {
                                appState.openInTab(record.toMediaItem(), activate: false)
                            }
                            Divider()
                            Button("Убрать с полки «Продолжить просмотр»", role: .destructive) {
                                appState.removeLocalContinueWatching(record)
                            }
                        }
                    }
                }
            }
            .frame(height: 124)
        }
    }

    private func horizontalShelf(title: String, items: [MediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.primaryText)
            HorizontalArrowCarousel(arrowVerticalOffset: -30) {
                HStack(alignment: .top, spacing: 18) {
                    let _ = appState.titleReactionsVersion
                    ForEach(items) { item in
                        MediaCardView(
                            item: item,
                            ratings: appState.ratingsByTitleId[item.id] ?? item.embeddedRatings,
                            onOpen: { appState.openInTab(item, activate: true) },
                            onOpenNewTab: { appState.openInTab(item, activate: false) },
                            palette: palette,
                            onQuickPreview: { appState.presentQuickPreview(for: item) },
                            bookmarkFolders: appState.bookmarkFolders,
                            onAddToFolder: { folder in appState.addCardItemToBookmarkFolder(item, folder: folder) },
                            isLiked: appState.isTitleLiked(item),
                            isDisliked: appState.isTitleDisliked(item),
                            isBookmarked: appState.isTitleBookmarked(item),
                            onToggleLike: { appState.toggleLikeForTitle(item) },
                            onToggleDislike: { appState.toggleDislikeForTitle(item) },
                            onQuickBookmark: { appState.quickToggleBookmark(for: item) },
                            fixedPosterHeight: 252
                        )
                        .equatable()
                        .frame(width: 168)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 318)
        }
    }

    // MARK: - Баннер антибота и Поиск

    private var antiBotBanner: some View {
        HStack(spacing: 16) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 28))
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Требуется проверка безопасности зеркала HDRezka")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Text("Зеркало запросило подтверждение («Проверяем, что вы не бот!»). Пройдите проверку прямо во встроенном окне приложения — без перехода во внешний браузер.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            Button("Пройти проверку / Войти") {
                appState.presentWebAuth(forAntiBot: true)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(16)
        .liquidGlass(cornerRadius: 14, material: .hudWindow, tintOpacity: 0.06)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5))
                .foregroundStyle(palette.secondaryText)
            if isActive {
                TextField("Поиск по названию...", text: Binding(
                    get: { appState.searchQuery },
                    set: { appState.scheduleSearch($0) }
                ), onEditingChanged: { editing in
                    isSearchFocused = editing
                })
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(palette.primaryText)
            } else {
                Text(appState.searchQuery.isEmpty ? "Поиск по названию..." : appState.searchQuery)
                    .font(.system(size: 14))
                    .foregroundStyle(appState.searchQuery.isEmpty ? palette.mutedText : palette.primaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !appState.searchQuery.isEmpty {
                Button {
                    appState.scheduleSearch("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.mutedText)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: 265)
        .liquidGlass(cornerRadius: 10, material: .hudWindow, tintOpacity: 0.05)
    }

    private var searchDropdown: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !appState.searchSuggestions.isEmpty {
                Text("ПОДСКАЗКИ")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(palette.mutedText)
                ForEach(appState.searchSuggestions) { suggestion in
                    Button {
                        isSearchFocused = false
                        appState.openInTab(suggestion, activate: true)
                    } label: {
                        HStack {
                            Text(suggestion.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                            if let year = suggestion.year {
                                Text("(\(year))")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            RatingBadgesView(ratings: suggestion.embeddedRatings, compact: true)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else if !appState.searchHistory.isEmpty {
                HStack {
                    Text("НЕДАВНИЕ ЗАПРОСЫ")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(palette.mutedText)
                    Spacer()
                    Button {
                        appState.clearSearchHistory()
                    } label: {
                        Text("Очистить")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 8) {
                    ForEach(appState.searchHistory.prefix(6), id: \.self) { query in
                        Button {
                            isSearchFocused = false
                            appState.scheduleSearch(query)
                        } label: {
                            Text(query)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.primaryText)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(palette.subtleFill, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .liquidGlass(cornerRadius: 12, material: .hudWindow, tintOpacity: 0.06)
    }
}

private struct CatalogHorizontalShelfView: View, Equatable {
    let isActive: Bool
    let title: String
    let items: [MediaItem]
    let ratingsCount: Int
    let reactionsVersion: Int
    let bookmarkFoldersCount: Int
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: CatalogHorizontalShelfView, rhs: CatalogHorizontalShelfView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.palette.isDark == rhs.palette.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.title == rhs.title
            && lhs.items.count == rhs.items.count
            && lhs.items.first?.id == rhs.items.first?.id
            && lhs.ratingsCount == rhs.ratingsCount
            && lhs.reactionsVersion == rhs.reactionsVersion
            && lhs.bookmarkFoldersCount == rhs.bookmarkFoldersCount
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.primaryText)
            HorizontalArrowCarousel(arrowVerticalOffset: -30) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(items) { item in
                        MediaCardView(
                            item: item,
                            ratings: appState.ratingsByTitleId[item.id] ?? item.embeddedRatings,
                            onOpen: { appState.openInTab(item, activate: true) },
                            onOpenNewTab: { appState.openInTab(item, activate: false) },
                            palette: palette,
                            onQuickPreview: { appState.presentQuickPreview(for: item) },
                            bookmarkFolders: appState.bookmarkFolders,
                            onAddToFolder: { folder in appState.addCardItemToBookmarkFolder(item, folder: folder) },
                            isLiked: appState.isTitleLiked(item),
                            isDisliked: appState.isTitleDisliked(item),
                            isBookmarked: appState.isTitleBookmarked(item),
                            onToggleLike: { appState.toggleLikeForTitle(item) },
                            onToggleDislike: { appState.toggleDislikeForTitle(item) },
                            onQuickBookmark: { appState.quickToggleBookmark(for: item) },
                            fixedPosterHeight: 252
                        )
                        .equatable()
                        .frame(width: 168)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 318)
        }
    }
}

private struct CatalogAutoloadFooterView: View {
    @EnvironmentObject private var appState: AppState
    let itemCount: Int
    let palette: ThemePalette

    var body: some View {
        LazyVStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer()
                if appState.isLoadingMoreCatalog {
                    ProgressView().controlSize(.small)
                    Text("Загрузка следующих тайтлов…")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }
            .frame(height: 52)
            .padding(.top, 14)
            .id("catalog-autoload-\(itemCount)")
            .onAppear {
                if appState.hasMoreCatalogPages && !appState.isLoadingMoreCatalog {
                    Task { await appState.loadMoreCatalogItems() }
                }
            }
        }
    }
}

private struct CatalogCardChunkRowView: View, Equatable {
    let isActive: Bool
    let chunkID: String
    let items: [MediaItem]
    let gridColumnCount: Int
    let posterHeight: CGFloat
    let rowRatings: [RatingPair?]
    let rowReactionsMask: Int
    let bookmarkFoldersCount: Int
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: CatalogCardChunkRowView, rhs: CatalogCardChunkRowView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.palette.isDark == rhs.palette.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.chunkID == rhs.chunkID
            && lhs.gridColumnCount == rhs.gridColumnCount
            && lhs.posterHeight == rhs.posterHeight
            && lhs.items == rhs.items
            && lhs.rowRatings == rhs.rowRatings
            && lhs.rowReactionsMask == rhs.rowReactionsMask
            && lhs.bookmarkFoldersCount == rhs.bookmarkFoldersCount
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        let cardTotalHeight = posterHeight + 63
        HStack(alignment: .top, spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                let rating = idx < rowRatings.count ? rowRatings[idx] : item.embeddedRatings
                MediaCardView(
                    item: item,
                    ratings: rating,
                    onOpen: { appState.openInTab(item, activate: true) },
                    onOpenNewTab: { appState.openInTab(item, activate: false) },
                    palette: palette,
                    onQuickPreview: { appState.presentQuickPreview(for: item) },
                    bookmarkFolders: appState.bookmarkFolders,
                    onAddToFolder: { folder in appState.addCardItemToBookmarkFolder(item, folder: folder) },
                    isLiked: appState.isTitleLiked(item),
                    isDisliked: appState.isTitleDisliked(item),
                    isBookmarked: appState.isTitleBookmarked(item),
                    onToggleLike: { appState.toggleLikeForTitle(item) },
                    onToggleDislike: { appState.toggleDislikeForTitle(item) },
                    onQuickBookmark: { appState.quickToggleBookmark(for: item) },
                    fixedPosterHeight: posterHeight
                )
                .equatable()
                .frame(maxWidth: .infinity)
                .frame(height: cardTotalHeight)
            }
            if items.count < gridColumnCount {
                ForEach(0..<(gridColumnCount - items.count), id: \.self) { _ in
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: cardTotalHeight)
                }
            }
        }
        .frame(height: cardTotalHeight)
    }
}

private struct PersonalizedRecommendationCardView: View, Equatable {
    let rec: RankedRecommendation
    let isAlreadyLiked: Bool
    let isBookmarked: Bool
    let palette: ThemePalette
    let onOpen: () -> Void
    let onDislike: () -> Void
    let onLike: () -> Void
    let onHideLiked: () -> Void
    let onQuickBookmark: () -> Void

    static func == (lhs: PersonalizedRecommendationCardView, rhs: PersonalizedRecommendationCardView) -> Bool {
        lhs.rec.id == rhs.rec.id
            && lhs.isAlreadyLiked == rhs.isAlreadyLiked
            && lhs.isBookmarked == rhs.isBookmarked
            && lhs.rec.posterURL == rhs.rec.posterURL
            && lhs.rec.ratingText == rhs.rec.ratingText
            && lhs.rec.reasonText == rhs.rec.reasonText
            && lhs.rec.sourceBadge == rhs.rec.sourceBadge
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .topLeading) {
                CachedPosterView(url: rec.posterURL, title: rec.title, cornerRadius: 16)
                    .frame(width: 192, height: 288)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(palette.border, lineWidth: 0.8)
                    )

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(rec.sourceBadge)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                (rec.sourceBadge == "Открытие"
                                 ? Color.purple.opacity(0.88)
                                 : (rec.sourceBadge.contains("IMDb")
                                    ? Color(red: 0.92, green: 0.72, blue: 0.12).opacity(0.92)
                                    : (rec.sourceBadge.contains("AniList")
                                       ? Color(red: 0.18, green: 0.56, blue: 0.96).opacity(0.90)
                                       : Color.black.opacity(0.68)))),
                                in: Capsule()
                            )

                        Spacer(minLength: 4)

                        if isAlreadyLiked {
                            Button(action: onHideLiked) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .frame(width: 26, height: 26)
                                    .background(Color.black.opacity(0.72), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            HStack(spacing: 4) {
                                Button(action: onLike) {
                                    Image(systemName: "hand.thumbsup.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(.green)
                                        .frame(width: 26, height: 26)
                                        .background(Color.black.opacity(0.72), in: Circle())
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)

                                Button(action: onDislike) {
                                    Image(systemName: "hand.thumbsdown.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(.red.opacity(0.92))
                                        .frame(width: 26, height: 26)
                                        .background(Color.black.opacity(0.72), in: Circle())
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Spacer()

                    HStack(alignment: .bottom, spacing: 6) {
                        if let ratingText = rec.ratingText {
                            Text(ratingText)
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.74), in: Capsule())
                        }

                        Spacer(minLength: 4)

                        Button(action: onQuickBookmark) {
                            Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(isBookmarked ? .yellow : .white.opacity(0.92))
                                .frame(width: 26, height: 26)
                                .background(Color.black.opacity(0.78), in: Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            isBookmarked ? Color.yellow.opacity(0.80) : Color.white.opacity(0.18),
                                            lineWidth: 0.9
                                        )
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(9)
            }
            .frame(width: 192, height: 288)

            VStack(alignment: .leading, spacing: 4) {
                Text(rec.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(rec.reasonText)
                    .font(.system(size: 12))
                    .foregroundStyle(rec.matchCount >= 2 ? palette.accent : palette.mutedText)
                    .lineLimit(1)
            }
            .frame(width: 192, height: 58, alignment: .topLeading)
        }
        .frame(width: 192)
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
    }
}

/// Лёгкий анимированный скелетон карточки рекомендаций — мягкий перелив в стиле Apple TV+,
/// строго обрезанный по контуру самой карточки.
private struct RecShimmerCard: View {
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    let isDark: Bool
    let delay: Double

    @LocalState private var isGlowing: Bool = false

    var body: some View {
        let baseColor = isDark ? Color.white.opacity(0.065) : Color.black.opacity(0.055)
        let glowColor = isDark ? Color.white.opacity(0.145) : Color.black.opacity(0.12)

        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(isGlowing ? glowColor : baseColor)
            .frame(width: width, height: height)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.95).delay(delay).repeatForever(autoreverses: true)) {
                    isGlowing = true
                }
            }
    }
}
