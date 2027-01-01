import Foundation

/// Pure-Swift HTML/JSON parser for HDRezka catalog cards, rich detail pages
/// (metadata table, dubbings, seasons/episodes, released episodes schedule,
/// related recommendations, and viewer reviews), search suggestions, and updates.
public enum HDRezkaHTMLParser {
    private static let regexCache: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 256
        return cache
    }()

    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"<[^>]+>"#, options: [])
    private static let multiWhitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#, options: [])

    private static func cachedRegex(
        _ pattern: String,
        options: NSRegularExpression.Options = [.dotMatchesLineSeparators]
    ) -> NSRegularExpression? {
        let key = "\(options.rawValue):\(pattern)" as NSString
        if let cached = regexCache.object(forKey: key) {
            return cached
        }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        regexCache.setObject(compiled, forKey: key)
        return compiled
    }

    // MARK: - Catalog Cards

    public static func parseCatalogItems(from html: String, baseURL: URL) -> [MediaItem] {
        guard !AntiBotDetector.isChallengePage(html: html) else {
            return []
        }

        let blocks = html.components(separatedBy: "b-content__inline_item\"")
        guard blocks.count > 1 else { return [] }

        var items: [MediaItem] = []
        items.reserveCapacity(blocks.count - 1)

        for block in blocks.dropFirst() {
            let slice = String(block.prefix(2600))

            guard let id = firstMatch(in: slice, pattern: #"data-id="(\d+)""#),
                  let rawHref = firstMatch(in: slice, pattern: #"data-url="([^"]+)""#)
                    ?? firstMatch(in: slice, pattern: #"<a href="([^"]+)""#) else {
                continue
            }

            guard let pageURL = resolveURL(rawHref, baseURL: baseURL) else { continue }

            let posterRaw = firstMatch(in: slice, pattern: #"<img[^>]+data-src="([^"]+)""#)
                ?? firstMatch(in: slice, pattern: #"<img[^>]+src="([^"]+)""#)
            let posterURL = posterRaw.flatMap { resolveURL($0, baseURL: baseURL) }

            let titleBlock = firstMatch(
                in: slice,
                pattern: #"b-content__inline_item-link[^>]*>.*?<a[^>]*>(.*?)</a>"#
            ) ?? firstMatch(in: slice, pattern: #"alt="([^"]+)""#) ?? "Без названия"
            let title = cleanHTML(titleBlock)

            if AntiBotDetector.isChallengePage(html: title) {
                continue
            }

            let subtitleMeta = firstMatch(
                in: slice,
                pattern: #"b-content__inline_item-link[^>]*>.*?<div[^>]*>(.*?)</div>"#
            ).map(cleanHTML) ?? ""

            let (year, country, genres) = parseMetaLine(subtitleMeta)

            let categoryLabel = firstMatch(in: slice, pattern: #"<i class="entity">([^<]+)</i>"#)
            let statusBadge = firstMatch(in: slice, pattern: #"<span class="info">([^<]+)</span>"#).map(cleanHTML)
            let contentType = ContentType.from(urlPath: pageURL.path, categoryText: categoryLabel)

            let kpVal = firstMatch(in: slice, pattern: #"kp[^>]*>([0-9]+\.[0-9]+)"#).flatMap(Double.init)
            let imdbVal = firstMatch(in: slice, pattern: #"imdb[^>]*>([0-9]+\.[0-9]+)"#).flatMap(Double.init)
            let embeddedRatings: RatingPair? = (kpVal != nil || imdbVal != nil)
                ? RatingPair(
                    kinopoisk: kpVal.map { RatingScore(value: $0) },
                    imdb: imdbVal.map { RatingScore(value: $0) },
                    source: "hdrezka"
                )
                : nil

            items.append(MediaItem(
                id: id,
                title: title,
                originalTitle: nil,
                year: year,
                country: country,
                genres: genres,
                contentType: contentType,
                posterURL: posterURL,
                pageURL: pageURL,
                statusBadge: statusBadge,
                embeddedRatings: embeddedRatings
            ))
        }

        return items
    }

    /// Определяет наличие следующей страницы в пагинации HDRezka (`.b-navigation__next` внутри `<a>`).
    public static func hasNextPage(in html: String, currentPage: Int) -> Bool {
        if html.range(of: #"<a[^>]+href="[^"]*"[^>]*>\s*<span[^>]*b-navigation__next"#, options: .regularExpression) != nil {
            return true
        }
        if html.contains("/page/\(currentPage + 1)/") || html.contains("page=\(currentPage + 1)") {
            return true
        }
        return false
    }

    // MARK: - Search Autocomplete Suggestions

    public static func parseSearchSuggestions(from html: String, baseURL: URL) -> [MediaItem] {
        guard !AntiBotDetector.isChallengePage(html: html) else { return [] }
        let rows = html.components(separatedBy: "<li")
        var results: [MediaItem] = []

        for row in rows.dropFirst() {
            let slice = String(row.prefix(1600))
            guard let href = firstMatch(in: slice, pattern: #"href="([^"]+)""#),
                  let pageURL = resolveURL(href, baseURL: baseURL),
                  let titleRaw = firstMatch(in: slice, pattern: #"class="enty"[^>]*>(.*?)</span>"#)
                    ?? firstMatch(in: slice, pattern: #"<a[^>]*>(.*?)</a>"#) else {
                continue
            }
            let title = cleanHTML(titleRaw)
            guard !title.isEmpty, !AntiBotDetector.isChallengePage(html: title) else { continue }
            let id = firstMatch(in: href, pattern: #"/(\d+)-"#) ?? href

            // Извлекаем мета-блок в скобках сразу после `<span class="enty">...</span>`:
            // например: `(Mushoku Tensei: Isekai Ittara Honki Dasu / Mushoku Tensei: Jobless Reincarnation, аниме, 2021 - ...)`
            let metaAfterTitle: String = {
                if let entyEnd = slice.range(of: "</span>") {
                    let tail = String(slice[entyEnd.upperBound...])
                    let beforeRating = tail.components(separatedBy: "<span").first ?? tail
                    let beforeClose = beforeRating.components(separatedBy: "</a>").first ?? beforeRating
                    return cleanHTML(beforeClose)
                }
                return ""
            }()
            let parenContent: String = {
                if let openIdx = metaAfterTitle.firstIndex(of: "("),
                   let closeIdx = metaAfterTitle.lastIndex(of: ")"),
                   openIdx < closeIdx {
                    return String(metaAfterTitle[metaAfterTitle.index(after: openIdx)..<closeIdx])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return metaAfterTitle
            }()

            let year = firstMatch(in: parenContent, pattern: #"\b(19\d{2}|20\d{2})\b"#).flatMap(Int.init)
                ?? firstMatch(in: slice, pattern: #"\((\d{4})"#).flatMap(Int.init)

            let originalTitle: String? = {
                guard !parenContent.isEmpty else { return nil }
                var parts = parenContent
                    .components(separatedBy: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let categoryWords: Set<String> = ["аниме", "фильм", "сериал", "мультфильм", "телепередача", "шоу", "передача"]
                // Снимаем хвостовые сегменты года («2021», «2021 - ...») и категории («аниме», «фильм», «сериал»)
                while let last = parts.last {
                    let lower = last.lowercased()
                    let isYearSeg = firstMatch(in: lower, pattern: #"^(19\d{2}|20\d{2})(\s*[-–—]\s*(\d{4}|\.{3}))?$"#) != nil
                    if isYearSeg || categoryWords.contains(lower) {
                        parts.removeLast()
                    } else {
                        break
                    }
                }
                let joined = parts.joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
                return joined.isEmpty ? nil : joined
            }()

            let ratingVal = firstMatch(in: slice, pattern: #"rating[^>]*>.*?([0-9]+\.[0-9]+)"#).flatMap(Double.init)

            results.append(MediaItem(
                id: id,
                title: title,
                originalTitle: originalTitle,
                year: year,
                contentType: ContentType.from(urlPath: pageURL.path),
                pageURL: pageURL,
                embeddedRatings: ratingVal.map { RatingPair(kinopoisk: RatingScore(value: $0), source: "hdrezka") }
            ))
        }
        return results
    }

    // MARK: - Rich Detail Page

    public static func parseDetailPage(from html: String, pageURL: URL, baseURL: URL) -> MediaDetail {
        let id = firstMatch(in: html, pattern: #"initCDN(?:Series|Movies)Events\((\d+)"#)
            ?? firstMatch(in: html, pattern: #"data-post_id="(\d+)""#)
            ?? firstMatch(in: pageURL.path, pattern: #"/(\d+)-[^/]+\.html"#)
            ?? UUID().uuidString

        let title = firstMatch(in: html, pattern: #"<h1[^>]*itemprop="name"[^>]*>(.*?)</h1>"#)
            .map(cleanHTML)
            ?? firstMatch(in: html, pattern: #"<h1[^>]*>(.*?)</h1>"#).map(cleanHTML)
            ?? "Без названия"

        let originalTitle = firstMatch(in: html, pattern: #"b-post__origtitle[^>]*>(.*?)</div>"#)
            .map(cleanHTML)

        let posterRaw = firstMatch(in: html, pattern: #"b-sidecover.*?<a[^>]+href="([^"]+)""#)
            ?? firstMatch(in: html, pattern: #"b-sidecover.*?<img[^>]+src="([^"]+)""#)
        let posterURL = posterRaw.flatMap { resolveURL($0, baseURL: baseURL) }

        let description = firstMatch(in: html, pattern: #"b-post__description_text[^>]*>(.*?)</div>"#)
            .map(cleanHTML) ?? ""

        let releaseDateText = parseInfoTableRow(in: html, headerLabel: "Дата выхода")
        let year = firstMatch(in: releaseDateText ?? "", pattern: #"(\d{4})"#).flatMap(Int.init)
            ?? firstMatch(in: html, pattern: #"Дата выхода:.*?(\d{4})"#).flatMap(Int.init)
            ?? firstMatch(in: html, pattern: #"/year/(\d{4})/"#).flatMap(Int.init)

        let country = parseInfoTableRow(in: html, headerLabel: "Страна")
            ?? firstMatch(in: html, pattern: #"Страна:.*?<a[^>]*>(.*?)</a>"#).map(cleanHTML)

        let durationText = firstMatch(in: html, pattern: #"itemprop="duration"[^>]*>(.*?)</td>"#).map(cleanHTML)
            ?? parseInfoTableRow(in: html, headerLabel: "Время")

        let qualityBadge = parseInfoTableRow(in: html, headerLabel: "В качестве")
        let ageRating = parseInfoTableRow(in: html, headerLabel: "Возраст")
        let slogan = parseInfoTableRow(in: html, headerLabel: "Слоган")
        let rawStatusText = firstMatch(in: html, pattern: #"b-post__infolast[^>]*>(.*?)</div>"#).map(cleanHTML)
            ?? firstMatch(in: html, pattern: #"b-post__status[^>]*>(.*?)</div>"#).map(cleanHTML)
        let statusText: String? = {
            guard let raw = rawStatusText, !raw.isEmpty else { return nil }
            let lower = raw.lowercased()
            if lower.contains("скачайте") || lower.contains("телеграм") || lower.contains("telegram") {
                return nil
            }
            return raw
        }()

        let director = firstMatch(in: html, pattern: #"itemprop="director"[^>]*>.*?<span[^>]*>(.*?)</span>"#).map(cleanHTML)
            ?? parseInfoTableRow(in: html, headerLabel: "Режиссер")

        let genres = allMatches(in: html, pattern: #"<span itemprop="genre">(.*?)</span>"#).map(cleanHTML)
        let genreSlugs = parseGenreSlugs(from: html)
        let cast = allMatches(in: html, pattern: #"itemprop="actor"[^>]*>.*?<span itemprop="name">(.*?)</span>"#).map(cleanHTML)

        let kpRating = parseRatingTuple(in: html, classPrefix: "kp")
        let imdbRating = parseRatingTuple(in: html, classPrefix: "imdb")
        let embeddedRatings: RatingPair? = (kpRating != nil || imdbRating != nil)
            ? RatingPair(kinopoisk: kpRating, imdb: imdbRating, source: "hdrezka")
            : nil

        let contentType = ContentType.from(urlPath: pageURL.path, categoryText: genres.joined(separator: " "))

        let (parsedDubbings, activeTranslatorFromDOM) = parseDubbingsWithActive(from: html)
        let initTranslator = firstMatch(in: html, pattern: #"initCDN(?:Series|Movies)Events\(\s*\d+\s*,\s*(\d+)"#)
        var dubbings = parsedDubbings
        if dubbings.isEmpty, let defaultTranslator = initTranslator {
            let singleName = parseInfoTableRow(in: html, headerLabel: "В переводе") ?? "Основная озвучка"
            dubbings = [DubbingTrack(id: defaultTranslator, name: singleName)]
        }
        let activeDubbingId = activeTranslatorFromDOM ?? initTranslator ?? dubbings.first?.id

        let seasons = parseSeasons(from: html)
        let isSeriesPlayer = html.contains("initCDNSeriesEvents") || !seasons.isEmpty
        let favsToken = firstMatch(in: html, pattern: #"id="ctrl_favs"[^>]*value="([^"]+)""#)
            ?? firstMatch(in: html, pattern: #"value="([^"]+)"[^>]*id="ctrl_favs""#)

        let releasedEpisodes = parseReleasedEpisodesSchedule(from: html, fallbackSeasons: seasons)
        let recommendations = parseRecommendations(from: html, baseURL: baseURL, currentId: id)
        let reviews = parseReviews(from: html)
        let initialStream = parseInitialStream(from: html)
        let (initialStreamSeason, initialStreamEpisode) = parseInitialStreamSeasonEpisode(from: html)
        let (detailFolders, checkedFolderIds) = parseDetailBookmarkFolders(from: html)
        let isBookmarked = html.contains("b-userset__fav_link active") || !checkedFolderIds.isEmpty
        let siteRating = parseSiteRating(from: html)
        let dubPopularity = parseDubPopularity(from: html)
        let franchise = parseFranchise(from: html, baseURL: baseURL)
        let rankedLists = parseRankedLists(from: html)
        let collectionNames = parseCollectionNames(from: html)
        let hasTrailer = html.contains("show-trailer") || html.contains("gettrailervideo")
        let commentsTotal = firstMatch(in: html, pattern: #"id="comments-list-button"[^>]*>.*?<em>(\d+)</em>"#).flatMap(Int.init)
            ?? reviews.count
        let isPremiumDetected = html.contains("b-tophead-premuser")
        let imdbId = parseIMDbTitleID(from: html)
        let kinopoiskId = parseKinopoiskTitleID(from: html)
        let persons = parsePersons(from: html, baseURL: baseURL)

        let item = MediaItem(
            id: id,
            title: title,
            originalTitle: originalTitle,
            year: year,
            country: country,
            genres: genres,
            contentType: contentType,
            posterURL: posterURL,
            pageURL: pageURL,
            statusBadge: statusText ?? qualityBadge,
            embeddedRatings: embeddedRatings
        )

        return MediaDetail(
            item: item,
            description: description,
            releaseDateText: releaseDateText,
            durationText: durationText,
            qualityBadge: qualityBadge,
            ageRating: ageRating,
            statusText: statusText,
            slogan: slogan,
            director: director,
            cast: cast,
            persons: persons,
            dubbings: dubbings,
            activeDubbingId: activeDubbingId,
            isSeriesPlayer: isSeriesPlayer,
            favsToken: favsToken,
            seasons: seasons,
            releasedEpisodes: releasedEpisodes,
            recommendations: recommendations,
            reviews: reviews,
            isBookmarked: isBookmarked,
            initialStream: initialStream,
            initialStreamSeason: initialStreamSeason,
            initialStreamEpisode: initialStreamEpisode,
            siteRating: siteRating,
            dubPopularity: dubPopularity,
            franchise: franchise,
            rankedLists: rankedLists,
            collectionNames: collectionNames,
            hasTrailer: hasTrailer,
            bookmarkFolders: detailFolders,
            bookmarkedFolderIds: checkedFolderIds,
            commentsTotalCount: commentsTotal,
            isPremiumAccountDetected: isPremiumDetected,
            imdbId: imdbId,
            kinopoiskId: kinopoiskId,
            genreSlugs: genreSlugs.isEmpty ? nil : genreSlugs
        )
    }

    /// Извлекает точные URL-slug жанров из ссылок `<a href=".../<category>/<slug>/"><span itemprop="genre">Название</span></a>`.
    public static func parseGenreSlugs(from html: String) -> [String: String] {
        let pattern = #"<a[^>]+href="([^"]+)"[^>]*>\s*<span itemprop="genre">(.*?)</span>\s*</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return [:]
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        let categoryRoots: Set<String> = ["films", "series", "cartoons", "animation", "show"]
        var result: [String: String] = [:]
        for m in matches where m.numberOfRanges >= 3 {
            let href = cleanHTML(ns.substring(with: m.range(at: 1)))
            let name = cleanHTML(ns.substring(with: m.range(at: 2))).lowercased()
            guard !name.isEmpty, !href.isEmpty else { continue }
            let path = (URL(string: href)?.path ?? href)
            let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            // Ожидаем `/<category>/<genre-slug>/` (2+ сегмента); одиночный `/animation/` — это раздел, не жанр.
            if segments.count >= 2, categoryRoots.contains(segments[0].lowercased()) {
                let slug = segments[1].lowercased()
                if !slug.isEmpty && slug != "best" && slug != "page" {
                    result[name] = slug
                }
            }
        }
        return result
    }

    // MARK: - Server Watch History (`/continue/` — `b-videosaves__list_item`)

    public static func parseWatchHistory(from html: String, baseURL: URL) -> [ServerWatchHistoryEntry] {
        guard !AntiBotDetector.isChallengePage(html: html) else { return [] }

        let blocks = html.components(separatedBy: "b-videosaves__list_item")
        if blocks.count > 1 {
            var entries: [ServerWatchHistoryEntry] = []
            var seenIds = Set<String>()

            for (idx, block) in blocks.dropFirst().enumerated() {
                let slice = String(block.prefix(2800))
                // Skip table header row (no link inside `td title`)
                guard let titleCell = firstMatch(in: slice, pattern: #"class="td title[^"]*"[^>]*>(.*?)</div>"#) ?? Optional(slice),
                      let rawHref = firstMatch(in: titleCell, pattern: #"<a[^>]+href="([^"]+)""#),
                      let pageURL = resolveURL(rawHref, baseURL: baseURL) else {
                    continue
                }

                let rowSaveId = firstMatch(in: slice, pattern: #"i-sprt\s+delete[^>]*data-id="(\d+)""#)
                    ?? firstMatch(in: slice, pattern: #"id="videosave-(\d+)""#)
                    ?? firstMatch(in: slice, pattern: #"^[^>]*data-id="(\d+)""#)

                let titleId = firstMatch(in: titleCell, pattern: #"<a[^>]+data-id="(\d+)""#)
                    ?? firstMatch(in: pageURL.path, pattern: #"/(\d+)-"#)
                    ?? rowSaveId
                    ?? "hist-\(idx)"

                let rawTitle = firstMatch(in: titleCell, pattern: #"<a[^>]*>(.*?)</a>"#).map(cleanHTML) ?? "Без названия"
                guard !rawTitle.isEmpty, !AntiBotDetector.isChallengePage(html: rawTitle) else { continue }

                // Optional year/country/genre inside `<small>(2022, США, Сериал)</small>` or `(2022)` in title
                let smallMeta = firstMatch(in: titleCell, pattern: #"<small[^>]*>(.*?)</small>"#).map(cleanHTML) ?? ""
                let cleanSmall = smallMeta.trimmingCharacters(in: CharacterSet(charactersIn: "() "))
                let (parsedYear, parsedCountry, parsedGenres) = parseMetaLine(cleanSmall)
                let year = parsedYear ?? firstMatch(in: rawTitle, pattern: #"\((\d{4})\)"#).flatMap(Int.init)
                let cleanTitle = rawTitle
                    .replacingOccurrences(of: #"\s*\(\d{4}\)\s*$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let posterRaw = firstMatch(in: slice, pattern: #"data-cover_url="([^"]+)""#)
                    ?? firstMatch(in: slice, pattern: #"data-poster="([^"]+)""#)
                    ?? firstMatch(in: slice, pattern: #"<img[^>]+src="([^"]+)""#)
                let posterURL = posterRaw.flatMap { resolveURL($0, baseURL: baseURL) }

                let dateText = firstMatch(in: slice, pattern: #"class="td date[^"]*"[^>]*>(.*?)</div>"#)
                    .map(cleanHTML) ?? ""

                // Extract `td info` (e.g. "2 сезон 7 серия (HDRezka Studio) (+1 новая серия)")
                // ВАЖНО: сначала извлекаем серверный бейдж новых серий (как в Android-приложении HDRezka),
                // и только потом убираем ссылки действий вроде «просмотрено / ещё».
                let rawInfoHTML = firstMatch(in: slice, pattern: #"class="td info[^"]*"[^>]*>(.*?)</div>"#) ?? ""
                let rawInfoText = cleanHTML(rawInfoHTML)
                let (newEpCount, newEpText): (Int, String?) = {
                    if let badgeHTML = firstMatch(in: slice, pattern: #"class="[^"]*(?:new-episode|b-videosaves__new|new_ep|info-new)[^"]*"[^>]*>(.*?)</(?:a|span|div)>"#) {
                        let cleaned = cleanHTML(badgeHTML).trimmingCharacters(in: CharacterSet(charactersIn: "() "))
                        let count = firstMatch(in: cleaned, pattern: #"(\d+)"#).flatMap(Int.init) ?? 1
                        if !cleaned.isEmpty {
                            return (max(1, count), cleaned)
                        }
                    }
                    let patterns = [
                        #"(\+?\s*\d+\s*нов\w*\s*(?:сери\w*|выпуск\w*|эпизод\w*))"#,
                        #"(ещ[её]\s*\+?\s*\d+\s*(?:сери\w*|выпуск\w*|эпизод\w*))"#,
                        #"(\+\s*\d+\s*(?:сери\w*|выпуск\w*|эпизод\w*))"#
                    ]
                    for p in patterns {
                        if let m = firstMatch(in: rawInfoText, pattern: p) {
                            let cleaned = m.trimmingCharacters(in: .whitespacesAndNewlines)
                            let count = firstMatch(in: cleaned, pattern: #"(\d+)"#).flatMap(Int.init) ?? 1
                            return (max(1, count), cleaned)
                        }
                    }
                    return (0, nil)
                }()

                var infoRaw = rawInfoHTML
                infoRaw = infoRaw.replacingOccurrences(of: #"<a[^>]*>.*?</a>"#, with: "", options: .regularExpression)
                let infoClean = cleanHTML(infoRaw)

                let season = firstMatch(in: infoClean, pattern: #"(\d+)\s*сезон"#).flatMap(Int.init)
                    ?? firstMatch(in: rawHref, pattern: #"-s:(\d+)"#).flatMap(Int.init)
                let episode = firstMatch(in: infoClean, pattern: #"(\d+)\s*сери"#).flatMap(Int.init)
                    ?? firstMatch(in: rawHref, pattern: #"-e:(\d+)"#).flatMap(Int.init)
                let dubbing = firstMatch(in: infoClean, pattern: #"\(([^)]+)\)"#)

                let watchedLabel: String = {
                    if let s = season, let e = episode {
                        return "\(s) сезон \(e) серия"
                    }
                    let stripped = infoClean
                        .replacingOccurrences(of: #"\s*\([^)]+\)"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return stripped.isEmpty ? "Просмотрено" : stripped
                }()

                let contentType = ContentType.from(
                    urlPath: pageURL.path,
                    categoryText: cleanSmall + " " + (season != nil ? "сериал" : "")
                )

                let item = MediaItem(
                    id: titleId,
                    title: cleanTitle.isEmpty ? rawTitle : cleanTitle,
                    originalTitle: nil,
                    year: year,
                    country: parsedCountry,
                    genres: parsedGenres,
                    contentType: contentType,
                    posterURL: posterURL,
                    pageURL: pageURL,
                    statusBadge: watchedLabel
                )

                let uniqueEntryId = rowSaveId ?? "\(titleId)-\(season ?? 0)-\(episode ?? 0)-\(idx)"
                if !seenIds.contains(uniqueEntryId) {
                    seenIds.insert(uniqueEntryId)
                    entries.append(ServerWatchHistoryEntry(
                        id: uniqueEntryId,
                        item: item,
                        watchedInfo: watchedLabel,
                        dubbingName: dubbing,
                        watchDateText: dateText,
                        season: season,
                        episode: episode,
                        removeSaveId: rowSaveId,
                        newEpisodesCount: newEpCount,
                        newEpisodesText: newEpText
                    ))
                }
            }

            if !entries.isEmpty {
                return entries
            }
        }

        // Fallback if a mirror renders inline catalog cards on `/continue/`
        return parseCatalogItems(from: html, baseURL: baseURL).map { item in
            ServerWatchHistoryEntry(
                id: item.id,
                item: item,
                watchedInfo: item.statusBadge ?? "Просмотрено"
            )
        }
    }

    // MARK: - Latest Series Updates

    public static func parseSeriesUpdates(from html: String, baseURL: URL) -> [SeriesUpdateItem] {
        guard !AntiBotDetector.isChallengePage(html: html) else { return [] }
        var results: [SeriesUpdateItem] = []

        // Гибкое разбиение по блокам дней `b-seriesupdate__block` (учитывает дополнительные CSS-классы вроде `active` / `collapsed`)
        guard let blockRegex = cachedRegex(#"class="[^"]*\bb-seriesupdate__block\b[^"]*""#) else { return [] }
        let nsHTML = html as NSString
        let blockMatches = blockRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !blockMatches.isEmpty else { return [] }

        guard let itemRegex = cachedRegex(#"class="[^"]*\bb-seriesupdate__block_list_item\b[^"]*""#) else { return [] }

        for i in 0..<blockMatches.count {
            let start = blockMatches[i].range.location
            let end = (i + 1 < blockMatches.count) ? blockMatches[i + 1].range.location : nsHTML.length
            let block = nsHTML.substring(with: NSRange(location: start, length: max(0, end - start)))

            let rawDateGroup = firstMatch(in: block, pattern: #"b-seriesupdate__block_date[^>]*>(.*?)</div>"#)
                .map(cleanHTML) ?? "Недавно"
            let dateGroup = rawDateGroup
                .replacingOccurrences(of: #"\s*(развернуть|свернуть)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let nsBlock = block as NSString
            let rowMatches = itemRegex.matches(in: block, range: NSRange(location: 0, length: nsBlock.length))
            for r in 0..<rowMatches.count {
                let rStart = rowMatches[r].range.location
                let rEnd = (r + 1 < rowMatches.count) ? rowMatches[r + 1].range.location : min(nsBlock.length, rStart + 1400)
                let slice = nsBlock.substring(with: NSRange(location: rStart, length: min(1400, max(0, rEnd - rStart))))

                guard let href = firstMatch(in: slice, pattern: #"href="([^"]+)""#),
                      let pageURL = resolveURL(href, baseURL: baseURL),
                      let titleRaw = firstMatch(in: slice, pattern: #"b-seriesupdate__block_list_link[^>]*>(.*?)</a>"#) else {
                    continue
                }

                let title = cleanHTML(titleRaw)
                let titleId = firstMatch(in: href, pattern: #"/(\d+)-"#) ?? href
                let seasonText = firstMatch(in: slice, pattern: #"season[^>]*>(\d+)"#)
                    ?? firstMatch(in: slice, pattern: #"(\d+)\s*сезон"#)
                    ?? "1"
                let seasonNumber = Int(seasonText) ?? 1

                let episodeRaw = firstMatch(in: slice, pattern: #"cell-2[^>]*>(.*?)</(?:span|div)>"#)
                    .map(cleanHTML) ?? "Новая серия"

                let dubbing = firstMatch(in: episodeRaw, pattern: #"\(([^)]+)\)"#)
                let episodeLabel = episodeRaw
                    .replacingOccurrences(of: #"\s*\([^)]+\)"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                results.append(SeriesUpdateItem(
                    titleId: titleId,
                    title: title,
                    pageURL: pageURL,
                    seasonNumber: seasonNumber,
                    episodeLabel: episodeLabel.isEmpty ? episodeRaw : episodeLabel,
                    dubbingName: dubbing,
                    dateGroup: dateGroup,
                    isSeen: false
                ))
            }
        }

        return results
    }

    // MARK: - Sub-parsers

    public static func parseDubbings(from html: String) -> [DubbingTrack] {
        parseDubbingsWithActive(from: html).0
    }

    /// Order-independent parser for HDRezka translator items (`<li ... class="b-translator__item" ...>` or `<a ...>`).
    public static func parseDubbingsWithActive(from html: String) -> ([DubbingTrack], String?) {
        let pattern = #"<(?:li|a)\b([^>]*b-translator__item[^>]*)>(.*?)</(?:li|a)>"#
        guard let regex = cachedRegex(pattern) else {
            return ([], nil)
        }

        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var activeId: String?
        var tracks: [DubbingTrack] = []
        var seenIds = Set<String>()

        for match in matches {
            guard match.numberOfRanges >= 3 else { continue }
            let attrs = ns.substring(with: match.range(at: 1))
            guard let id = firstMatch(in: attrs, pattern: #"data-translator_id="(\d+)""#),
                  !seenIds.contains(id) else {
                continue
            }
            seenIds.insert(id)

            let innerHTML = ns.substring(with: match.range(at: 2))
            var body = cleanHTML(innerHTML)
            if let flagTitle = firstMatch(in: innerHTML, pattern: #"<img[^>]+title="([^"]+)""#),
               !body.lowercased().contains(flagTitle.lowercased()) {
                body = body.isEmpty ? flagTitle : "\(body) (\(flagTitle))"
            }
            if body.isEmpty, let attrTitle = firstMatch(in: attrs, pattern: #"title="([^"]+)""#) {
                body = cleanHTML(attrTitle)
            }

            if let classVal = firstMatch(in: attrs, pattern: #"class="([^"]+)""#),
               classVal.split(separator: " ").contains("active") {
                activeId = id
            }

            let isPremium = attrs.contains("b-prem_translator") || body.lowercased().contains("premium")
            let isOriginal = body.lowercased().contains("оригинал") || body.lowercased().contains("original")
            let isCamrip = attrs.contains(#"data-camrip="1""#)
            let isAds = attrs.contains(#"data-ads="1""#)
            let isDirector = attrs.contains(#"data-director="1""#)

            tracks.append(DubbingTrack(
                id: id,
                name: body.isEmpty ? "Озвучка \(id)" : body,
                isPremium: isPremium,
                isOriginal: isOriginal,
                isCamrip: isCamrip,
                isAds: isAds,
                isDirector: isDirector
            ))
        }
        return (tracks, activeId)
    }

    public static func parseSeasons(from html: String) -> [SeasonInfo] {
        let epPattern = #"data-season_id="(\d+)"[^>]*data-episode_id="(\d+)"[^>]*>(.*?)</li>"#
        guard let regex = cachedRegex(epPattern) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))

        var grouped: [Int: [EpisodeInfo]] = [:]
        for match in matches {
            guard match.numberOfRanges >= 4,
                  let season = Int(ns.substring(with: match.range(at: 1))),
                  let ep = Int(ns.substring(with: match.range(at: 2))) else {
                continue
            }
            let label = cleanHTML(ns.substring(with: match.range(at: 3)))
            let info = EpisodeInfo(season: season, episode: ep, title: label.isEmpty ? "Серия \(ep)" : label)
            if !(grouped[season]?.contains(where: { $0.episode == ep }) ?? false) {
                grouped[season, default: []].append(info)
            }
        }

        return grouped.keys.sorted().map { seasonNum in
            SeasonInfo(
                number: seasonNum,
                episodes: (grouped[seasonNum] ?? []).sorted { $0.episode < $1.episode }
            )
        }
    }

    /// Определяет, какой именно сезон и серия зашиты в встроенный `initialStream` HTML-страницы HDRezka
    /// (`sof.tv.initCDNSeriesEvents(postId, translatorId, season, episode, ...)` или `<li class="...b-simple_episode__item...active...">`).
    /// Критично для сериалов: HDRezka часто встраивает в HTML поток последней просмотренной или последней вышедшей серии, а не 1-й.
    public static func parseInitialStreamSeasonEpisode(from html: String) -> (season: Int?, episode: Int?) {
        let initPattern = #"initCDNSeriesEvents\s*\(\s*\d+\s*,\s*\d+\s*,\s*(\d+)\s*,\s*(\d+)"#
        if let regex = cachedRegex(initPattern) {
            let ns = html as NSString
            if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 3,
               let s = Int(ns.substring(with: match.range(at: 1))),
               let e = Int(ns.substring(with: match.range(at: 2))),
               s > 0, e > 0 {
                return (s, e)
            }
        }
        let activePattern = #"<li[^>]*class="[^"]*b-simple_episode__item[^"]*active[^"]*"[^>]*data-season_id="(\d+)"[^>]*data-episode_id="(\d+)""#
        if let regex = cachedRegex(activePattern) {
            let ns = html as NSString
            if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 3,
               let s = Int(ns.substring(with: match.range(at: 1))),
               let e = Int(ns.substring(with: match.range(at: 2))),
               s > 0, e > 0 {
                return (s, e)
            }
        }
        return (nil, nil)
    }

    /// Parses HDRezka's `b-post__schedule` table of aired/upcoming episodes with release dates and watched flags.
    public static func parseReleasedEpisodesSchedule(from html: String, fallbackSeasons: [SeasonInfo]) -> [ReleasedEpisodeRow] {
        var rows: [ReleasedEpisodeRow] = []
        let scheduleBlocks = html.components(separatedBy: "b-post__schedule_block")
        let hasExplicitExistsMarkers = html.contains("exists-episode")

        if scheduleBlocks.count > 1 {
            for block in scheduleBlocks.dropFirst() {
                let seasonNum = firstMatch(in: block, pattern: #"(\d+)\s*сезон"#).flatMap(Int.init) ?? 1
                let trSlices = block.components(separatedBy: "<tr")
                for tr in trSlices.dropFirst() {
                    let slice = String(tr.prefix(1400))
                    guard slice.contains("td-1"),
                          let epNumText = firstMatch(in: slice, pattern: #"(\d+)\s*сери"#)
                            ?? firstMatch(in: slice, pattern: #"td-1[^>]*>\s*(\d+)"#),
                          let epNum = Int(epNumText) else {
                        continue
                    }
                    let watchId = firstMatch(in: slice, pattern: #"td-1[^>]*data-id="(\d+)""#)
                        ?? firstMatch(in: slice, pattern: #"watch-episode-action[^>]*data-id="(\d+)""#)
                    let ruTitle = firstMatch(in: slice, pattern: #"td-2[^>]*>.*?<b>(.*?)</b>"#).map(cleanHTML)
                        ?? "Серия \(epNum)"
                    let origTitle = firstMatch(in: slice, pattern: #"td-2[^>]*>.*?<span>(.*?)</span>"#).map(cleanHTML)
                    let dateStr = firstMatch(in: slice, pattern: #"td-4[^>]*>(.*?)</td>"#).map(cleanHTML) ?? ""
                    let isReleased = hasExplicitExistsMarkers
                        ? slice.contains("exists-episode")
                        : !dateStr.lowercased().contains("ожида")
                    let isWatchedServer = slice.contains("watch-episode-action watched") || slice.contains("watched\"")
                    rows.append(ReleasedEpisodeRow(
                        season: seasonNum,
                        episode: epNum,
                        title: ruTitle.isEmpty ? "Серия \(epNum)" : ruTitle,
                        originalTitle: origTitle?.isEmpty == true ? nil : origTitle,
                        releaseDateText: dateStr,
                        isReleased: isReleased,
                        scheduleWatchId: watchId,
                        isWatchedOnServer: isWatchedServer
                    ))
                }
            }
        }

        if rows.isEmpty {
            // Build schedule rows from parsed seasons so episodic titles always show the episode list
            for season in fallbackSeasons.reversed() {
                for ep in season.episodes.reversed() {
                    rows.append(ReleasedEpisodeRow(
                        season: season.number,
                        episode: ep.episode,
                        title: ep.title,
                        originalTitle: nil,
                        releaseDateText: "Вышла",
                        isReleased: true
                    ))
                }
            }
        }
        return rows
    }

    /// Parses related / «Смотрите также» items embedded on the detail page.
    public static func parseRecommendations(from html: String, baseURL: URL, currentId: String) -> [MediaItem] {
        // Извлекаем строго блок «Смотреть также» (`b-sidelist`), исключая сквозные промо-карточки в шапке/сайдбаре сайта
        let scopedHTML: String
        if let range = html.range(of: "b-sidelist") {
            let tail = html[range.lowerBound...]
            if let endRange = tail.range(of: "b-comments") ?? tail.range(of: "b-footer") {
                scopedHTML = String(tail[..<endRange.lowerBound])
            } else {
                scopedHTML = String(tail.prefix(32_000))
            }
        } else if html.contains("b-tophead") || html.contains("b-wrapper") {
            // На полной странице HDRezka без блока `b-sidelist` не захватываем сквозные промо-карточки сайта
            return []
        } else {
            scopedHTML = html
        }

        let items = parseCatalogItems(from: scopedHTML, baseURL: baseURL)
            .filter { $0.id != currentId }
        return Array(items.prefix(10))
    }

    /// Parses viewer reviews / comments (`b-comment`) with spoiler blocks (`.text_spoiler`), likes, and reply indent.
    public static func parseReviews(from html: String, limit: Int = 40) -> [TitleReview] {
        // Split strictly on `class="comments-tree-item` (NOT bare `comments-tree-item`, which also appears in `id="comments-tree-item-123"`)
        let blocks = html.components(separatedBy: "class=\"comments-tree-item")
        guard blocks.count > 1 else { return [] }

        var reviews: [TitleReview] = []
        var seenIds = Set<String>()

        for (idx, block) in blocks.dropFirst().prefix(limit).enumerated() {
            let slice = String(block.prefix(5000))
            let id = firstMatch(in: slice, pattern: #"data-id="(\d+)""#)
                ?? firstMatch(in: slice, pattern: #"comment-id-(\d+)"#)
                ?? "rev-\(idx)"
            guard !seenIds.contains(id) else { continue }

            let depth = firstMatch(in: slice, pattern: #"data-indent="(\d+)""#).flatMap(Int.init) ?? 0
            let author = firstMatch(in: slice, pattern: #"class="name"[^>]*>(.*?)</(?:span|a)>"#).map(cleanHTML)
                ?? "Зритель"
            let rawDate = firstMatch(in: slice, pattern: #"class="date"[^>]*>(.*?)</span>"#).map(cleanHTML) ?? ""
            let dateText = rawDate.replacingOccurrences(of: "оставлен ", with: "")

            guard let textRaw = extractCommentTextHTML(from: slice) else {
                continue
            }

            let parts = parseReviewTextParts(from: textRaw)
            let fullText = parts.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard fullText.count >= 2 else { continue }

            seenIds.insert(id)

            let likes = firstMatch(in: slice, pattern: #"data-likes_num="(\d+)""#).flatMap(Int.init)
                ?? firstMatch(in: slice, pattern: #"b-comment__likes_count[^>]*>\(?(\d+)\)?<"#).flatMap(Int.init)
                ?? 0

            let likeTag = firstMatch(in: slice, pattern: #"(<[^>]*b-comment__like_it[^>]*>)"#) ?? ""
            let isLiked = likeTag.contains("disabled") && !likeTag.contains("self-disabled")
            let canLike = !likeTag.isEmpty && !likeTag.contains("self-disabled") && !likeTag.contains("guest")

            reviews.append(TitleReview(
                id: id,
                author: author,
                dateText: dateText,
                text: fullText,
                parts: parts,
                likesCount: likes,
                isLiked: isLiked,
                canLike: canLike,
                depth: depth
            ))
        }
        return reviews
    }

    private static func extractCommentTextHTML(from slice: String) -> String? {
        guard let textRange = slice.range(of: #"class="text"[^>]*>"#, options: .regularExpression)
                ?? slice.range(of: #"class="message"[^>]*>"#, options: .regularExpression) else {
            return nil
        }
        let afterStart = slice[textRange.upperBound...]
        // Comment text ends right before `.actions`, `.b-comment__like`, or nested `<ol class="comments-tree-list">`
        let endMarkers = [
            #"<div[^>]*class="[^"]*actions"#,
            #"<span[^>]*class="[^"]*b-comment__like"#,
            #"<ol[^>]*class="[^"]*comments-tree-list"#,
            #"<div[^>]*class="[^"]*b-comment__quote"#
        ]
        var endIdx = afterStart.endIndex
        for marker in endMarkers {
            if let m = afterStart.range(of: marker, options: .regularExpression), m.lowerBound < endIdx {
                endIdx = m.lowerBound
            }
        }
        let raw = String(afterStart[..<endIdx])
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
    }

    private static func parseReviewTextParts(from rawHTML: String) -> [ReviewTextPart] {
        // Strip spoiler caption `<div class="title_spoiler">...</div>`
        let withoutTitle = rawHTML.replacingOccurrences(
            of: #"<(?:div|span)[^>]*class="[^"]*title_spoiler[^"]*"[^>]*>.*?</(?:div|span)>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        let spoilerPattern = #"<(?:div|span)[^>]*class="[^"]*text_spoiler[^"]*"[^>]*>(.*?)</(?:div|span)>"#
        guard let regex = cachedRegex(spoilerPattern) else {
            let clean = cleanHTMLPreservingNewlines(withoutTitle)
            return clean.isEmpty ? [] : [ReviewTextPart(text: clean, isSpoiler: false)]
        }

        let ns = withoutTitle as NSString
        let matches = regex.matches(in: withoutTitle, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty {
            let clean = cleanHTMLPreservingNewlines(withoutTitle)
            return clean.isEmpty ? [] : [ReviewTextPart(text: clean, isSpoiler: false)]
        }

        var parts: [ReviewTextPart] = []
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                let cleanBefore = cleanHTMLPreservingNewlines(before)
                if !cleanBefore.isEmpty {
                    parts.append(ReviewTextPart(text: cleanBefore, isSpoiler: false))
                }
            }
            if match.numberOfRanges >= 2 {
                let spoilerInner = ns.substring(with: match.range(at: 1))
                let cleanSpoiler = cleanHTMLPreservingNewlines(spoilerInner)
                if !cleanSpoiler.isEmpty {
                    parts.append(ReviewTextPart(text: cleanSpoiler, isSpoiler: true))
                }
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            let after = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
            let cleanAfter = cleanHTMLPreservingNewlines(after)
            if !cleanAfter.isEmpty {
                parts.append(ReviewTextPart(text: cleanAfter, isSpoiler: false))
            }
        }
        return parts
    }

    private static func cleanHTMLPreservingNewlines(_ raw: String) -> String {
        let withBreaks = raw
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</p>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        return withBreaks
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&laquo;", with: "«")
            .replacingOccurrences(of: "&raquo;", with: "»")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" *\n *"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Bookmark Folders, Site Rating, Dub Popularity, Franchise, Trailer & QuickInfo

    /// Parses `/favorites/` bookmark folder tabs (`.b-favorites_content__cats_list_item`).
    public static func parseBookmarkFolders(from html: String) -> [BookmarkFolder] {
        guard !AntiBotDetector.isChallengePage(html: html) else { return [] }
        let blocks = html.components(separatedBy: "b-favorites_content__cats_list_item")
        var folders: [BookmarkFolder] = []
        var seen = Set<String>()

        if blocks.count > 1 {
            for block in blocks.dropFirst() {
                let slice = String(block.prefix(700))
                guard let id = firstMatch(in: slice, pattern: #"data-cat_id="(\d+)""#),
                      !seen.contains(id) else {
                    continue
                }
                seen.insert(id)
                let name = firstMatch(in: slice, pattern: #"class="name"[^>]*>(.*?)</span>"#).map(cleanHTML)
                    ?? firstMatch(in: slice, pattern: #">([^<]+)<"#).map(cleanHTML)
                    ?? "Папка \(id)"
                let countStr = firstMatch(in: slice, pattern: #"num-holder[^>]*>(.*?)</(?:span|b)>"#).map(cleanHTML)
                let count = countStr.flatMap { Int($0.filter(\.isNumber)) }
                folders.append(BookmarkFolder(id: id, name: name.isEmpty ? "Папка \(id)" : name, count: count))
            }
        }

        if folders.isEmpty {
            return parseDetailBookmarkFolders(from: html).folders
        }
        return folders
    }

    /// Parses `#user-favorites-list` checkboxes on a title detail page.
    public static func parseDetailBookmarkFolders(from html: String) -> (folders: [BookmarkFolder], checkedIds: Set<String>) {
        guard html.contains("user-favorites-list") || html.contains("hd-label-row") else {
            return ([], [])
        }
        let rows = html.components(separatedBy: "hd-label-row")
        var folders: [BookmarkFolder] = []
        var checked = Set<String>()

        for row in rows.dropFirst() {
            let slice = String(row.prefix(800))
            guard let inputTag = firstMatch(in: slice, pattern: #"(<input[^>]+>)"#),
                  let id = firstMatch(in: inputTag, pattern: #"value="(\d+)""#) else {
                continue
            }
            var labelRaw = firstMatch(in: slice, pattern: #"<label[^>]*>(.*?)</label>"#) ?? ""
            let count = firstMatch(in: labelRaw, pattern: #"<small[^>]*>.*?<b>(\d+)</b>"#).flatMap(Int.init)
                ?? firstMatch(in: slice, pattern: #"<small[^>]*>.*?<b>(\d+)</b>"#).flatMap(Int.init)
            labelRaw = labelRaw.replacingOccurrences(of: #"<small[^>]*>.*?</small>"#, with: "", options: .regularExpression)
            let name = cleanHTML(labelRaw)
            folders.append(BookmarkFolder(id: id, name: name.isEmpty ? "Закладки" : name, count: count))
            if inputTag.contains("checked") {
                checked.insert(id)
            }
        }
        return (folders, checked)
    }

    /// Parses HDRezka's 10-star site rating (`.b-post__rating`).
    public static func parseSiteRating(from html: String) -> SiteRatingInfo? {
        guard let ratingIdx = html.range(of: "b-post__rating") else { return nil }
        let tail = String(html[ratingIdx.lowerBound...].prefix(1600))
        guard let numStr = firstMatch(in: tail, pattern: #"class="num"[^>]*>([0-9.,]+)<"#),
              let val = Double(numStr.replacingOccurrences(of: ",", with: ".")) else {
            return nil
        }
        let votesRaw = firstMatch(in: tail, pattern: #"class="votes"[^>]*>.*?<span>([\d\s]+)</span>"#) ?? "0"
        let votes = Int(votesRaw.filter(\.isNumber)) ?? 0
        let canVote = tail.contains("onclick=") && tail.contains("rate")
        return SiteRatingInfo(value: val, votes: votes, canVote: canVote)
    }

    /// Parses `.b-rgstats__help` tooltip table ("Не можешь выбрать озвучку?") with viewer % share per dubbing.
    public static func parseDubPopularity(from html: String) -> DubPopularityInfo? {
        guard let helpIdx = html.range(of: "b-rgstats__help") else { return nil }
        let windowStart = html.index(helpIdx.lowerBound, offsetBy: -120, limitedBy: html.startIndex) ?? html.startIndex
        let slice = String(html[windowStart...].prefix(6000))
        guard let rawAttr = firstMatch(in: slice, pattern: #"title="([^"]+)""#)
                ?? firstMatch(in: slice, pattern: #"title='([^']+)'"#) else {
            return nil
        }

        let unescaped = rawAttr
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")

        let title = firstMatch(in: unescaped, pattern: #"b-rgstats__title[^>]*>(.*?)</div>"#).map(cleanHTML)
            ?? "Популярность озвучек"
        let note = firstMatch(in: unescaped, pattern: #"b-rgstats__info[^>]*>(.*?)</div>"#).map(cleanHTML) ?? ""

        let itemBlocks = unescaped.components(separatedBy: "b-rgstats__list_item")
        var entries: [DubPopularityEntry] = []
        for item in itemBlocks.dropFirst() {
            guard let titleHTML = firstMatch(in: item, pattern: #"class="title"[^>]*>(.*?)</div>"#),
                  let countRaw = firstMatch(in: item, pattern: #"class="count"[^>]*>(.*?)</div>"#) else {
                continue
            }
            var name = cleanHTML(titleHTML)
            if let flag = firstMatch(in: titleHTML, pattern: #"<img[^>]+(?:title|alt)="([^"]+)""#),
               !name.lowercased().contains(flag.lowercased()) {
                name = name.isEmpty ? flag : "\(name) (\(flag))"
            }
            let numClean = countRaw
                .filter { $0.isNumber || $0 == "," || $0 == "." }
                .replacingOccurrences(of: ",", with: ".")
            if !name.isEmpty, let pct = Double(numClean) {
                entries.append(DubPopularityEntry(name: name, percent: pct))
            }
        }
        guard !entries.isEmpty else { return nil }
        return DubPopularityInfo(title: title.isEmpty ? "Популярность озвучек" : title, entries: entries, note: note)
    }

    /// Parses `.b-post__partcontent_item` rows ("Все части франшизы").
    public static func parseFranchise(from html: String, baseURL: URL) -> FranchiseInfo? {
        guard html.contains("b-post__partcontent_item") else { return nil }
        let heading = firstMatch(in: html, pattern: #"b-post__franchise_link_title[^>]*>(.*?)</"#).map(cleanHTML)
            ?? "Все части франшизы"
        let blocks = html.components(separatedBy: "b-post__partcontent_item")
        var parts: [FranchisePart] = []

        for block in blocks.dropFirst() {
            let slice = String(block.prefix(1200))
            let headAttrs = String(slice.prefix(160))
            let isCurrent = headAttrs.contains("current")
            let num = firstMatch(in: slice, pattern: #"class="td num[^"]*"[^>]*>(.*?)</div>"#).map(cleanHTML)
                ?? "\(parts.count + 1)"
            let partTitle = firstMatch(in: slice, pattern: #"class="td title[^"]*"[^>]*>(.*?)</div>"#).map(cleanHTML)
                ?? ""
            guard !partTitle.isEmpty else { continue }
            let year = firstMatch(in: slice, pattern: #"class="td year[^"]*"[^>]*>(.*?)</div>"#).map(cleanHTML) ?? ""
            let ratingRaw = firstMatch(in: slice, pattern: #"class="td rating[^"]*"[^>]*>(.*?)</div>"#).map(cleanHTML)
            let rating = (ratingRaw == nil || ratingRaw == "—" || ratingRaw?.isEmpty == true) ? nil : ratingRaw
            let rawHref = firstMatch(in: headAttrs, pattern: #"data-url="([^"]+)""#)
                ?? firstMatch(in: slice, pattern: #"class="td title[^"]*"[^>]*>.*?<a[^>]+href="([^"]+)""#)
            let url = isCurrent ? nil : rawHref.flatMap { resolveURL($0, baseURL: baseURL) }

            parts.append(FranchisePart(
                number: num,
                title: partTitle,
                year: year,
                rating: rating,
                pageURL: url,
                isCurrent: isCurrent
            ))
        }
        guard !parts.isEmpty else { return nil }
        return FranchiseInfo(title: heading.isEmpty ? "Все части франшизы" : heading, parts: parts)
    }

    public static func parseRankedLists(from html: String) -> [RankedListBadge] {
        let pattern = #"<h2>Входит в списки[^<]*</h2>\s*</td>\s*<td[^>]*>(.*?)</td>"#
        guard let cell = firstMatch(in: html, pattern: pattern) else { return [] }
        guard let regex = cachedRegex(#"<a[^>]*>(.*?)</a>(?:\s*\((\d+)\s*место\))?"#) else {
            return []
        }
        let ns = cell as NSString
        return regex.matches(in: cell, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges >= 2 else { return nil }
            let title = cleanHTML(ns.substring(with: match.range(at: 1)))
            guard !title.isEmpty else { return nil }
            var place: Int? = nil
            if match.numberOfRanges >= 3, match.range(at: 2).location != NSNotFound {
                place = Int(ns.substring(with: match.range(at: 2)))
            }
            return RankedListBadge(title: title, place: place)
        }
    }

    public static func parseCollectionNames(from html: String) -> [String] {
        let pattern = #"<h2>Из серии[^<]*</h2>\s*</td>\s*<td[^>]*>(.*?)</td>"#
        guard let cell = firstMatch(in: html, pattern: pattern) else { return [] }
        return allMatches(in: cell, pattern: #"<a[^>]*>(.*?)</a>"#).map(cleanHTML).filter { !$0.isEmpty }
    }

    public static func parseCollections(from html: String, baseURL: URL) -> [CollectionItem] {
        guard !AntiBotDetector.isChallengePage(html: html) else {
            return []
        }

        let blocks = html.components(separatedBy: "b-content__collections_item\"")
        guard blocks.count > 1 else { return [] }

        var items: [CollectionItem] = []
        items.reserveCapacity(blocks.count - 1)
        var seenIds = Set<String>()

        for block in blocks.dropFirst() {
            let slice = String(block.prefix(1600))
            guard let rawHref = firstMatch(in: slice, pattern: #"data-url="([^"]+)""#)
                    ?? firstMatch(in: slice, pattern: #"<a[^>]+href="([^"]+)""#),
                  let pageURL = resolveURL(rawHref, baseURL: baseURL) else {
                continue
            }

            let rawTitle = firstMatch(in: slice, pattern: #"class="title"[^>]*>(.*?)</a>"#)
                ?? firstMatch(in: slice, pattern: #"<a[^>]*>(.*?)</a>"#)
                ?? firstMatch(in: slice, pattern: #"alt="([^"]+)""#)
                ?? ""
            let title = cleanHTML(rawTitle)
            guard !title.isEmpty, !AntiBotDetector.isChallengePage(html: title) else { continue }

            let coverRaw = firstMatch(in: slice, pattern: #"<img[^>]+data-src="([^"]+)""#)
                ?? firstMatch(in: slice, pattern: #"<img[^>]+src="([^"]+)""#)
            let coverURL = coverRaw.flatMap { resolveURL($0, baseURL: baseURL) }

            let count = firstMatch(in: slice, pattern: #"class="num"[^>]*>\s*(\d+)\s*<"#)
                .flatMap(Int.init)

            let id = pageURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !id.isEmpty, seenIds.insert(id).inserted else { continue }

            items.append(CollectionItem(
                id: id,
                title: title,
                url: pageURL,
                coverURL: coverURL,
                count: count
            ))
        }
        return items
    }

    public static func parseCommentsAJAXHasNextPage(navigationHTML: String, currentPage: Int) -> Bool {
        if navigationHTML.contains("b-navigation__next") {
            return true
        }
        let nextStr = ">\(currentPage + 1)<"
        return navigationHTML.contains(nextStr)
    }

    public static func parseTrailerURL(fromCode code: String) -> URL? {
        guard let src = firstMatch(in: code, pattern: #"src="([^"]+)""#)
                ?? firstMatch(in: code, pattern: #"src='([^']+)'"#) else {
            return nil
        }
        var address = src
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("//") {
            address = "https:" + address
        }
        return URL(string: address)
    }

    public static func parseQuickInfo(from html: String) -> QuickPreviewInfo? {
        guard !AntiBotDetector.isChallengePage(html: html) else { return nil }
        let title = firstMatch(in: html, pattern: #"b-content__bubble_title[^>]*>(.*?)</div>"#).map(cleanHTML) ?? ""
        let ratingVal = firstMatch(in: html, pattern: #"b-content__bubble_rating[^>]*>.*?<b>(.*?)</b>"#).map(cleanHTML)
        let desc = firstMatch(in: html, pattern: #"b-content__bubble_text[^>]*>((?:(?!class="label").)*?)</div>"#).map(cleanHTML) ?? ""
        let kp = firstMatch(in: html, pattern: #"b-content__bubble_rates[^>]*>.*?class="kp"[^>]*>.*?<b>(.*?)</b>"#).map(cleanHTML)
        let imdb = firstMatch(in: html, pattern: #"b-content__bubble_rates[^>]*>.*?class="imdb"[^>]*>.*?<b>(.*?)</b>"#).map(cleanHTML)
        let genresBlock = firstMatch(in: html, pattern: #"Жанр:.*?</div>"#) ?? ""
        let genres = allMatches(in: genresBlock, pattern: #"<a[^>]*>(.*?)</a>"#).map(cleanHTML).filter { !$0.isEmpty }
        if title.isEmpty && desc.isEmpty { return nil }
        return QuickPreviewInfo(
            title: title,
            ratingText: ratingVal,
            description: desc,
            genres: genres,
            kpScore: kp,
            imdbScore: imdb
        )
    }

    public static func parseAccountNickname(from html: String) -> String? {
        let pattern = #"Никнейм</label>\s*<div[^>]*>(.*?)</div>"#
        if let raw = firstMatch(in: html, pattern: pattern) {
            let cleaned = cleanHTML(raw)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    /// Извлекает URL аватарки профиля HDRezka со страницы `/settings/` или шапки сайта.
    public static func parseAccountAvatarURL(from html: String, baseURL: URL) -> URL? {
        let patterns = [
            #"b-settings__avatar[^>]*>.*?<img[^>]+src="([^"]+)""#,
            #"b-tophead-(?:prem)?user[^>]*>.*?<img[^>]+src="([^"]+)""#,
            #"<img[^>]+src="([^"]*uploads/fotos/[^"]+)""#,
            #"<img[^>]+src="([^"]*avatars/[^"]+)""#
        ]
        for pattern in patterns {
            if let raw = firstMatch(in: html, pattern: pattern)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               !raw.contains("noavatar") {
                if raw.hasPrefix("//"), let url = URL(string: "https:\(raw)") {
                    return url
                }
                if let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL {
                    return url
                }
            }
        }
        return nil
    }

    /// Извлекает IMDb ID (`tt14115938`) со страницы HDRezka (из `/help/<base64>` ссылки в `.b-post__info_rates.imdb` либо прямой ссылки `imdb.com/title/tt...`).
    public static func parseIMDbTitleID(from html: String) -> String? {
        if let direct = firstMatch(in: html, pattern: #"imdb\.com/title/(tt\d+)"#) {
            return direct
        }
        if let href = firstMatch(in: html, pattern: #"b-post__info_rates\s+imdb[^>]*>.*?href="([^"]+)""#),
           let helpRange = href.range(of: "/help/") {
            var b64 = String(href[helpRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let rem = b64.count % 4
            if rem != 0 {
                b64 += String(repeating: "=", count: 4 - rem)
            }
            if let data = Data(base64Encoded: b64),
               let decoded = String(data: data, encoding: .utf8) {
                let unescaped = decoded.removingPercentEncoding ?? decoded
                if let tt = firstMatch(in: unescaped, pattern: #"(tt\d{6,10})"#) {
                    return tt
                }
            }
        }
        return nil
    }

    public static func parseKinopoiskTitleID(from html: String) -> Int? {
        if let direct = firstMatch(in: html, pattern: #"kinopoisk\.ru/(?:film|series)/(\d+)"#),
           let id = Int(direct) {
            return id
        }
        if let href = firstMatch(in: html, pattern: #"b-post__info_rates\s+kp[^>]*>.*?href="([^"]+)""#),
           let helpRange = href.range(of: "/help/") {
            var b64 = String(href[helpRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let rem = b64.count % 4
            if rem != 0 {
                b64 += String(repeating: "=", count: 4 - rem)
            }
            if let data = Data(base64Encoded: b64),
               let decoded = String(data: data, encoding: .utf8) {
                let unescaped = decoded.removingPercentEncoding ?? decoded
                if let digits = firstMatch(in: unescaped, pattern: #"/(?:film|series)/(\d+)"#),
                   let id = Int(digits) {
                    return id
                }
            }
        }
        return nil
    }

    /// Парсит кликабельных режиссёров и актёров (`itemprop="director"` / `itemprop="actor"`) со ссылками `/person/...`.
    public static func parsePersons(from html: String, baseURL: URL) -> [PersonCredit] {
        var result: [PersonCredit] = []
        var seen = Set<String>()

        func extract(itemprop: String, role: PersonCredit.Role) {
            let pattern = #"<span[^>]*itemprop="\#(itemprop)"[^>]*>(.*?)</span>\s*</a>\s*</span>|<span[^>]*itemprop="\#(itemprop)"[^>]*>(.*?)</span>"#
            // Более надёжный разбор по тегам `person-name-item` / `itemprop="..."`
            let blockPattern = #"<span[^>]*itemprop="\#(itemprop)"[^>]*>[\s\S]*?</a>\s*</span>"#
            guard let regex = cachedRegex(blockPattern) else { return }
            let ns = html as NSString
            let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            for m in matches {
                let chunk = ns.substring(with: m.range)
                guard let href = firstMatch(in: chunk, pattern: #"href="([^"]+)""#),
                      let rawName = firstMatch(in: chunk, pattern: #"<span[^>]*itemprop="name"[^>]*>(.*?)</span>"#)
                        ?? firstMatch(in: chunk, pattern: #"<a[^>]*>(.*?)</a>"#) else {
                    continue
                }
                let name = cleanHTML(rawName)
                guard !name.isEmpty, let url = resolveURL(href, baseURL: baseURL) else { continue }
                let dedupKey = "\(role.rawValue)|\(url.path.lowercased())"
                guard !seen.contains(dedupKey) else { continue }
                seen.insert(dedupKey)

                let photoStr = firstMatch(in: chunk, pattern: #"data-photo="([^"]+)""#)
                let photoURL: URL? = {
                    guard let photoStr, !photoStr.isEmpty, photoStr != "null", !photoStr.contains("no-photo") else { return nil }
                    return resolveURL(photoStr, baseURL: baseURL)
                }()

                result.append(PersonCredit(
                    id: "\(role.rawValue)-\(url.path)",
                    name: name,
                    role: role,
                    pageURL: url,
                    photoURL: photoURL
                ))
            }
            _ = pattern
        }

        extract(itemprop: "director", role: .director)
        extract(itemprop: "actor", role: .actor)
        return result
    }

    /// Парсит страницу персоны HDRezka (`/person/...`): фото, имя, карьеру и фильмографию.
    public static func parsePersonProfile(from html: String, pageURL: URL, baseURL: URL) -> PersonProfile {
        let name = firstMatch(in: html, pattern: #"<h1[^>]*>(.*?)</h1>"#).map(cleanHTML)
            ?? firstMatch(in: html, pattern: #"class="t1"[^>]*itemprop="name"[^>]*>(.*?)</div>"#).map(cleanHTML)
            ?? "Персона"
        let originalName = firstMatch(in: html, pattern: #"class="t2"[^>]*itemprop="alternateName"[^>]*>(.*?)</div>"#).map(cleanHTML)
            ?? firstMatch(in: html, pattern: #"class="b-post__origtitle"[^>]*>(.*?)</div>"#).map(cleanHTML)

        let rawPhoto = firstMatch(in: html, pattern: #"b-sidecover[^>]*>.*?<img[^>]*src="([^"]+)""#)
            ?? firstMatch(in: html, pattern: #"<img[^>]*itemprop="image"[^>]*src="([^"]+)""#)
        let photoURL: URL? = {
            guard let rawPhoto, !rawPhoto.isEmpty, !rawPhoto.contains("no-photo") else { return nil }
            return resolveURL(rawPhoto, baseURL: baseURL)
        }()

        let careerText = parseInfoTableRow(in: html, headerLabel: "Карьера")
        let birthDateText = parseInfoTableRow(in: html, headerLabel: "Дата рождения")

        let rawItems = parseCatalogItems(from: html, baseURL: baseURL)
        var seenIds = Set<String>()
        let uniqueItems = rawItems.filter { seenIds.insert($0.id).inserted }

        return PersonProfile(
            name: name.isEmpty ? "Персона" : name,
            originalName: (originalName?.isEmpty == false && originalName != name) ? originalName : nil,
            photoURL: photoURL,
            careerText: careerText,
            birthDateText: birthDateText,
            pageURL: pageURL,
            filmography: uniqueItems
        )
    }

    private static func parseInfoTableRow(in html: String, headerLabel: String) -> String? {
        let pattern = #"<h2>\#(NSRegularExpression.escapedPattern(for: headerLabel))[^<]*</h2>\s*</td>\s*<td[^>]*>(.*?)</td>"#
        guard let raw = firstMatch(in: html, pattern: pattern) else { return nil }
        let cleaned = cleanHTML(raw)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func parseInitialStream(from html: String) -> StreamBundle? {
        let streamsRaw = firstMatch(in: html, pattern: #""streams"\s*:\s*"([^"]+)""#)
            ?? firstMatch(in: html, pattern: #"'streams'\s*:\s*'([^']+)'"#)
        guard let streamsRaw, !streamsRaw.isEmpty else {
            return nil
        }
        let subtitlesRaw = firstMatch(in: html, pattern: #""subtitle"\s*:\s*"([^"]+)""#)
        let bundle = StreamDeobfuscator.parseStreams(from: streamsRaw, subtitlesRaw: subtitlesRaw)
        return bundle.sources.isEmpty ? nil : bundle
    }

    private static func parseRatingTuple(in html: String, classPrefix: String) -> RatingScore? {
        let pattern = #"b-post__info_rates\s+\#(classPrefix)[^>]*>.*?<span class="bold">([0-9]+\.[0-9]+)</span>(?:\s*<i>\(([\d\s]+)\)</i>)?"#
        guard let regex = cachedRegex(pattern) else {
            return nil
        }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2,
              let score = Double(ns.substring(with: match.range(at: 1))) else {
            return nil
        }
        var votes: Int? = nil
        if match.numberOfRanges >= 3, match.range(at: 2).location != NSNotFound {
            let digits = ns.substring(with: match.range(at: 2)).replacingOccurrences(of: " ", with: "")
            votes = Int(digits)
        }
        return RatingScore(value: score, votes: votes)
    }

    private static func parseMetaLine(_ text: String) -> (Int?, String?, [String]) {
        let parts = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var year: Int?
        var country: String?
        var genres: [String] = []

        for (index, part) in parts.enumerated() {
            if index == 0, let y = firstMatch(in: part, pattern: #"(\d{4})"#).flatMap(Int.init) {
                year = y
            } else if index == 1, !part.isEmpty {
                country = part
            } else if !part.isEmpty {
                genres.append(part)
            }
        }
        return (year, country, genres)
    }

    private static func resolveURL(_ raw: String, baseURL: URL) -> URL? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("http://") || cleaned.hasPrefix("https://") {
            return URL(string: cleaned)
        }
        if cleaned.hasPrefix("//") {
            return URL(string: "https:" + cleaned)
        }
        return URL(string: cleaned, relativeTo: baseURL)?.absoluteURL
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = cachedRegex(pattern) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2,
              match.range(at: 1).location != NSNotFound else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func allMatches(in text: String, pattern: String) -> [String] {
        guard let regex = cachedRegex(pattern) else {
            return []
        }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges >= 2, match.range(at: 1).location != NSNotFound else { return nil }
            return ns.substring(with: match.range(at: 1))
        }
    }

    public static func cleanHTML(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw
        if text.contains("<") {
            let fullRange = NSRange(location: 0, length: (text as NSString).length)
            text = htmlTagRegex.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: "")
        }
        if text.contains("&") {
            text = text
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#039;", with: "'")
                .replacingOccurrences(of: "&laquo;", with: "«")
                .replacingOccurrences(of: "&raquo;", with: "»")
                .replacingOccurrences(of: "&mdash;", with: "—")
                .replacingOccurrences(of: "&ndash;", with: "–")
        }
        let wsRange = NSRange(location: 0, length: (text as NSString).length)
        return multiWhitespaceRegex
            .stringByReplacingMatches(in: text, options: [], range: wsRange, withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
