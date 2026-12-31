import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer

/// Страница / вкладка фильма или сериала (объединяет компоновку `mrgsdev/HDRezka_macOS` и архитектуру вкладок `RezkaGlass`):
/// 1. Шапка тайтла (размытый фон постера, рубрика, название, постер 2:3, КП/IMDb + 10 звёзд HDRezka, метаданные, топы, кнопки Смотреть / Трейлер / Папки закладок)
/// 2. Описание («Про что...»)
/// 3. Выбор озвучки (+ «Не можешь выбрать озвучку?» с процентами популярности) и выбор сезона (СТРОГО ПЕРЕД плеером)
/// 4. Блок встроенного плеера `libmpv` (НЕ первый блок) с плавающим HUD, качеством Ultra/4K, Simple 2x / Anime 4K и hold-to-2x
/// 5. Сетка серий + График выхода серий со статусами «Вышла / Ожидается» и серверной отметкой «Просмотрено»
/// 6. Все части франшизы, Рекомендации («Смотрите также») и Отзывы со скрытием спойлеров и лайками
struct TitleDetailPlayerView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var downloadManager: DownloadManager

    @LocalState private var showStatsOverlay = false
    @LocalState private var isHUDVisible = true
    @LocalState private var showAllScheduleRows = false
    @LocalState private var scheduleSeasonFilter: Int?
    @LocalState private var showAllFranchiseParts = false
    @LocalState private var showDubPopularityPopover = false
    @LocalState private var pendingVoteScore: Int?
    @LocalState private var pendingDeleteEpisode: DownloadedEpisodeRecord?
    @LocalState private var showCreateBookmarkFolderAlert = false
    @LocalState private var newBookmarkFolderName = ""
    @LocalState private var revealedSpoilers: Set<String> = []
    @LocalState private var hideHUDTask: Task<Void, Never>?
    @LocalState private var lastPointerActivityAt: CFAbsoluteTime = 0
    @LocalState private var measuredColumnWidth: CGFloat = 960
    @LocalState private var isTitleEntered: Bool = false

    private let topAnchorID = "rezka-title-top"
    private let playerAnchorID = "rezka-player-block"

    var body: some View {
        GeometryReader { scrollGeo in
            let viewportW = max(320, scrollGeo.size.width)
            ScrollViewReader { scrollProxy in
            // Единый нативный ScrollView без NSTableView (SwiftUI.List):
            // 1) Блок плеера `MPVMetalHostView` (`CAOpenGLLayer`) НИКОГДА не демонтируется при прокрутке к сериям/комментариям;
            // 2) Нулевые скачки `estimatedRowHeight` у NSTableView и 120 Гц GPU-трансляция слоёв CoreAnimation;
            // 3) Сотни отзывов внизу лениво подгружаются через `LazyVStack`.
            ScrollView(.vertical, showsIndicators: true) {
                if let detail = appState.activeDetail {
                    VStack(spacing: 24) {
                        // 1–2. Шапка тайтла + описание поверх плавно затухающего постера
                        ZStack(alignment: .top) {
                            posterWashBackdrop(posterURL: detail.item.posterURL, title: detail.item.title)
                                .opacity(isTitleEntered ? 1 : 0)

                            VStack(alignment: .leading, spacing: 26) {
                                headerBlock(detail, scrollProxy: scrollProxy)

                                if !detail.description.isEmpty || appState.isLoadingDetail {
                                    descriptionBlock(detail)
                                }
                            }
                            .padding(.horizontal, 36)
                            .padding(.top, 26)
                            .padding(.bottom, 12)
                            .frame(maxWidth: 1240, alignment: .leading)
                            .frame(maxWidth: .infinity)
                        }
                        .id(topAnchorID)
                        .opacity(isTitleEntered ? 1 : 0)
                        .offset(y: isTitleEntered ? 0 : 14)
                        .animation(.easeOut(duration: 0.24), value: appState.isLoadingDetail)

                        // 3. Выбор озвучки (+ таблица популярности) и сезона (ПЕРЕД плеером)
                        dubbingAndSeasonBlock(detail)
                            .padding(.horizontal, 36)
                            .frame(maxWidth: 1240, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .opacity(isTitleEntered ? 1 : 0)

                        // 4. Блок встроенного плеера libmpv
                        playerBlock(detail)
                            .padding(.horizontal, 36)
                            .frame(maxWidth: 1240, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .id(playerAnchorID)

                        // 5. Сетка серий + График выхода серий
                        if !detail.seasons.isEmpty || !detail.releasedEpisodes.isEmpty {
                            episodesAndScheduleBlock(detail, scrollProxy: scrollProxy)
                                .padding(.horizontal, 36)
                                .frame(maxWidth: 1240, alignment: .leading)
                                .frame(maxWidth: .infinity)
                        }

                        // 6. Все части франшизы
                        if let franchise = detail.franchise, !franchise.parts.isEmpty {
                            franchiseBlock(franchise)
                                .padding(.horizontal, 36)
                                .frame(maxWidth: 1240, alignment: .leading)
                                .frame(maxWidth: .infinity)
                        }

                        // 7. Рекомендации («Смотрите также» — скрыты в офлайн-режиме)
                        if !appState.isActiveTabOffline && (!appState.imdbRecommendations.isEmpty || appState.isLoadingIMDbRecommendations || appState.imdbVerificationURL != nil) {
                            recommendationsBlock(detail)
                                .padding(.horizontal, 36)
                                .frame(maxWidth: 1240, alignment: .leading)
                                .frame(maxWidth: .infinity)
                        }

                        // 8. Отзывы зрителей — скрыты в офлайн-режиме
                        if !appState.isActiveTabOffline {
                            let contentColW = max(320, min(1240, viewportW) - 72)
                            let eagerReviewCount = min(25, detail.reviews.count)
                            VStack(spacing: 12) {
                                reviewsHeaderRow(detail)
                                    .frame(width: contentColW, alignment: .leading)

                                // Первые 25 комментариев (обычно вся 1-я страница) рендерятся сразу с фиксированной шириной —
                                // 0 пересчётов высоты documentView и 0 создания вью во время 120 Гц прокрутки!
                                VStack(spacing: 10) {
                                    ForEach(Array(detail.reviews.prefix(eagerReviewCount))) { rev in
                                        ReviewRowView(
                                            review: rev,
                                            contentWidth: contentColW,
                                            palette: palette,
                                            onToggleLike: {
                                                appState.toggleLikeOnReview(rev)
                                            }
                                        )
                                        .equatable()
                                    }
                                }
                                .frame(width: contentColW, alignment: .leading)

                                if detail.reviews.count > eagerReviewCount {
                                    LazyVStack(spacing: 10) {
                                        ForEach(Array(detail.reviews.dropFirst(eagerReviewCount))) { rev in
                                            ReviewRowView(
                                                review: rev,
                                                contentWidth: contentColW,
                                                palette: palette,
                                                onToggleLike: {
                                                    appState.toggleLikeOnReview(rev)
                                                }
                                            )
                                            .equatable()
                                        }
                                    }
                                    .frame(width: contentColW, alignment: .leading)
                                }

                                if appState.hasMoreComments || detail.commentsTotalCount > detail.reviews.count {
                                    reviewsLoadMoreRow
                                        .padding(.top, 4)
                                        .padding(.bottom, 34)
                                        .frame(width: contentColW, alignment: .leading)
                                } else {
                                    Color.clear.frame(height: 24)
                                }
                            }
                            .frame(width: viewportW, alignment: .center)
                        } else {
                            Color.clear.frame(height: 28)
                        }
                    }
                    .frame(width: viewportW, alignment: .top)
                    .background(
                        VerticalScrollElasticityLock()
                            .frame(width: 0, height: 0)
                            .allowsHitTesting(false)
                    )
                }
            }
            .frame(width: scrollGeo.size.width, height: scrollGeo.size.height)
            .onAppear {
                let w = max(320, min(1240, viewportW) - 72)
                if abs(measuredColumnWidth - w) > 1 { measuredColumnWidth = w }
            }
            .onChange(of: viewportW) { _, newWidth in
                let w = max(320, min(1240, newWidth) - 72)
                if abs(measuredColumnWidth - w) > 1 { measuredColumnWidth = w }
            }
            .task(id: tabManager.activeTabID) {
                // При переходе на новый тайтл сбрасываем скролл в самый верх.
                // Если тайтл уже в кэше — показываем его мгновенно без задержки и скрытия!
                scrollProxy.scrollTo(topAnchorID, anchor: .top)
                if appState.isLoadingDetail {
                    isTitleEntered = false
                    withAnimation(.easeOut(duration: 0.18)) {
                        isTitleEntered = true
                    }
                } else {
                    isTitleEntered = true
                }
            }
        }
        }
        .alert(
            "Удалить скачанную серию с диска?",
            isPresented: Binding(
                get: { pendingDeleteEpisode != nil },
                set: { if !$0 { pendingDeleteEpisode = nil } }
            )
        ) {
            Button("Удалить", role: .destructive) {
                if let ep = pendingDeleteEpisode {
                    downloadManager.deleteEpisode(ep)
                }
                pendingDeleteEpisode = nil
            }
            Button("Отмена", role: .cancel) {
                pendingDeleteEpisode = nil
            }
        } message: {
            if let ep = pendingDeleteEpisode {
                Text("Сезон \(ep.season) · Серия \(ep.episode) (\(ep.dubbingName)) будет удалена из папки загрузок.")
            }
        }
        .alert(
            "Оценить тайтл на \(pendingVoteScore ?? 0) из 10?",
            isPresented: Binding(
                get: { pendingVoteScore != nil },
                set: { if !$0 { pendingVoteScore = nil } }
            )
        ) {
            Button("Оценить") {
                if let score = pendingVoteScore {
                    appState.submitSiteRatingVote(score: score)
                }
                pendingVoteScore = nil
            }
            Button("Отмена", role: .cancel) {
                pendingVoteScore = nil
            }
        } message: {
            Text("HDRezka принимает одну оценку от аккаунта — изменить её позже на сайте нельзя.")
        }
        .alert("Новая папка закладок", isPresented: $showCreateBookmarkFolderAlert) {
            TextField("Название папки", text: $newBookmarkFolderName)
            Button("Создать и добавить") {
                let name = newBookmarkFolderName
                newBookmarkFolderName = ""
                Task {
                    await appState.createNewBookmarkFolder(name: name, addActiveTitleAfter: true)
                }
            }
            Button("Отмена", role: .cancel) {
                newBookmarkFolderName = ""
            }
        }
    }

    // MARK: - Атмосферная подложка постера (полноширинное мягкое размытие как в референсе)

    private func posterWashBackdrop(posterURL: URL?, title: String) -> some View {
        ZStack {
            PreblurredBackdropView(url: posterURL)
                .frame(maxWidth: .infinity)
                .frame(height: 700)
                .clipped()
                .saturation(palette.isDark ? 1.35 : 1.25)
                .opacity(palette.isDark ? 0.42 : 0.48)

            // Мягкая вуаль для идеальной читаемости текста поверх любых оттенков постера
            LinearGradient(
                stops: [
                    .init(color: (palette.isDark ? Color.black : Color.white).opacity(palette.isDark ? 0.25 : 0.34), location: 0.0),
                    .init(color: (palette.isDark ? Color.black : Color.white).opacity(palette.isDark ? 0.50 : 0.56), location: 0.55),
                    .init(color: (palette.isDark ? Color.black : Color.white).opacity(0.0), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 700)
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black.opacity(0.85), location: 0.50),
                    .init(color: .black.opacity(0.28), location: 0.80),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .allowsHitTesting(false)
    }

    // MARK: - 1. Шапка тайтла (компоновка без тяжёлых рамок, прямо поверх размытого постера)

    private func headerBlock(_ detail: MediaDetail, scrollProxy: ScrollViewProxy) -> some View {
        let activeTab = tabManager.activeTab
        let hasSavedProgress = (activeTab?.playbackTimestamp ?? 0) > 15
        let ratings = appState.ratingsByTitleId[detail.item.id] ?? detail.item.embeddedRatings

        return VStack(alignment: .leading, spacing: 20) {
            // Заголовок во всю ширину над постером и метаданными (как на референсе)
            VStack(alignment: .leading, spacing: 6) {
                Text(detail.item.title)
                    .font(.system(size: 33, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if let orig = detail.item.originalTitle, !orig.isEmpty {
                    Text(orig)
                        .font(.system(size: 17.5, weight: .regular))
                        .foregroundStyle(palette.secondaryText)
                        .textSelection(.enabled)
                }

                if let status = detail.statusText, !status.isEmpty {
                    Text(status)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.primaryText.opacity(0.90))
                        .padding(.top, 2)
                }
            }

            HStack(alignment: .top, spacing: 32) {
                // Левая колонка: Постер 2:3 + «Смотреть трейлер» + «Смотреть» / «В закладки»
                VStack(spacing: 11) {
                    CachedPosterView(url: detail.item.posterURL, title: detail.item.title, cornerRadius: 14)
                        .aspectRatio(2.0 / 3.0, contentMode: .fill)
                        .frame(width: 224, height: 336)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(palette.isDark ? 0.16 : 0.45), lineWidth: 0.9)
                        )

                    // Кнопка «Смотреть трейлер» (светлая мягкая капсула прямо под постером, как в референсе)
                    if detail.hasTrailer {
                        Button {
                            appState.openActiveTrailer()
                        } label: {
                            HStack(spacing: 8) {
                                if appState.isLoadingTrailer {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 12))
                                }
                                Text("Смотреть трейлер")
                                    .font(.system(size: 14.5, weight: .semibold))
                            }
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(palette.isDark ? Color.white.opacity(0.12) : Color.white.opacity(0.88))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.border, lineWidth: 0.7)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isLoadingTrailer)
                    }

                    // Кнопка «Смотреть / Продолжить»
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            scrollProxy.scrollTo(playerAnchorID, anchor: .center)
                        }
                        appState.startActiveTabPlayback()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                            Text(playButtonLabel(detail: detail, session: activeTab, hasProgress: hasSavedProgress))
                                .font(.system(size: 14, weight: .bold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10.5)
                        .foregroundStyle(.white)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    // Папки закладок (скрыты в офлайн-режиме; вместо них — кнопка «Открыть онлайн»)
                    if appState.isActiveTabOffline {
                        Button {
                            appState.switchActiveOfflineTabToOnline()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "wifi")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("Открыть онлайн")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9.5)
                            .foregroundStyle(.green)
                            .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.green.opacity(0.45), lineWidth: 0.75))
                            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else {
                        bookmarkActionControl(detail)
                        singleEpisodeDownloadButton(detail)
                    }

                    // Лайк / Дизлайк для рекомендательной системы
                    let _ = appState.titleReactionsVersion
                    let isLiked = appState.isTitleLiked(detail.item)
                    let isDisliked = appState.isTitleDisliked(detail.item)
                    HStack(spacing: 8) {
                        Button {
                            appState.toggleLikeForTitle(detail.item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Нравится")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(isLiked ? .green : palette.primaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8.5)
                            .background(
                                isLiked
                                    ? Color.green.opacity(0.18)
                                    : (palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isLiked ? Color.green.opacity(0.50) : palette.border, lineWidth: 0.75)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Нравится — учтём в персональных рекомендациях")

                        Button {
                            appState.toggleDislikeForTitle(detail.item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Не моё")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(isDisliked ? .red : palette.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8.5)
                            .background(
                                isDisliked
                                    ? Color.red.opacity(0.18)
                                    : (palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isDisliked ? Color.red.opacity(0.48) : palette.border, lineWidth: 0.75)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Не интересно — скроем из рекомендаций и понизим похожие")
                    }
                }
                .frame(width: 224)

                // Правая колонка: чистая таблица метаданных прямо на размытом фоне
                VStack(alignment: .leading, spacing: 11) {
                    // Рейтинги в виде аккуратных светлых/стеклянных пилюль (как на референсе)
                    if let ratings, !ratings.isEmpty {
                        HStack(alignment: .center, spacing: 14) {
                            Text("Рейтинги:")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 138, alignment: .leading)

                            HStack(spacing: 9) {
                                if let imdb = ratings.imdb {
                                    referenceRatingPill(
                                        name: "IMDb",
                                        score: imdb.formattedValue,
                                        votes: imdb.formattedVotes
                                    )
                                }
                                if let kp = ratings.kinopoisk {
                                    referenceRatingPill(
                                        name: "Кинопоиск",
                                        score: kp.formattedValue,
                                        votes: kp.formattedVotes
                                    )
                                }
                            }
                        }
                    }

                    // 10-звёздочный рейтинг сайта HDRezka
                    if let siteRating = detail.siteRating {
                        HStack(alignment: .center, spacing: 14) {
                            Text("Оценка сайта:")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 138, alignment: .leading)

                            siteRatingStarsBar(siteRating, titleId: detail.item.id)
                        }
                    }

                    // Входит в списки — аккуратный вертикальный список (как на референсе)
                    if !detail.rankedLists.isEmpty {
                        HStack(alignment: .top, spacing: 14) {
                            Text("Входит в списки:")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 138, alignment: .leading)

                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(detail.rankedLists) { badge in
                                    Text(badge.place.map { "\(badge.title) (\($0) место)" } ?? badge.title)
                                        .font(.system(size: 14.5, weight: .regular))
                                        .foregroundStyle(palette.primaryText)
                                }
                            }
                        }
                    }

                    if let release = detail.releaseDateText {
                        infoRow(label: "Дата выхода:", value: release)
                    } else if let year = detail.item.year {
                        infoRow(label: "Год выхода:", value: String(year))
                    }
                    if let country = detail.item.country, !country.isEmpty {
                        infoRow(label: "Страна:", value: country)
                    }
                    if let director = detail.director, !director.isEmpty {
                        infoRow(label: "Режиссёр:", value: director)
                    }

                    // Жанры в виде чистых белых/стеклянных пилюль (как на референсе)
                    if !detail.item.genres.isEmpty {
                        HStack(alignment: .center, spacing: 14) {
                            Text("Жанр:")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 138, alignment: .leading)

                            PassthroughHorizontalScrollView {
                                HStack(spacing: 8) {
                                    ForEach(detail.item.genres, id: \.self) { genre in
                                        Text(genre)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.primaryText)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(palette.isDark ? Color.white.opacity(0.11) : Color.white.opacity(0.84))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(palette.border, lineWidth: 0.6)
                                            )
                                    }
                                }
                            }
                        }
                    }

                    if let quality = detail.qualityBadge, !quality.isEmpty {
                        infoRow(label: "В качестве:", value: quality)
                    }
                    if let age = detail.ageRating, !age.isEmpty {
                        infoRow(label: "Возраст:", value: age)
                    }
                    if let duration = detail.durationText, !duration.isEmpty {
                        infoRow(label: "Время:", value: duration)
                    }
                    if !detail.collectionNames.isEmpty {
                        infoRow(label: "Из серии:", value: detail.collectionNames.prefix(5).joined(separator: ", "))
                    }
                    if let slogan = detail.slogan, !slogan.isEmpty {
                        infoRow(label: "Слоган:", value: slogan)
                    }
                    if !detail.cast.isEmpty {
                        infoRow(label: "В ролях актеры:", value: detail.cast.prefix(12).joined(separator: ", "))
                    }

                    if appState.isLoadingDetail && detail.item.genres.isEmpty && detail.cast.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                ShimmerSkeletonBar(width: 112, height: 28, cornerRadius: 14, isDark: palette.isDark)
                                ShimmerSkeletonBar(width: 124, height: 28, cornerRadius: 14, isDark: palette.isDark)
                            }
                            ForEach(0..<5, id: \.self) { idx in
                                HStack(spacing: 14) {
                                    ShimmerSkeletonBar(width: 108, height: 14, cornerRadius: 5, isDark: palette.isDark)
                                        .frame(width: 138, alignment: .leading)
                                    ShimmerSkeletonBar(
                                        width: [180, 240, 310, 150, 360][idx],
                                        height: 14,
                                        cornerRadius: 5,
                                        isDark: palette.isDark
                                    )
                                }
                            }
                        }
                        .padding(.top, 4)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func referenceRatingPill(name: String, score: String, votes: String?) -> some View {
        HStack(spacing: 5) {
            Text("\(name) :")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
            Text(score)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(palette.primaryText)
            if let votes, !votes.isEmpty {
                Text("(\(votes))")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.mutedText)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(palette.isDark ? Color.white.opacity(0.12) : Color.white.opacity(0.88))
        )
        .overlay(
            Capsule().strokeBorder(palette.border, lineWidth: 0.65)
        )
    }

    private func eyebrowText(for detail: MediaDetail) -> String {
        let kind: String = {
            switch detail.item.contentType {
            case .movie: return "ФИЛЬМ"
            case .series: return "СЕРИАЛ"
            case .cartoon: return detail.isSeriesPlayer ? "МУЛЬТСЕРИАЛ" : "МУЛЬТФИЛЬМ"
            case .anime: return detail.isSeriesPlayer ? "АНИМЕ-СЕРИАЛ" : "АНИМЕ"
            }
        }()
        if let year = detail.item.year {
            return "\(kind)  ·  \(year)"
        }
        return kind
    }

    private func playButtonLabel(detail: MediaDetail, session: TabSession?, hasProgress: Bool) -> String {
        if detail.isSeriesPlayer, let s = session {
            return hasProgress ? "Продолжить: С\(s.season) · Сер. \(s.episode)" : "Смотреть: С\(s.season) · Сер. \(s.episode)"
        }
        return hasProgress ? "Продолжить просмотр" : "Смотреть в плеере"
    }

    @ViewBuilder
    private func singleEpisodeDownloadButton(_ detail: MediaDetail) -> some View {
        let activeTab = tabManager.activeTab
        let s = detail.isSeriesPlayer ? (activeTab?.season ?? 1) : 1
        let e = detail.isSeriesPlayer ? (activeTab?.episode ?? 1) : 1
        let dubId = activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id ?? "111"
        let isDownloaded = downloadManager.isEpisodeDownloaded(titleId: detail.item.id, season: s, episode: e, dubbingId: dubId)
        let activeJob = downloadManager.activeJob(for: detail.item.id, season: s, episode: e, dubbingId: dubId)

        if let job = activeJob {
            Button {
                downloadManager.cancelJob(id: job.id)
            } label: {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(job.progress > 0 ? "Скачивание \(Int((job.progress * 100).rounded()))%" : "В очереди…")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .foregroundStyle(palette.accent)
                .background(palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.accent.opacity(0.45), lineWidth: 0.75))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Нажмите, чтобы отменить скачивание")
        } else if isDownloaded {
            Button {
                tabManager.showCatalogHome()
                appState.selectedSection = .downloads
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(detail.isSeriesPlayer ? "Скачано (S\(s)E\(e))" : "Скачано офлайн")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .foregroundStyle(.green)
                .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.green.opacity(0.45), lineWidth: 0.75))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Открыть раздел «Загрузки»")
        } else {
            Button {
                appState.downloadActiveEpisodeOrMovie()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(detail.isSeriesPlayer ? "Скачать серию (S\(s)E\(e))" : "Скачать фильм")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .foregroundStyle(palette.primaryText)
                .background(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(palette.border, lineWidth: 0.75))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Скачать выбранную серию/фильм для офлайн-просмотра (строго по 1 загрузке)")
        }
    }

    @ViewBuilder
    private func bookmarkActionControl(_ detail: MediaDetail) -> some View {
        let availableFolders = !detail.bookmarkFolders.isEmpty ? detail.bookmarkFolders : appState.bookmarkFolders
        if !availableFolders.isEmpty {
            Menu {
                ForEach(availableFolders) { folder in
                    let isChecked = detail.bookmarkedFolderIds.contains(folder.id)
                    Button {
                        appState.toggleActiveTitleInFolder(folder)
                    } label: {
                        if isChecked {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Text(folder.name)
                        }
                    }
                }
                Divider()
                Button {
                    newBookmarkFolderName = ""
                    showCreateBookmarkFolderAlert = true
                } label: {
                    Label("Новая папка…", systemImage: "folder.badge.plus")
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: detail.isBookmarked ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(detail.isBookmarked ? .orange : palette.primaryText)
                    Text(detail.isBookmarked ? "В закладках (\(max(1, detail.bookmarkedFolderIds.count)))" : "В закладки")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.75)
                )
            }
            .menuStyle(.borderlessButton)
        } else {
            Button {
                appState.toggleActiveBookmark()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: detail.isBookmarked ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(detail.isBookmarked ? .orange : palette.primaryText)
                    Text(detail.isBookmarked ? "В закладках" : "В закладки")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 10-звёздочный рейтинг сайта HDRezka (из `HDRezka_macOS`)

    private func siteRatingStarsBar(_ rating: SiteRatingInfo, titleId: String) -> some View {
        SiteRatingStarsBarView(
            rating: rating,
            myVote: appState.userVotedScoresByTitleId[titleId],
            isSubmitting: appState.isSubmittingRatingVote,
            palette: palette,
            onSelectVote: { score in
                pendingVoteScore = score
            }
        )
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(label)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
                .frame(width: 138, alignment: .leading)
            Text(value)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(palette.primaryText)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 2. Описание («Про что...») — прямо поверх плавно затухающего размытого фона

    private func descriptionBlock(_ detail: MediaDetail) -> some View {
        let isPlaceholderDesc = appState.isLoadingDetail && (
            detail.description.isEmpty || detail.description.hasPrefix("Загрузка информации")
        )
        return VStack(alignment: .leading, spacing: 10) {
            Text("Про что «\(detail.item.title)»:")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(palette.primaryText)

            if isPlaceholderDesc {
                VStack(alignment: .leading, spacing: 9) {
                    ShimmerSkeletonBar(width: nil, height: 14, cornerRadius: 5, isDark: palette.isDark)
                    ShimmerSkeletonBar(width: nil, height: 14, cornerRadius: 5, isDark: palette.isDark)
                    ShimmerSkeletonBar(width: 420, height: 14, cornerRadius: 5, isDark: palette.isDark)
                }
                .padding(.top, 2)
                .transition(.opacity)
            } else {
                Text(detail.description)
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(palette.primaryText.opacity(0.92))
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .transition(.opacity)
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 3. Выбор озвучки (+ «Не можешь выбрать озвучку?») и сезона (перед плеером)

    @ViewBuilder
    private func dubbingAndSeasonBlock(_ detail: MediaDetail) -> some View {
        if detail.dubbings.isEmpty && detail.seasons.isEmpty && appState.isLoadingDetail {
            VStack(alignment: .leading, spacing: 14) {
                ShimmerSkeletonBar(width: 210, height: 16, cornerRadius: 5, isDark: palette.isDark)
                HStack(spacing: 10) {
                    ShimmerSkeletonBar(width: 170, height: 38, cornerRadius: 10, isDark: palette.isDark)
                    ShimmerSkeletonBar(width: 150, height: 38, cornerRadius: 10, isDark: palette.isDark)
                    ShimmerSkeletonBar(width: 190, height: 38, cornerRadius: 10, isDark: palette.isDark)
                    ShimmerSkeletonBar(width: 140, height: 38, cornerRadius: 10, isDark: palette.isDark)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.05)
            .transition(.opacity)
        } else if !detail.dubbings.isEmpty || !detail.seasons.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                if !detail.dubbings.isEmpty {
                    let activeDubID = tabManager.activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Text("В переводе (выбор озвучки):")
                                .font(.system(size: 16.5, weight: .bold))
                                .foregroundStyle(palette.primaryText)

                            Spacer()

                            if let popularity = detail.dubPopularity, detail.dubbings.count > 1 {
                                Button {
                                    showDubPopularityPopover.toggle()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "chart.bar.fill")
                                            .font(.system(size: 12.5))
                                        Text("Не можешь выбрать озвучку?")
                                            .font(.system(size: 13.5, weight: .semibold))
                                    }
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(palette.selectedFill, in: Capsule())
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .popover(isPresented: $showDubPopularityPopover, arrowEdge: .bottom) {
                                    dubPopularityPopoverContent(
                                        popularity: popularity,
                                        dubbings: detail.dubbings,
                                        activeDubID: activeDubID
                                    )
                                }
                            }
                        }

                        // Детерминированная сетка озвучек вместо LazyVGrid внутри List (0 пересчётов высот NSTableView при скролле)
                        let dubCols = max(2, min(5, Int((max(360, measuredColumnWidth - 44) + 10) / 215)))
                        let dubRows = stride(from: 0, to: detail.dubbings.count, by: dubCols).map { start in
                            Array(detail.dubbings[start..<min(start + dubCols, detail.dubbings.count)])
                        }
                        VStack(spacing: 10) {
                            ForEach(Array(dubRows.enumerated()), id: \.offset) { _, rowDubs in
                                HStack(spacing: 10) {
                                    ForEach(rowDubs) { dub in
                                        DubbingSelectCardButton(
                                            dub: dub,
                                            isSelected: dub.id == activeDubID,
                                            palette: palette,
                                            onSelect: { appState.switchDubbing(dub) }
                                        )
                                    }
                                    if rowDubs.count < dubCols {
                                        ForEach(0..<(dubCols - rowDubs.count), id: \.self) { _ in
                                            Color.clear.frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if !detail.seasons.isEmpty {
                    let activeSeasonNum = tabManager.activeTab?.season ?? detail.seasons.first?.number ?? 1
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Выберите сезон:")
                            .font(.system(size: 16.5, weight: .bold))
                            .foregroundStyle(palette.primaryText)

                        HorizontalArrowCarousel(arrowVerticalOffset: 0) {
                            HStack(spacing: 8) {
                                ForEach(detail.seasons) { season in
                                    SeasonSelectCardButton(
                                        seasonNumber: season.number,
                                        isSelected: season.number == activeSeasonNum,
                                        palette: palette,
                                        onSelect: { appState.selectEpisode(season: season.number, episode: 1) }
                                    )
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.05)
        }
    }

    private func dubPopularityPopoverContent(
        popularity: DubPopularityInfo,
        dubbings: [DubbingTrack],
        activeDubID: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(popularity.title)
                .font(.system(size: 16, weight: .bold))

            VStack(spacing: 6) {
                ForEach(popularity.entries) { entry in
                    let matched = dubbings.first(where: { $0.name.caseInsensitiveCompare(entry.name) == .orderedSame })
                        ?? dubbings.first(where: { $0.name.localizedCaseInsensitiveContains(entry.name) || entry.name.localizedCaseInsensitiveContains($0.name) })
                    let isCurrent = matched?.id != nil && matched?.id == activeDubID

                    Button {
                        if let matched {
                            showDubPopularityPopover = false
                            appState.switchDubbing(matched)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(entry.name)
                                .font(.system(size: 13.5, weight: isCurrent ? .bold : .medium))
                                .lineLimit(1)
                            if isCurrent {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.cyan)
                            } else if matched?.isPremium == true {
                                Image(systemName: "crown.fill")
                                    .foregroundStyle(.orange)
                            }
                            Spacer(minLength: 10)
                            Text(String(format: "%.1f%%", entry.percent))
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(alignment: .leading) {
                            GeometryReader { geo in
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.cyan.opacity(0.24))
                                    .frame(width: geo.size.width * min(max(entry.percent, 0), 100) / 100.0)
                            }
                        }
                        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(matched == nil)
                }
            }

            if !popularity.note.isEmpty {
                Text(popularity.note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    // MARK: - 4. Блок плеера libmpv + диагностика `loading failed`

    private func playerBlock(_ detail: MediaDetail) -> some View {
        let playerW = max(320, measuredColumnWidth)
        let playerH = (playerW * 9.0 / 16.0).rounded()

        return ZStack {
            Color.black

            if appState.isPiPMode {
                ZStack {
                    if let posterURL = detail.item.posterURL {
                        PreblurredBackdropView(url: posterURL)
                            .opacity(0.35)
                    }
                    VStack(spacing: 14) {
                        Image(systemName: "pip.fill")
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundStyle(.cyan)
                        Text("Видео воспроизводится в режиме «Картинка в картинке»")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                        Button {
                            appState.setPiPMode(false)
                        } label: {
                            Label("Вернуть видео в окно", systemImage: "pip.exit")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.16), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(24)
                }
            } else if appState.isPlayerFullscreen {
                Color.black
            } else {
                // Монтируем нативный OpenGL-слой `MPVMetalHostView` ТОЛЬКО когда пользователь реально запустил видео:
                // до нажатия «Смотреть» на странице нет тяжёлого CAOpenGLLayer и 0 фоновой буферизации!
                if appState.player.currentStreamURL != nil || appState.isStartingPlayback {
                    MPVMetalHostView(
                        engine: appState.player,
                        holdThresholdMs: appState.config.player.holdThresholdMilliseconds,
                        holdSpeedMultiplier: appState.config.player.holdToSpeedMultiplier,
                        seekStepSeconds: appState.config.player.seekStepSeconds,
                        onSingleClick: {
                            registerPointerActivity()
                            if appState.player.currentStreamURL == nil {
                                appState.startActiveTabPlayback()
                            } else {
                                appState.player.togglePlayPause()
                            }
                        },
                        onDoubleClick: {
                            appState.togglePlayerFullscreen()
                        },
                        onPointerActivity: {
                            registerPointerActivity()
                        },
                        onEscapeKey: {
                            appState.exitPlayerFullscreen()
                        },
                        onToggleFullscreenKey: {
                            appState.togglePlayerFullscreen()
                        },
                        onPreviousEpisodeKey: {
                            appState.selectPreviousEpisode()
                        },
                        onNextEpisodeKey: {
                            appState.selectNextEpisode()
                        }
                    )
                } else {
                    Color.black
                        .contentShape(Rectangle())
                        .onTapGesture {
                            registerPointerActivity()
                            appState.startActiveTabPlayback()
                        }
                }

                UnwatchedVideoPreviewOverlay(posterURL: detail.item.posterURL)

                PlayerDiagnosticsOverlayView()

                PlayerOverlayView(
                    detail: detail,
                    isHUDVisible: isHUDVisible,
                    showStatsOverlay: $showStatsOverlay,
                    isPiPMode: Binding(
                        get: { appState.isPiPMode },
                        set: { appState.setPiPMode($0) }
                    ),
                    onInteraction: { registerPointerActivity() }
                )
            }
        }
        .frame(width: playerW, height: playerH)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .onAppear { registerPointerActivity() }
    }

    private func streamDiagnosticCard(_ diagnosis: StreamFailureDiagnosis) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundStyle(.orange)

            Text(diagnosis.title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(diagnosis.reasonDetail)
                .font(.system(size: 13.5))
                .foregroundStyle(.white.opacity(0.80))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            HStack(spacing: 10) {
                if let code = diagnosis.httpStatusCode {
                    diagnosticChip("HTTP \(code)")
                }
                diagnosticChip("Зеркало: \(diagnosis.mirrorHost)")
                diagnosticChip(diagnosis.hasSessionCookies ? "Cookies: есть" : "Cookies: отсутствуют")
            }

            HStack(spacing: 12) {
                Button("Переоткрыть сессию в окне входа") {
                    appState.presentWebAuth(forAntiBot: !diagnosis.hasSessionCookies)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button("Повторить загрузку") {
                    appState.retryActiveStream()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.16, forceDarkCinema: true)
    }

    private func diagnosticChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.12), in: Capsule())
    }

    // MARK: - 5. Сетка серий + График выхода серий

    private func episodesAndScheduleBlock(_ detail: MediaDetail, scrollProxy: ScrollViewProxy) -> some View {
        let activeSeasonNum = tabManager.activeTab?.season ?? detail.seasons.first?.number ?? 1
        let activeEpisodeNum = tabManager.activeTab?.episode ?? 1
        let activeSeason = detail.seasons.first(where: { $0.number == activeSeasonNum }) ?? detail.seasons.first
        let scheduleSeasons = Array(Set(detail.releasedEpisodes.map(\.season))).sorted(by: >)
        let selectedScheduleSeason = scheduleSeasonFilter.flatMap { s in scheduleSeasons.contains(s) ? s : nil }

        let filteredSchedule: [ReleasedEpisodeRow] = {
            if let s = selectedScheduleSeason {
                return detail.releasedEpisodes.filter { $0.season == s }
            }
            return detail.releasedEpisodes
        }()

        return VStack(alignment: .leading, spacing: 22) {
            if let activeSeason {
                let activeDubId = tabManager.activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id ?? "111"
                let remainingForTitle = downloadManager.remainingEpisodesCount(for: detail.item.id)
                let downloadedInSeasonCount = activeSeason.episodes.filter {
                    downloadManager.isEpisodeDownloaded(titleId: detail.item.id, season: $0.season, episode: $0.episode, dubbingId: activeDubId)
                }.count
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text("Серии (\(activeSeason.number) сезон)")
                            .font(.system(size: 18.5, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                        if downloadedInSeasonCount > 0 {
                            Label("Скачано: \(downloadedInSeasonCount) из \(activeSeason.episodes.count)", systemImage: "internaldrive.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        Text("Всего серий: \(activeSeason.episodes.count)")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondaryText)

                        if !appState.isActiveTabOffline {
                            let seasonEpisodes = activeSeason.episodes
                            let downloadedInSeasonCount = seasonEpisodes.filter { ep in
                                downloadManager.isEpisodeDownloaded(
                                    titleId: detail.item.id,
                                    season: ep.season,
                                    episode: ep.episode,
                                    dubbingId: activeDubId
                                )
                            }.count
                            let isEntireSeasonDownloaded = !seasonEpisodes.isEmpty && downloadedInSeasonCount == seasonEpisodes.count
                            let remainingToDownloadInSeason = max(0, seasonEpisodes.count - downloadedInSeasonCount)

                            if remainingForTitle > 0 {
                                Button {
                                    tabManager.showCatalogHome()
                                    appState.selectedSection = .downloads
                                } label: {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.mini)
                                        Text("В очереди: \(remainingForTitle)")
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5.5)
                                    .background(palette.accent.opacity(0.14), in: Capsule())
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            } else if isEntireSeasonDownloaded {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("Сезон скачан")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(.green)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5.5)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.green.opacity(0.35), lineWidth: 0.7))
                                .help("Все \(seasonEpisodes.count) серий \(activeSeason.number)-го сезона уже сохранены на диске")
                            } else {
                                Button {
                                    appState.downloadSeason(detail: detail, season: activeSeason)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.system(size: 12.5, weight: .semibold))
                                        Text(downloadedInSeasonCount > 0 ? "Докачать сезон (\(remainingToDownloadInSeason))" : "Скачать сезон")
                                            .font(.system(size: 12.5, weight: .semibold))
                                    }
                                    .foregroundStyle(palette.primaryText)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5.5)
                                    .background(palette.subtleFill, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("Последовательно скачать все серии \(activeSeason.number)-го сезона (по 1 за раз с паузой)")
                            }
                        }
                    }

                    // Детерминированная сетка серий вместо LazyVGrid внутри List:
                    // вся карточка серии кликабельна на 100% площади (включая отступы и углы!), и 0 фризов пересчёта высот NSTableView.
                    let epCols = max(3, min(7, Int((max(360, measuredColumnWidth - 44) + 10) / 168)))
                    let epRows = stride(from: 0, to: activeSeason.episodes.count, by: epCols).map { start in
                        Array(activeSeason.episodes[start..<min(start + epCols, activeSeason.episodes.count)])
                    }
                    VStack(spacing: 10) {
                        ForEach(Array(epRows.enumerated()), id: \.offset) { _, rowEps in
                            HStack(spacing: 10) {
                                ForEach(rowEps) { ep in
                                    let isCurrent = ep.season == activeSeasonNum && ep.episode == activeEpisodeNum
                                    let isWatched = appState.isEpisodeWatched(titleId: detail.item.id, season: ep.season, episode: ep.episode)
                                    let isDownloaded = downloadManager.isEpisodeDownloaded(titleId: detail.item.id, season: ep.season, episode: ep.episode, dubbingId: activeDubId)
                                    let epJob = downloadManager.activeJob(for: detail.item.id, season: ep.season, episode: ep.episode, dubbingId: activeDubId)

                                    EpisodeGridCardButton(
                                        episode: ep,
                                        isCurrent: isCurrent,
                                        isWatched: isWatched,
                                        isDownloaded: isDownloaded,
                                        isOfflineTab: appState.isActiveTabOffline,
                                        activeJob: epJob,
                                        palette: palette,
                                        onSelect: {
                                            appState.selectEpisode(season: ep.season, episode: ep.episode)
                                            withAnimation(.easeInOut(duration: 0.25)) {
                                                scrollProxy.scrollTo(playerAnchorID, anchor: .center)
                                            }
                                        },
                                        onToggleWatched: {
                                            appState.toggleEpisodeWatched(titleId: detail.item.id, season: ep.season, episode: ep.episode)
                                        },
                                        onCancelJob: { jobId in
                                            downloadManager.cancelJob(id: jobId)
                                        },
                                        onRequestDeleteDownloaded: {
                                            if let record = downloadManager.offlineRecord(for: detail.item.id)?
                                                .findDownloadedEpisode(season: ep.season, episode: ep.episode, dubbingId: activeDubId) {
                                                pendingDeleteEpisode = record
                                            }
                                        },
                                        onDownloadSingle: {
                                            appState.downloadSingleEpisode(detail: detail, season: ep.season, episode: ep.episode, episodeTitle: ep.title)
                                        }
                                    )
                                }
                                if rowEps.count < epCols {
                                    ForEach(0..<(epCols - rowEps.count), id: \.self) { _ in
                                        Color.clear.frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if !detail.releasedEpisodes.isEmpty {
                Divider().overlay(palette.divider)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text("График выхода серий")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.primaryText)

                        if scheduleSeasons.count > 1 {
                            PassthroughHorizontalScrollView {
                                HStack(spacing: 6) {
                                    scheduleFilterChip(title: "Все", isSelected: selectedScheduleSeason == nil) {
                                        scheduleSeasonFilter = nil
                                    }
                                    ForEach(scheduleSeasons, id: \.self) { sNum in
                                        scheduleFilterChip(title: "\(sNum) сезон", isSelected: selectedScheduleSeason == sNum) {
                                            scheduleSeasonFilter = sNum
                                        }
                                    }
                                }
                            }
                        }

                        Spacer()

                        if filteredSchedule.count > 10 {
                            Button {
                                showAllScheduleRows.toggle()
                            } label: {
                                Text(showAllScheduleRows ? "Свернуть" : "Показать все (\(filteredSchedule.count))")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(palette.subtleFill, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    let visibleRows = showAllScheduleRows
                        ? filteredSchedule
                        : Array(filteredSchedule.prefix(10))

                    VStack(spacing: 6) {
                        ForEach(visibleRows) { row in
                            let watched = appState.isEpisodeWatched(titleId: detail.item.id, season: row.season, episode: row.episode) || row.isWatchedOnServer
                            let isPlayingRow = row.season == activeSeasonNum && row.episode == activeEpisodeNum

                            HStack(spacing: 12) {
                                // Вся строка графика (кроме кнопки «Отметить») кликабельна для запуска серии
                                Button {
                                    guard row.isReleased else { return }
                                    appState.selectEpisode(season: row.season, episode: row.episode)
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        scrollProxy.scrollTo(playerAnchorID, anchor: .center)
                                    }
                                } label: {
                                    HStack(spacing: 14) {
                                        Text("\(row.season) сезон \(row.episode) серия")
                                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                            .foregroundStyle(isPlayingRow ? palette.accent : palette.secondaryText)
                                            .frame(width: 142, alignment: .leading)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(row.title)
                                                .font(.system(size: 14.5, weight: .medium))
                                                .foregroundStyle(palette.primaryText)
                                                .lineLimit(1)
                                            if let orig = row.originalTitle {
                                                Text(orig)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(palette.mutedText)
                                                    .lineLimit(1)
                                            }
                                        }

                                        Spacer(minLength: 10)

                                        if !row.releaseDateText.isEmpty {
                                            Text(row.releaseDateText)
                                                .font(.system(size: 13))
                                                .foregroundStyle(palette.secondaryText)
                                        }

                                        if downloadManager.isEpisodeDownloaded(titleId: detail.item.id, season: row.season, episode: row.episode) {
                                            Label("Скачано", systemImage: "internaldrive.fill")
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(.green)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(Color.green.opacity(0.14), in: Capsule())
                                        }

                                        Label(row.isReleased ? "Вышла" : "Ожидается",
                                              systemImage: row.isReleased ? "checkmark.circle.fill" : "clock")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(row.isReleased ? .green : .orange)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background((row.isReleased ? Color.green : Color.orange).opacity(0.13), in: Capsule())
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!row.isReleased)

                                Button {
                                    appState.toggleScheduleRowWatched(row, titleId: detail.item.id)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: watched ? "eye.fill" : "eye.slash")
                                        Text(watched ? "Просмотрено" : "Отметить")
                                    }
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(watched ? .green : palette.secondaryText)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(palette.subtleFill, in: Capsule())
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isPlayingRow ? palette.selectedFill : palette.subtleFill)
                            )
                        }
                    }
                }
            }
        }
        .padding(22)
        .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.05)
    }

    private func scheduleFilterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? .white : palette.primaryText)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Capsule().fill(isSelected ? palette.accent : palette.subtleFill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 6. Все части франшизы (из `HDRezka_macOS`)

    private func franchiseBlock(_ franchise: FranchiseInfo) -> some View {
        let collapsedLimit = 6
        let isCollapsible = franchise.parts.count > collapsedLimit
        let visibleParts = (isCollapsible && !showAllFranchiseParts)
            ? Array(franchise.parts.prefix(collapsedLimit))
            : franchise.parts

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(franchise.title, systemImage: "film.stack")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if isCollapsible {
                    Button {
                        showAllFranchiseParts.toggle()
                    } label: {
                        Text(showAllFranchiseParts ? "Свернуть" : "Показать все (\(franchise.parts.count))")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.subtleFill, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 6) {
                ForEach(visibleParts) { part in
                    let partItem: MediaItem? = part.pageURL.map { url in
                        MediaItem(
                            id: url.lastPathComponent.prefix(while: \.isNumber).isEmpty
                                ? part.id
                                : String(url.lastPathComponent.prefix(while: \.isNumber)),
                            title: part.title,
                            year: Int(part.year.filter(\.isNumber)),
                            contentType: ContentType.from(urlPath: url.path),
                            pageURL: url
                        )
                    }

                    HStack(spacing: 12) {
                        // Вся строка части франшизы кликабельна на всю ширину
                        Button {
                            if let partItem {
                                appState.openInTab(partItem, activate: true)
                            }
                        } label: {
                            HStack(spacing: 14) {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(part.isCurrent ? palette.accent : Color.clear)
                                        .frame(width: 7, height: 7)
                                    Text("Часть \(part.number)")
                                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .frame(width: 96, alignment: .leading)

                                Text(part.title)
                                    .font(.system(size: 14.5, weight: part.isCurrent ? .bold : .medium))
                                    .foregroundStyle(part.isCurrent ? palette.accent : palette.primaryText)
                                    .lineLimit(1)

                                Spacer(minLength: 10)

                                if !part.year.isEmpty {
                                    Text(part.year)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(palette.secondaryText)
                                }

                                if let rating = part.rating {
                                    HStack(spacing: 4) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.orange)
                                        Text(rating)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(palette.primaryText)
                                    }
                                    .frame(width: 68, alignment: .trailing)
                                }

                                if part.isCurrent {
                                    Text("Сейчас")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(palette.selectedFill, in: Capsule())
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.mutedText)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(part.isCurrent || partItem == nil)

                        if !part.isCurrent, let partItem {
                            Button {
                                appState.openInTab(partItem, activate: false)
                            } label: {
                                Image(systemName: "plus.rectangle.on.rectangle")
                                    .font(.system(size: 12.5))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Открыть часть франшизы в фоновой вкладке")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(part.isCurrent ? palette.selectedFill : palette.subtleFill)
                    )
                    .contextMenu {
                        if let partItem {
                            Button("Открыть") {
                                appState.openInTab(partItem, activate: true)
                            }
                            Button("Открыть в фоновой вкладке") {
                                appState.openInTab(partItem, activate: false)
                            }
                        }
                    }
                }
            }
        }
        .padding(22)
        .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.05)
    }

    // MARK: - 7. Рекомендации (IMDb «More like this» -> открытие на HDRezka) и 8. Отзывы

    private func recommendationsBlock(_ detail: MediaDetail) -> some View {
        let showingExternal = !appState.imdbRecommendations.isEmpty

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Смотрите также")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                if showingExternal {
                    Text(appState.activeRecommendationBadge)
                        .font(.system(size: 11.5, weight: .black, design: .rounded))
                        .foregroundStyle(appState.activeRecommendationBadge == "IMDb" ? .black : .white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            appState.activeRecommendationBadge == "IMDb"
                                ? Color(red: 0.96, green: 0.77, blue: 0.10)
                                : Color(red: 0.15, green: 0.58, blue: 0.95),
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                } else if appState.isLoadingIMDbRecommendations {
                    ProgressView().controlSize(.small)
                }

                if appState.imdbVerificationURL != nil && (!showingExternal || appState.activeRecommendationBadge != "IMDb") {
                    Button {
                        appState.presentIMDbVerification()
                    } label: {
                        Label("Подключить IMDb", systemImage: "shield.lefthalf.filled")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(red: 0.96, green: 0.77, blue: 0.10), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("IMDb запросил проверку AWS WAF — пройдите её один раз во встроенном окне")
                }

                Spacer()
            }

            if showingExternal {
                HorizontalArrowCarousel(arrowVerticalOffset: -26) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(appState.imdbRecommendations) { rec in
                            imdbRecommendationCard(rec)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                }
            } else if appState.imdbVerificationURL != nil {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 18))
                        .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.10))
                    Text("Пройдите одноразовую проверку IMDb во встроенном окне, чтобы загружать рекомендации «More like this».")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                }
                .padding(.vertical, 6)
            }
        }
        .padding(22)
        .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.05)
    }

    private func imdbRecommendationCard(_ rec: IMDbRecommendation) -> some View {
        let isResolving = appState.resolvingIMDbRecommendationId == rec.id
        return VStack(alignment: .leading, spacing: 9) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    ZStack(alignment: .topLeading) {
                        CachedPosterView(url: rec.posterURL, title: rec.title, cornerRadius: 13)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        LinearGradient(
                            colors: [Color.clear, Color.black.opacity(0.55)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                        .allowsHitTesting(false)

                        HStack {
                            if let score = rec.rating {
                                HStack(spacing: 4) {
                                    Text("IMDb")
                                        .font(.system(size: 10.5, weight: .black))
                                        .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.10))
                                    Text(String(format: "%.1f", score))
                                        .font(.system(size: 12, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.75), in: Capsule())
                            }
                            Spacer()
                            if isResolving {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(5)
                                    .background(Color.black.opacity(0.65), in: Circle())
                            }
                        }
                        .padding(9)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(rec.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let year = rec.year {
                    Text(String(year))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .frame(width: 162, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                appState.openIMDbRecommendation(rec, activate: false)
            } else {
                appState.openIMDbRecommendation(rec, activate: true)
            }
        }
        .contextMenu {
            Button("Найти и открыть на HDRezka") {
                appState.openIMDbRecommendation(rec, activate: true)
            }
            Button("Открыть на HDRezka в фоновой вкладке (⌘+Клик)") {
                appState.openIMDbRecommendation(rec, activate: false)
            }
        }
    }

    private func reviewsHeaderRow(_ detail: MediaDetail) -> some View {
        let totalLabel = max(detail.commentsTotalCount, detail.reviews.count)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(totalLabel > 0 ? "Отзывы зрителей (\(totalLabel))" : "Отзывы зрителей")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if appState.isLoadingCommentsInitial {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Загрузка отзывов…")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }

            if detail.reviews.isEmpty && !appState.isLoadingCommentsInitial {
                HStack(spacing: 10) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 16))
                        .foregroundStyle(palette.mutedText)
                    Text("Комментариев к этому тайтлу пока нет или зеркало ограничило выдачу.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Button {
                        appState.loadInitialReviewsIfNeeded(for: detail)
                    } label: {
                        Text("Обновить")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(palette.subtleFill, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(palette.isDark ? Color(red: 0.095, green: 0.105, blue: 0.135) : Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(palette.border, lineWidth: 0.75)
                )
            }
        }
    }

    private var reviewsLoadMoreRow: some View {
        HStack {
            Spacer()
            Button {
                appState.loadMoreReviewsForActiveTitle()
            } label: {
                HStack(spacing: 8) {
                    if appState.isLoadingMoreComments {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "bubble.left.and.bubble.right")
                    }
                    Text(appState.isLoadingMoreComments ? "Загрузка отзывов…" : "Загрузить ещё отзывы")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(palette.subtleFill, in: Capsule())
                .overlay(Capsule().stroke(palette.border, lineWidth: 0.75))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(appState.isLoadingMoreComments)
            Spacer()
        }
    }

    private func registerPointerActivity() {
        let now = CFAbsoluteTimeGetCurrent()
        if !isHUDVisible {
            isHUDVisible = true
        }
        guard now - lastPointerActivityAt >= 0.35 || hideHUDTask == nil else { return }
        lastPointerActivityAt = now
        hideHUDTask?.cancel()
        hideHUDTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            if appState.player.isPlaying {
                isHUDVisible = false
            }
        }
    }
}

/// Подложка плеера без чёрного экрана:
/// 1) Во время переключения вкладок (`isAwaitingNewVideoFrame`) мгновенно показывает точный последний кадр
///    этой вкладки (из `tabFrameSnapshots`) или размытый постер, пока `libmpv` подхватывает поток.
/// 2) Для ещё не просмотренной серии (`00:00` до первого запуска) показывает мягко размытый постер тайтла.
private struct UnwatchedVideoPreviewOverlay: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var downloadManager: DownloadManager
    let posterURL: URL?

    @LocalState private var hasStartedForCurrentStream = false

    private var savedTabSnapshot: NSImage? {
        guard let activeID = tabManager.activeTabID else { return nil }
        return appState.tabFrameSnapshots[activeID]
    }

    private var showSnapshotDuringLoad: Bool {
        player.isAwaitingNewVideoFrame
            && !player.isPlaying
            && appState.streamDiagnosis == nil
            && player.lastStreamError == nil
            && player.isLibMPVAvailable
    }

    private var showPosterForUnwatched: Bool {
        !hasStartedForCurrentStream
            && !player.isPlaying
            && player.currentTime < 0.5
            && appState.streamDiagnosis == nil
            && player.lastStreamError == nil
            && player.isLibMPVAvailable
    }

    var body: some View {
        Group {
            if showSnapshotDuringLoad, let snapshot = savedTabSnapshot, player.currentTime >= 0.5 {
                Image(nsImage: snapshot)
                    .resizable()
                    .scaledToFill()
                    .allowsHitTesting(false)
            } else if showSnapshotDuringLoad || showPosterForUnwatched {
                ZStack {
                    Color.black
                    if let posterURL {
                        PreblurredBackdropView(url: posterURL)
                            .saturation(1.25)
                            .opacity(0.62)
                    }
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.32),
                            Color.black.opacity(0.22),
                            Color.black.opacity(0.56)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    if appState.isStartingPlayback && player.currentStreamURL == nil {
                        ProgressView()
                            .controlSize(.regular)
                            .tint(.white.opacity(0.85))
                            .offset(y: -52)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: player.currentStreamURL) { _, _ in
            hasStartedForCurrentStream = false
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing {
                hasStartedForCurrentStream = true
            }
        }
        .onChange(of: player.currentTime) { _, time in
            if time >= 0.5 {
                hasStartedForCurrentStream = true
            }
        }
    }
}

/// Изолированный мини-индикатор прогресса текущей серии (подписывается на `MPVEngine` точечно,
/// чтобы не перерисовывать всю 1600-строчную страницу тайтла при каждом тике `currentTime`).
private struct ActiveEpisodeProgressBar: View {
    @EnvironmentObject private var player: MPVEngine

    var body: some View {
        if player.duration > 0 {
            GeometryReader { geo in
                Capsule()
                    .fill(Color.white.opacity(0.25))
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(4, geo.size.width * min(max(player.currentTime / player.duration, 0), 1)))
                    }
            }
            .frame(height: 3.5)
        }
    }
}

/// Изолированный оверлей ошибок `libmpv` и диагностики потока, чтобы основная страница тайтла не зависела от `MPVEngine`.
private struct PlayerDiagnosticsOverlayView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine

    var body: some View {
        if !player.isLibMPVAvailable {
            VStack(spacing: 12) {
                Image(systemName: "play.slash.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.orange)
                Text("Движок libmpv не установлен")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                Text("Установите mpv через Homebrew (`brew install mpv`) и перезапустите приложение для аппаратного декодирования VideoToolbox.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            .padding(24)
            .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.14, forceDarkCinema: true)
        } else if let diagnosis = appState.streamDiagnosis {
            diagnosticCard(diagnosis)
        } else if let streamErr = player.lastStreamError {
            diagnosticCard(StreamFailureDiagnosis(
                title: streamErr,
                reasonDetail: "Зеркало: \(appState.config.mirror.currentScope.mirrorHost) · Проверьте актуальность сессии во встроенном окне.",
                httpStatusCode: nil,
                hasSessionCookies: appState.hasMirrorSessionCookies,
                mirrorHost: appState.config.mirror.currentScope.mirrorHost
            ))
        }
    }

    private func diagnosticCard(_ diagnosis: StreamFailureDiagnosis) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundStyle(.orange)

            Text(diagnosis.title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(diagnosis.reasonDetail)
                .font(.system(size: 13.5))
                .foregroundStyle(.white.opacity(0.80))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            HStack(spacing: 10) {
                if let code = diagnosis.httpStatusCode {
                    diagnosticChip("HTTP \(code)")
                }
                diagnosticChip("Зеркало: \(diagnosis.mirrorHost)")
                diagnosticChip(diagnosis.hasSessionCookies ? "Cookies: есть" : "Cookies: отсутствуют")
            }

            HStack(spacing: 12) {
                Button("Переоткрыть сессию в окне входа") {
                    appState.presentWebAuth(forAntiBot: !diagnosis.hasSessionCookies)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button("Повторить загрузку") {
                    appState.retryActiveStream()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.16, forceDarkCinema: true)
    }

    private func diagnosticChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.12), in: Capsule())
    }
}

/// Лёгкий скелетон с плавным переливом — монтируется только на время загрузки страницы тайтла
/// и полностью исчезает (0% нагрузки) после получения данных.
private struct ShimmerSkeletonBar: View {
    let width: CGFloat?
    let height: CGFloat
    let cornerRadius: CGFloat
    let isDark: Bool

    @LocalState private var phase: CGFloat = -1.2

    var body: some View {
        let baseColor = isDark ? Color.white.opacity(0.085) : Color.black.opacity(0.075)
        let highlightColor = isDark ? Color.white.opacity(0.20) : Color.white.opacity(0.65)

        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(baseColor)
            .frame(maxWidth: width == nil ? .infinity : width, minHeight: height, maxHeight: height)
            .overlay {
                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    LinearGradient(
                        colors: [.clear, highlightColor, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: w * 0.55)
                    .offset(x: phase * w)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .onAppear {
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    phase = 1.4
                }
            }
    }
}

/// Изолированная шкала 10-звёздочного рейтинга: наведение мыши на звёзды перерисовывает
/// только эту компактную полоску, а не всю страницу тайтла.
private struct SiteRatingStarsBarView: View {
    let rating: SiteRatingInfo
    let myVote: Int?
    let isSubmitting: Bool
    let palette: ThemePalette
    let onSelectVote: (Int) -> Void

    @LocalState private var hoveredStarScore: Int?

    var body: some View {
        let canVote = rating.canVote && myVote == nil && !isSubmitting
        let displayFill = Double(hoveredStarScore ?? 0) > 0
            ? Double(hoveredStarScore!) / 10.0
            : min(max(rating.value / 10.0, 0), 1)

        HStack(spacing: 12) {
            let starRow = HStack(spacing: 3) {
                ForEach(1...10, id: \.self) { _ in
                    Image(systemName: "star.fill")
                        .font(.system(size: 15.5))
                }
            }

            starRow
                .foregroundStyle(palette.mutedText.opacity(0.35))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle()
                            .fill(hoveredStarScore != nil ? palette.accent : Color.orange)
                            .frame(width: geo.size.width * displayFill)
                    }
                    .mask(starRow)
                    .allowsHitTesting(false)
                }
                .overlay {
                    if canVote {
                        HStack(spacing: 0) {
                            ForEach(1...10, id: \.self) { score in
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onHover { inside in
                                        if inside {
                                            hoveredStarScore = score
                                        } else if hoveredStarScore == score {
                                            hoveredStarScore = nil
                                        }
                                    }
                                    .onTapGesture {
                                        onSelectVote(score)
                                    }
                                    .help("Оценить на \(score) из 10")
                            }
                        }
                    }
                }

            Text(String(format: "%.2f", rating.value))
                .font(.system(size: 14.5, weight: .bold, design: .rounded))
                .foregroundStyle(palette.primaryText)

            if rating.votes > 0 {
                Text("(\(rating.votes) гол.)")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
            }

            if isSubmitting {
                ProgressView().controlSize(.mini)
            } else if let hovered = hoveredStarScore, canVote {
                Text("Оценить на \(hovered)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
            } else if let myVote {
                Label("Ваша оценка: \(myVote)", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)
            }
        }
    }
}

/// Лёгкая изолированная карточка комментария без `@EnvironmentObject` и без общего клиппинга секции,
/// чтобы прокрутка длинной ленты отзывов оставалась плавной (120 Гц).
private struct ReviewRowView: View, Equatable {
    let review: TitleReview
    let contentWidth: CGFloat
    let palette: ThemePalette
    let onToggleLike: () -> Void

    @LocalState private var revealedIndices: Set<Int> = []

    static func == (lhs: ReviewRowView, rhs: ReviewRowView) -> Bool {
        lhs.review.id == rhs.review.id
            && lhs.review.likesCount == rhs.review.likesCount
            && lhs.review.isLiked == rhs.review.isLiked
            && lhs.contentWidth == rhs.contentWidth
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        let indent = CGFloat(min(review.depth, 4)) * 24
        let cardWidth = max(240, contentWidth - indent)
        let cardFill = palette.isDark
            ? Color(red: 0.095, green: 0.105, blue: 0.135)
            : Color.white

        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: review.depth > 0 ? "arrowshape.turn.up.right.circle.fill" : "person.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(palette.accent)
                Text(review.author)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                if !review.dateText.isEmpty {
                    Text("· \(review.dateText)")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.mutedText)
                }
                Spacer()

                Button(action: onToggleLike) {
                    HStack(spacing: 5) {
                        Image(systemName: review.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        if review.likesCount > 0 {
                            Text("\(review.likesCount)")
                        }
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(review.isLiked ? palette.accent : palette.secondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(palette.subtleFill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            if !review.hasSpoiler && review.parts.count == 1, let onlyText = review.parts.first?.text {
                Text(onlyText)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.primaryText.opacity(0.92))
                    .lineSpacing(4.5)
                    .multilineTextAlignment(.leading)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(review.parts.enumerated()), id: \.offset) { idx, part in
                        if part.isSpoiler && !revealedIndices.contains(idx) {
                            Button {
                                revealedIndices.insert(idx)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "eye.slash.fill")
                                    Text("Скрытый спойлер — нажмите, чтобы показать")
                                        .font(.system(size: 13.5, weight: .semibold))
                                }
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(part.text)
                                .font(.system(size: 14.5))
                                .foregroundStyle(palette.primaryText.opacity(0.92))
                                .lineSpacing(4.5)
                                .multilineTextAlignment(.leading)
                                .padding(part.isSpoiler ? 10 : 0)
                                .background(
                                    part.isSpoiler ? Color.orange.opacity(0.08) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                        }
                    }
                }
            }
        }
        .padding(15)
        .frame(width: cardWidth, alignment: .leading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.leading, indent)
    }
}

// MARK: - Полноплощадные карточки озвучки, сезона и серии (кликаются по всей карточке + мягкий hover)

private struct DubbingSelectCardButton: View {
    let dub: DubbingTrack
    let isSelected: Bool
    let palette: ThemePalette
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 7) {
                Image(systemName: dub.isPremium ? "crown.fill" : (isSelected ? "speaker.wave.2.fill" : "waveform"))
                    .font(.system(size: 13))
                    .foregroundStyle(dub.isPremium && !isSelected ? .orange : (isSelected ? .white : palette.secondaryText))
                Text(dub.name)
                    .font(.system(size: 14, weight: isSelected ? .bold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if dub.isOriginal {
                    Text("SUB")
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(isSelected ? Color.white.opacity(0.22) : palette.subtleFill, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? .white : palette.primaryText)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? palette.accent : palette.subtleFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent : palette.border, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct SeasonSelectCardButton: View {
    let seasonNumber: Int
    let isSelected: Bool
    let palette: ThemePalette
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            Text("Сезон \(seasonNumber)")
                .font(.system(size: 14, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? .white : palette.primaryText)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected ? palette.accent : palette.subtleFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isSelected ? palette.accent : palette.border, lineWidth: 0.8)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct EpisodeGridCardButton: View {
    let episode: EpisodeInfo
    let isCurrent: Bool
    let isWatched: Bool
    let isDownloaded: Bool
    let isOfflineTab: Bool
    let activeJob: DownloadJob?
    let palette: ThemePalette
    let onSelect: () -> Void
    let onToggleWatched: () -> Void
    let onCancelJob: (String) -> Void
    let onRequestDeleteDownloaded: () -> Void
    let onDownloadSingle: () -> Void

    var body: some View {
        let trailingReserve: CGFloat = isOfflineTab ? 12 : (activeJob != nil ? 62 : 38)
        ZStack(alignment: .trailing) {
            // Основная кнопка занимает 100% площади карточки серии (включая отступы и углы)
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: isCurrent ? "play.fill" : (isWatched ? "checkmark.circle.fill" : "play.circle"))
                            .font(.system(size: 13))
                            .foregroundStyle(isCurrent ? .white : (isWatched ? .green : palette.accent))
                        Text(episode.title)
                            .font(.system(size: 14, weight: isCurrent ? .bold : .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }

                    if isCurrent {
                        ActiveEpisodeProgressBar()
                    }
                }
                .foregroundStyle(isCurrent ? .white : palette.primaryText)
                .padding(.leading, 12)
                .padding(.trailing, trailingReserve)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            isCurrent
                                ? palette.accent
                                : (isDownloaded ? Color.green.opacity(0.09) : palette.subtleFill)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isCurrent
                                ? palette.accent
                                : (isDownloaded ? Color.green.opacity(0.45) : palette.border),
                            lineWidth: 0.85
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)

            if !isOfflineTab {
                if let epJob = activeJob {
                    Button {
                        onCancelJob(epJob.id)
                    } label: {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            if epJob.progress > 0 {
                                Text("\(Int((epJob.progress * 100).rounded()))%")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(isCurrent ? .white : palette.accent)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background((isCurrent ? Color.white : palette.accent).opacity(0.18), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 8)
                } else if isDownloaded {
                    Button(action: onRequestDeleteDownloaded) {
                        Image(systemName: "internaldrive.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(isCurrent ? .white : .green)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 6)
                } else {
                    Button(action: onDownloadSingle) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(isCurrent ? .white.opacity(0.88) : palette.secondaryText)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 6)
                }
            }
        }
        .contextMenu {
            Button("Смотреть серию", action: onSelect)
            Button(isWatched ? "Снять отметку «Просмотрено»" : "Отметить просмотренной", action: onToggleWatched)
        }
    }
}
