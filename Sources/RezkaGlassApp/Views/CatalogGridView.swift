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
            filter: appState.filter,
            searchQuery: appState.searchQuery,
            searchSuggestionsCount: appState.searchSuggestions.count,
            searchHistoryCount: appState.searchHistory.count,
            isLoadingCatalog: appState.isLoadingCatalog,
            hasMoreCatalogPages: appState.hasMoreCatalogPages,
            isLoadingMoreCatalog: appState.isLoadingMoreCatalog,
            ratingsVersion: appState.ratingsVersion,
            reactionsVersion: appState.titleReactionsVersion,
            bookmarkFoldersCount: appState.bookmarkFolders.count,
            statusBanner: appState.statusBanner,
            antiBotChallengeURL: appState.antiBotChallengeURL,
            personalizedRecs: appState.personalizedRecommendations,
            personalizedSeedCount: appState.personalizedSeedTitles.count,
            isLoadingPersonalizedRecs: appState.isLoadingPersonalizedRecommendations,
            needsIMDbVerification: appState.needsIMDbVerificationForHome,
            continueWatching: appState.continueWatching,
            newestItems: appState.newestItems,
            upcomingItems: appState.upcomingItems,
            palette: palette,
            appState: appState
        )
        .equatable()
    }
}

/// Тяжёлая лента каталога вынесена в `Equatable`-представление:
/// - когда раздел скрыт, любые обновления `AppState` полностью игнорируются;
/// - когда раздел активен, пересборка происходит ТОЛЬКО при реальном изменении данных самой ленты
///   (фоновые тики плеера, загрузка комментариев открытых вкладок и прочие события не трогают скролл 120 Гц).
private struct CatalogGridContentView: View, Equatable {
    let title: String
    let items: [MediaItem]
    let showFilters: Bool
    let isHomeMode: Bool
    let isActive: Bool
    let filter: CatalogFilter
    let searchQuery: String
    let searchSuggestionsCount: Int
    let searchHistoryCount: Int
    let isLoadingCatalog: Bool
    let hasMoreCatalogPages: Bool
    let isLoadingMoreCatalog: Bool
    let ratingsVersion: Int
    let reactionsVersion: Int
    let bookmarkFoldersCount: Int
    let statusBanner: String?
    let antiBotChallengeURL: URL?
    let personalizedRecs: [RankedRecommendation]
    let personalizedSeedCount: Int
    let isLoadingPersonalizedRecs: Bool
    let needsIMDbVerification: Bool
    let continueWatching: [WatchProgressRecord]
    let newestItems: [MediaItem]
    let upcomingItems: [MediaItem]
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: CatalogGridContentView, rhs: CatalogGridContentView) -> Bool {
        if !lhs.isActive && !rhs.isActive {
            return lhs.palette.isDark == rhs.palette.isDark
        }
        return lhs.isActive == rhs.isActive
            && lhs.title == rhs.title
            && lhs.showFilters == rhs.showFilters
            && lhs.isHomeMode == rhs.isHomeMode
            && lhs.palette.isDark == rhs.palette.isDark
            && lhs.filter == rhs.filter
            && lhs.searchQuery == rhs.searchQuery
            && lhs.searchSuggestionsCount == rhs.searchSuggestionsCount
            && lhs.searchHistoryCount == rhs.searchHistoryCount
            && lhs.isLoadingCatalog == rhs.isLoadingCatalog
            && lhs.hasMoreCatalogPages == rhs.hasMoreCatalogPages
            && lhs.isLoadingMoreCatalog == rhs.isLoadingMoreCatalog
            && lhs.ratingsVersion == rhs.ratingsVersion
            && lhs.reactionsVersion == rhs.reactionsVersion
            && lhs.bookmarkFoldersCount == rhs.bookmarkFoldersCount
            && lhs.statusBanner == rhs.statusBanner
            && lhs.antiBotChallengeURL == rhs.antiBotChallengeURL
            && lhs.items.count == rhs.items.count
            && lhs.items.first?.id == rhs.items.first?.id
            && lhs.items.last?.id == rhs.items.last?.id
            && lhs.personalizedRecs == rhs.personalizedRecs
            && lhs.personalizedSeedCount == rhs.personalizedSeedCount
            && lhs.isLoadingPersonalizedRecs == rhs.isLoadingPersonalizedRecs
            && lhs.needsIMDbVerification == rhs.needsIMDbVerification
            && lhs.continueWatching == rhs.continueWatching
            && lhs.newestItems.count == rhs.newestItems.count
            && lhs.newestItems.first?.id == rhs.newestItems.first?.id
            && lhs.upcomingItems.count == rhs.upcomingItems.count
            && lhs.upcomingItems.first?.id == rhs.upcomingItems.first?.id
    }

    @LocalState private var isSearchFocused: Bool = false
    private let gridColumnCount: Int = 6
    @LocalState private var cardPosterHeight: CGFloat = 240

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

                    let genreOptions: [GenreOption] = {
                        var options = GenreOption.options(for: appState.filter.contentType)
                        if let activeSlug = appState.filter.genre,
                           !activeSlug.isEmpty,
                           !options.contains(where: { $0.slug == activeSlug }) {
                            let label = appState.activeGenreDisplayTitle
                                ?? GenreOption.displayTitle(forSlug: activeSlug, contentType: appState.filter.contentType)
                                ?? activeSlug.capitalized
                            options.append(GenreOption(slug: activeSlug, title: label))
                        }
                        return options
                    }()

                    Picker("Жанр", selection: Binding(
                        get: { appState.filter.genre ?? "" },
                        set: {
                            let nextSlug = $0.isEmpty ? nil : $0
                            if appState.filter.contentType == nil,
                               let slug = nextSlug,
                               let inferred = GenreOption.inferredContentType(forSlug: slug) {
                                appState.filter.contentType = inferred
                            }
                            appState.filter.genre = nextSlug
                            appState.activeGenreDisplayTitle = nextSlug.flatMap {
                                GenreOption.displayTitle(forSlug: $0, contentType: appState.filter.contentType)
                            }
                            Task { await appState.refreshCatalog() }
                        }
                    )) {
                        ForEach(genreOptions) { genre in
                            Text(genre.title).tag(genre.slug)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 170)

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

            // Единый плоский `LazyVStack` как прямой корневой контейнер `ScrollView` (без вложенных `LazyVStack` внутри `VStack`):
            // SwiftUI виртуализирует ряды напрямую по viewport'у без двойных пересчётов высоты родительского контейнера при скролле вниз.
            let rowChunks = chunkItems(items, columns: gridColumnCount)
            GeometryReader { scrollGeo in
                let viewportW = max(320, scrollGeo.size.width)
                let contentW = max(268, viewportW - 52)
                let computedCardW = floor(max(100, (contentW - 16 * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount)))
                let computedPosterH = round(computedCardW * 1.5)
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 16) {
                        if isHomeMode && searchQuery.isEmpty && filter.contentType == nil {
                            PersonalizedRecommendationsShelfView(
                                isActive: isActive,
                                recommendations: personalizedRecs,
                                seedCount: personalizedSeedCount,
                                isLoading: isLoadingPersonalizedRecs,
                                needsIMDbVerification: needsIMDbVerification,
                                reactionsVersion: reactionsVersion,
                                palette: palette,
                                appState: appState
                            )
                            .equatable()
                            .padding(.top, 4)
                            .padding(.bottom, 8)
                        }

                        if isHomeMode && !continueWatching.isEmpty && searchQuery.isEmpty && filter.genre == nil {
                            ContinueWatchingShelfView(
                                isActive: isActive,
                                records: continueWatching,
                                palette: palette,
                                appState: appState
                            )
                            .equatable()
                            .padding(.bottom, 8)
                        }

                        if isHomeMode && !newestItems.isEmpty && searchQuery.isEmpty && filter.contentType == nil {
                            CatalogHorizontalShelfView(
                                isActive: isActive,
                                title: "Новинки",
                                items: newestItems,
                                ratingsVersion: ratingsVersion,
                                reactionsVersion: reactionsVersion,
                                bookmarkFoldersCount: bookmarkFoldersCount,
                                palette: palette,
                                appState: appState
                            )
                            .equatable()
                            .padding(.bottom, 12)
                        }

                        if isHomeMode && !upcomingItems.isEmpty && searchQuery.isEmpty && filter.contentType == nil {
                            CatalogHorizontalShelfView(
                                isActive: isActive,
                                title: "Анонсы",
                                items: upcomingItems,
                                ratingsVersion: ratingsVersion,
                                reactionsVersion: reactionsVersion,
                                bookmarkFoldersCount: bookmarkFoldersCount,
                                palette: palette,
                                appState: appState
                            )
                            .equatable()
                            .padding(.bottom, 12)
                        }

                        LazyVStack(alignment: .leading, spacing: 16) {
                            if isLoadingCatalog && items.isEmpty {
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
                        } else if items.isEmpty && antiBotChallengeURL == nil {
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
                            if isHomeMode && searchQuery.isEmpty {
                                let baseHeading = filter.contentType == nil
                                    ? (filter.sort == .popular ? "Популярное сейчас" : filter.sort.displayName)
                                    : (filter.contentType?.displayName ?? "Каталог")
                                let activeGenreName: String? = filter.genre.flatMap { slug in
                                    appState.activeGenreDisplayTitle
                                        ?? GenreOption.displayTitle(forSlug: slug, contentType: filter.contentType)
                                        ?? slug.capitalized
                                }
                                HStack(spacing: 10) {
                                    Text(activeGenreName.map { "\(baseHeading) · \($0)" } ?? baseHeading)
                                        .font(.system(size: 20, weight: .bold))
                                        .foregroundStyle(palette.primaryText)

                                    if activeGenreName != nil {
                                        Button {
                                            appState.filter.genre = nil
                                            appState.activeGenreDisplayTitle = nil
                                            appState.switchCatalogPage(force: false)
                                        } label: {
                                            Label("Сбросить жанр", systemImage: "xmark.circle.fill")
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(palette.secondaryText)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 4)
                                                .background(palette.subtleFill, in: Capsule())
                                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.top, 6)
                            }

                            ForEach(rowChunks) { chunk in
                                let rowIndex = chunk.rowIndex
                                CatalogCardChunkRowView(
                                    isActive: isActive,
                                    chunkID: chunk.id,
                                    items: chunk.items,
                                    rowWidth: contentW,
                                    cardWidth: computedCardW,
                                    posterHeight: computedPosterH,
                                    rowRatings: chunk.items.map { appState.ratingsByTitleId[$0.id] ?? $0.embeddedRatings },
                                    rowReactionsMask: Self.reactionsMask(for: chunk.items, appState: appState),
                                    bookmarkFoldersCount: bookmarkFoldersCount,
                                    palette: palette,
                                    appState: appState
                                )
                                .equatable()
                                .onAppear {
                                    // Упреждающий прогрев следующих 6 рядов (36 карточек) через единую LIFO-очередь в 512px Retina,
                                    // чтобы постеры были готовы в RAM задолго до появления ряда на экране при быстром скролле вниз.
                                    if rowIndex % 2 == 0 {
                                        let prefetchStart = rowIndex + 1
                                        let prefetchEnd = min(rowChunks.count, prefetchStart + 6)
                                        if prefetchStart < prefetchEnd {
                                            let urls = rowChunks[prefetchStart..<prefetchEnd]
                                                .flatMap(\.items)
                                                .compactMap(\.posterURL)
                                            if !urls.isEmpty {
                                                PosterImageCache.shared.prefetch(urls: urls)
                                            }
                                        }
                                    }
                                    if rowIndex >= max(0, rowChunks.count - 4) && appState.hasMoreCatalogPages && !appState.isLoadingMoreCatalog {
                                        Task { await appState.loadMoreCatalogItems() }
                                    }
                                }
                            }

                            // Плоский футер автоподгрузки без вложенного LazyVStack
                            if hasMoreCatalogPages || isLoadingMoreCatalog {
                                CatalogAutoloadFooterView(
                                    itemCount: items.count,
                                    isLoadingMore: isLoadingMoreCatalog,
                                    hasMorePages: hasMoreCatalogPages,
                                    palette: palette,
                                    onLoadMore: {
                                        Task { await appState.loadMoreCatalogItems() }
                                    }
                                )
                                .equatable()
                            }
                        }
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 28)
                    .frame(width: viewportW, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityHidden(true)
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
        let rowIndex: Int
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
        var rowIdx = 0
        while idx < source.count {
            let end = min(idx + columns, source.count)
            let slice = Array(source[idx..<end])
            let id = "\(slice[0].id)-\(idx)-\(columns)"
            result.append(CatalogRowChunk(id: id, rowIndex: rowIdx, items: slice))
            idx = end
            rowIdx += 1
        }
        return result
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
        InlineVoiceSearchField(
            voiceSearch: appState.voiceSearch,
            searchQuery: Binding(
                get: { appState.searchQuery },
                set: { appState.scheduleSearch($0) }
            ),
            isActive: isActive,
            palette: palette,
            onFocusChanged: { editing in
                isSearchFocused = editing
            }
        )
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

private struct PersonalizedRecommendationsShelfView: View, Equatable {
    let isActive: Bool
    let recommendations: [RankedRecommendation]
    let seedCount: Int
    let isLoading: Bool
    let needsIMDbVerification: Bool
    let reactionsVersion: Int
    let palette: ThemePalette
    let appState: AppState

    @LocalState private var recScrollResetToken: Int = 0

    static func == (lhs: PersonalizedRecommendationsShelfView, rhs: PersonalizedRecommendationsShelfView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.palette.isDark == rhs.palette.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.recommendations == rhs.recommendations
            && lhs.seedCount == rhs.seedCount
            && lhs.isLoading == rhs.isLoading
            && lhs.needsIMDbVerification == rhs.needsIMDbVerification
            && lhs.reactionsVersion == rhs.reactionsVersion
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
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

                        if !recommendations.isEmpty {
                            Text("\(recommendations.count)")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(palette.accent.opacity(0.14), in: Capsule())
                        }
                    }

                    if seedCount > 0 {
                        Text("Рекомендации составлены на основе \(seedCount) тайтлов из вашей истории и оценок")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    } else if isLoading {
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

                if needsIMDbVerification {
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
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(isLoading ? "Подбираем…" : "Обновить рекомендации")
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
                .disabled(isLoading)
                .help("Выбрать 10 новых якорей из истории и пересобрать 20 рекомендаций")
            }

            if !recommendations.isEmpty {
                HorizontalArrowCarousel(arrowVerticalOffset: -36, resetScrollToken: recScrollResetToken) {
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(recommendations) { rec in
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
                    .padding(.vertical, 2)
                }
                .frame(height: 436)
                .opacity(isLoading ? 0.55 : 1.0)
                .animation(.easeOut(duration: 0.22), value: isLoading)
                .onChange(of: isLoading) { wasLoading, isNowLoading in
                    if wasLoading && !isNowLoading && appState.selectedSection == .home {
                        recScrollResetToken += 1
                    }
                }
            } else {
                PassthroughHorizontalScrollView {
                    HStack(spacing: 18) {
                        ForEach(0..<7, id: \.self) { idx in
                            VStack(alignment: .leading, spacing: 10) {
                                RecShimmerCard(width: 236, height: 354, cornerRadius: 18, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                RecShimmerCard(width: 190, height: 16, cornerRadius: 5, isDark: palette.isDark, delay: Double(idx) * 0.08)
                                RecShimmerCard(width: 136, height: 13, cornerRadius: 4, isDark: palette.isDark, delay: Double(idx) * 0.08)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(22)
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
        .task {
            if appState.personalizedRecommendations.isEmpty && (!appState.serverWatchHistory.isEmpty || !appState.continueWatching.isEmpty || !appState.catalogItems.isEmpty) {
                appState.refreshPersonalizedRecommendations(force: false)
            }
        }
    }
}

private struct ContinueWatchingShelfView: View, Equatable {
    let isActive: Bool
    let records: [WatchProgressRecord]
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: ContinueWatchingShelfView, rhs: ContinueWatchingShelfView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.palette.isDark == rhs.palette.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.records == rhs.records
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Продолжить просмотр")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.primaryText)

            HorizontalArrowCarousel {
                HStack(spacing: 16) {
                    ForEach(Array(records.prefix(20))) { record in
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
}

private struct CatalogHorizontalShelfView: View, Equatable {
    let isActive: Bool
    let title: String
    let items: [MediaItem]
    let ratingsVersion: Int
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
            && lhs.ratingsVersion == rhs.ratingsVersion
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
                            fixedCardWidth: 168,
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

private struct CatalogAutoloadFooterView: View, Equatable {
    let itemCount: Int
    let isLoadingMore: Bool
    let hasMorePages: Bool
    let palette: ThemePalette
    let onLoadMore: () -> Void

    static func == (lhs: CatalogAutoloadFooterView, rhs: CatalogAutoloadFooterView) -> Bool {
        lhs.itemCount == rhs.itemCount
            && lhs.isLoadingMore == rhs.isLoadingMore
            && lhs.hasMorePages == rhs.hasMorePages
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            if isLoadingMore {
                ProgressView().controlSize(.small)
                Text("Загрузка следующих тайтлов…")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
        }
        .frame(height: 52)
        .id("catalog-autoload-\(itemCount)")
        .onAppear {
            if hasMorePages && !isLoadingMore {
                onLoadMore()
            }
        }
    }
}

private struct CatalogCardChunkRowView: View, Equatable {
    let isActive: Bool
    let chunkID: String
    let items: [MediaItem]
    let rowWidth: CGFloat
    let cardWidth: CGFloat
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
            && lhs.rowWidth == rhs.rowWidth
            && lhs.cardWidth == rhs.cardWidth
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
            ForEach(0..<items.count, id: \.self) { idx in
                let item = items[idx]
                let rating = idx < rowRatings.count ? rowRatings[idx] : item.embeddedRatings
                let bitBase = idx * 3
                let isLiked = idx < 16 ? ((rowReactionsMask & (1 << bitBase)) != 0) : appState.isTitleLiked(item)
                let isDisliked = idx < 16 ? ((rowReactionsMask & (1 << (bitBase + 1))) != 0) : appState.isTitleDisliked(item)
                let isBookmarked = idx < 16 ? ((rowReactionsMask & (1 << (bitBase + 2))) != 0) : appState.isTitleBookmarked(item)
                MediaCardView(
                    item: item,
                    ratings: rating,
                    onOpen: { appState.openInTab(item, activate: true) },
                    onOpenNewTab: { appState.openInTab(item, activate: false) },
                    palette: palette,
                    onQuickPreview: { appState.presentQuickPreview(for: item) },
                    bookmarkFolders: appState.bookmarkFolders,
                    onAddToFolder: { folder in appState.addCardItemToBookmarkFolder(item, folder: folder) },
                    isLiked: isLiked,
                    isDisliked: isDisliked,
                    isBookmarked: isBookmarked,
                    onToggleLike: { appState.toggleLikeForTitle(item) },
                    onToggleDislike: { appState.toggleDislikeForTitle(item) },
                    onQuickBookmark: { appState.quickToggleBookmark(for: item) },
                    fixedCardWidth: cardWidth,
                    fixedPosterHeight: posterHeight
                )
                .equatable()
                .frame(width: cardWidth, height: cardTotalHeight)
            }
        }
        .frame(width: rowWidth, height: cardTotalHeight, alignment: .leading)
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
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                CachedPosterView(url: rec.posterURL, title: rec.title, cornerRadius: 18, maxPixelSize: 512)
                    .frame(width: 236, height: 354)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(palette.border, lineWidth: 0.85)
                    )

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(rec.sourceBadge)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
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
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .frame(width: 28, height: 28)
                                    .background(Color.black.opacity(0.72), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            HStack(spacing: 5) {
                                Button(action: onLike) {
                                    Image(systemName: "hand.thumbsup.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.green)
                                        .frame(width: 28, height: 28)
                                        .background(Color.black.opacity(0.72), in: Circle())
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)

                                Button(action: onDislike) {
                                    Image(systemName: "hand.thumbsdown.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.red.opacity(0.92))
                                        .frame(width: 28, height: 28)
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
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Color.black.opacity(0.74), in: Capsule())
                        }

                        Spacer(minLength: 4)

                        Button(action: onQuickBookmark) {
                            Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(isBookmarked ? .yellow : .white.opacity(0.92))
                                .frame(width: 28, height: 28)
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
                .padding(10)
            }
            .frame(width: 236, height: 354)

            VStack(alignment: .leading, spacing: 4) {
                Text(rec.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(rec.reasonText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(rec.matchCount >= 2 ? palette.accent : palette.mutedText)
                    .lineLimit(1)
            }
            .frame(width: 236, height: 64, alignment: .topLeading)
        }
        .frame(width: 236)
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

/// Стильная строка поиска со встроенным локальным голосовым поиском TinyASR — без всплывающих поповеров.
/// Подписана на `TinyASRVoiceSearchService` изолированно, чтобы анимация уровня звука не перерисовывала каталог.
private struct InlineVoiceSearchField: View {
    @ObservedObject var voiceSearch: TinyASRVoiceSearchService
    @Binding var searchQuery: String
    let isActive: Bool
    let palette: ThemePalette
    let onFocusChanged: (Bool) -> Void

    @LocalState private var isMicHovered: Bool = false

    private var isListening: Bool {
        if case .listening = voiceSearch.state { return true }
        return false
    }

    private var downloadProgress: Double? {
        if case .downloadingModel(let p, _) = voiceSearch.state { return p }
        return nil
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 8) {
                // Левая иконка: лупа или живой 4-полосный мини-эквалайзер при записи
                switch voiceSearch.state {
                case .listening(_, let level):
                    VoiceEqualizerBars(level: level)
                        .frame(width: 16, height: 15)
                case .downloadingModel, .loadingModel, .finalizing:
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 16, height: 15)
                case .error:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.orange)
                        .frame(width: 16, height: 15)
                case .idle:
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 16, height: 15)
                }

                // Центральное содержимое прямо внутри строки поиска
                Group {
                    switch voiceSearch.state {
                    case .listening(let partial, _):
                        Text(partial.isEmpty ? "Говорите…" : partial)
                            .font(.system(size: 14, weight: partial.isEmpty ? .regular : .medium))
                            .foregroundStyle(partial.isEmpty ? Color.red.opacity(0.85) : palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .downloadingModel(let progress, _):
                        Text("Загрузка TinyASR… \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .loadingModel:
                        Text("Запуск TinyASR…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .finalizing:
                        Text("Распознавание…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .error(let msg):
                        Text(msg)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(msg)
                    case .idle:
                        if isActive {
                            TextField("Поиск по названию...", text: $searchQuery, onEditingChanged: onFocusChanged)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.primaryText)
                        } else {
                            Text(searchQuery.isEmpty ? "Поиск по названию..." : searchQuery)
                                .font(.system(size: 14))
                                .foregroundStyle(searchQuery.isEmpty ? palette.mutedText : palette.primaryText)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                // Правые кнопки: очистка текста + кнопка микрофона / стоп
                if !voiceSearch.state.isBusy && !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.mutedText)
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }

                if isActive {
                    Button {
                        if case .error = voiceSearch.state {
                            voiceSearch.cancel()
                        } else {
                            voiceSearch.toggleListening { transcript, isFinal in
                                searchQuery = transcript
                                if isFinal {
                                    onFocusChanged(false)
                                }
                            }
                        }
                    } label: {
                        ZStack {
                            switch voiceSearch.state {
                            case .listening:
                                Circle()
                                    .fill(Color.red.opacity(0.2))
                                    .frame(width: 22, height: 22)
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(Color.red)
                                    .frame(width: 8, height: 8)
                            case .downloadingModel, .loadingModel, .finalizing, .error:
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.mutedText)
                            case .idle:
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(isMicHovered ? palette.accent : palette.secondaryText)
                            }
                        }
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isMicHovered = $0 }
                    .help(isListening ? "Остановить запись" : "Голосовой поиск (локальный TinyASR)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Тонкая полоска прогресса загрузки модели прямо по нижней кромке поля поиска
            if let progress = downloadProgress {
                GeometryReader { geo in
                    Capsule()
                        .fill(palette.accent)
                        .frame(width: max(8, geo.size.width * CGFloat(progress)), height: 2.5)
                }
                .frame(height: 2.5)
                .padding(.horizontal, 6)
            }
        }
        .frame(width: 296)
        .liquidGlass(cornerRadius: 10, material: .hudWindow, tintOpacity: isListening ? 0.1 : 0.05)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isListening ? Color.red.opacity(0.6) : Color.clear, lineWidth: 1.2)
        )
        .animation(.easeInOut(duration: 0.18), value: isListening)
    }
}

/// Минималистичный 4-полосный эквалайзер, реагирующий на уровень голоса с микрофона.
private struct VoiceEqualizerBars: View {
    let level: Float
    private let weights: [CGFloat] = [0.55, 1.0, 0.78, 0.45]

    var body: some View {
        let clamped = CGFloat(min(1.0, max(0.08, level)))
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { idx in
                Capsule()
                    .fill(Color.red)
                    .frame(width: 2.4, height: max(3.5, 14 * clamped * weights[idx]))
            }
        }
        .animation(.easeOut(duration: 0.09), value: level)
    }
}
