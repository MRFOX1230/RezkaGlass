import Foundation
import Testing
@testable import RezkaCore

@Suite("HDRezka HTML Parser & Stream Deobfuscator")
struct HDRezkaParserTests {
    private let baseURL = URL(string: "https://rezka.ag")!

    @Test("Parses catalog cards with posters, metadata, and content types")
    func parseCatalogCards() {
        let html = """
        <div class="b-content__inline_items">
          <div class="b-content__inline_item" data-id="70421" data-url="https://rezka.ag/films/fiction/70421-dyuna-2024.html">
            <div class="b-content__inline_item-cover">
              <a href="https://rezka.ag/films/fiction/70421-dyuna-2024.html">
                <img src="/uploads/posters/dune2.jpg" alt="Дюна: Часть вторая" />
                <span class="cat films"><i class="entity">Фильм</i></span>
                <span class="info">4K</span>
              </a>
            </div>
            <div class="b-content__inline_item-link">
              <a href="https://rezka.ag/films/fiction/70421-dyuna-2024.html">Дюна: Часть вторая</a>
              <div>2024, США, Фантастика</div>
            </div>
          </div>
          <div class="b-content__inline_item" data-id="68112" data-url="/animation/adventures/68112-solo-leveling.html">
            <div class="b-content__inline_item-cover">
              <a href="/animation/adventures/68112-solo-leveling.html">
                <img src="https://static.hdrezka.ac/posters/solo.jpg" alt="Поднятие уровня в одиночку" />
                <span class="cat animation"><i class="entity">Аниме</i></span>
                <span class="info">2 сезон 13 серия</span>
              </a>
            </div>
            <div class="b-content__inline_item-link">
              <a href="/animation/adventures/68112-solo-leveling.html">Поднятие уровня в одиночку</a>
              <div>2024, Япония, Аниме</div>
            </div>
          </div>
        </div>
        """

        let items = HDRezkaHTMLParser.parseCatalogItems(from: html, baseURL: baseURL)
        #expect(items.count == 2)

        #expect(items[0].id == "70421")
        #expect(items[0].title == "Дюна: Часть вторая")
        #expect(items[0].year == 2024)
        #expect(items[0].country == "США")
        #expect(items[0].contentType == .movie)
        #expect(items[0].posterURL?.absoluteString == "https://rezka.ag/uploads/posters/dune2.jpg")
        #expect(items[0].statusBadge == "4K")

        #expect(items[1].id == "68112")
        #expect(items[1].contentType == .anime)
        #expect(items[1].statusBadge == "2 сезон 13 серия")
    }

    @Test("Распознаёт анонс ещё не вышедшего тайтла (с текстом и без плеера) и не путает с вышедшим тайтлом")
    func parseUnreleasedAnnouncement() {
        let announcementHTML = """
        <h1 itemprop="name">Кочевники Ноэля</h1>
        <div class="b-post__infolast">Фильм ещё не вышел — скоро в прокате</div>
        <div class="b-post__description_text">Рождественская мелодрама.</div>
        """
        let pageURL = URL(string: "https://rezka.ag/films/drama/95232-kocevniki-noelia.html")!
        let announcement = HDRezkaHTMLParser.parseDetailPage(from: announcementHTML, pageURL: pageURL, baseURL: baseURL)
        #expect(announcement.hasNoOnlineVideo)
        #expect(announcement.isUnreleased)
        #expect(announcement.statusText?.contains("ещё не вышел") == true)

        // Реальная страница-анонс HDRezka без b-post__infolast и без плеера/озвучек
        let currentYear = Calendar.current.component(.year, from: Date())
        let bareAnnouncementHTML = """
        <h1 itemprop="name">Леди Баг и Супер-Кот. Возвращение</h1>
        <a href="/year/\(currentYear)/">\(currentYear)</a>
        <div class="b-post__description_text">Скоро в кино.</div>
        """
        let bareAnnouncement = HDRezkaHTMLParser.parseDetailPage(from: bareAnnouncementHTML, pageURL: pageURL, baseURL: baseURL)
        #expect(bareAnnouncement.hasNoOnlineVideo)
        #expect(bareAnnouncement.isUnreleased)

        // Вышедший тайтл с плеером никогда не помечается как анонс, даже если в слогане есть «скоро»
        let releasedHTML = """
        <h1 itemprop="name">Разделение</h1>
        <div class="b-post__infolast">Онлайн в качестве 1080p</div>
        <tr><td class="l"><h2>Слоган</h2></td><td>«Скоро всё изменится»</td></tr>
        <script>sof.tv.initCDNMoviesEvents(95232, 111, false, false, false, false, {"streams":""});</script>
        <div class="b-post__description_text">Офисный триллер.</div>
        """
        let released = HDRezkaHTMLParser.parseDetailPage(from: releasedHTML, pageURL: pageURL, baseURL: baseURL)
        #expect(!released.hasNoOnlineVideo)
        #expect(!released.isUnreleased)
    }

    @Test("Parses rich detail page with metadata table, dubbings, schedule, recommendations, and reviews")
    func parseDetailPageWithRichBlocks() {
        let html = """
        <h1 itemprop="name">Разделение</h1>
        <div class="b-post__origtitle">Severance</div>
        <div class="b-sidecover"><img src="/uploads/severance.jpg" /></div>
        <table class="b-post__info">
          <tr><td class="l"><h2>Дата выхода:</h2></td><td>18 февраля 2022 года</td></tr>
          <tr><td class="l"><h2>Страна:</h2></td><td><a href="#">США</a></td></tr>
          <tr><td class="l"><h2>В качестве:</h2></td><td>1080p HD</td></tr>
          <tr><td class="l"><h2>Возраст:</h2></td><td>18+ только для взрослых</td></tr>
          <tr><td class="l"><h2>Время:</h2></td><td itemprop="duration">55 мин.</td></tr>
        </table>
        <span class="b-post__info_rates kp"><a href="#">Кинопоиск</a>: <span class="bold">8.3</span> <i>(185 000)</i></span>
        <span class="b-post__info_rates imdb"><a href="#">IMDb</a>: <span class="bold">8.7</span> <i>(295 400)</i></span>
        <span itemprop="genre">Триллер</span><span itemprop="genre">Фантастика</span>
        <div class="b-post__description_text">Марк руководит командой офисных работников.</div>
        <ul id="translators-list">
          <li class="b-translator__item active" data-translator_id="111">HDRezka Studio</li>
          <li class="b-translator__item" data-translator_id="238">Оригинал (+субтитры)</li>
        </ul>
        <ul class="b-simple_episodes__list">
          <li class="b-simple_episode__item" data-season_id="1" data-episode_id="1">Серия 1</li>
          <li class="b-simple_episode__item" data-season_id="1" data-episode_id="2">Серия 2</li>
          <li class="b-simple_episode__item" data-season_id="2" data-episode_id="1">Серия 1</li>
        </ul>
        <div class="b-post__schedule_block">
          <div class="title">1 сезон</div>
          <table>
            <tr>
              <td class="td-1">1 серия</td>
              <td class="td-2"><b>Хорошие новости об аде</b><span>Good News About Hell</span></td>
              <td class="td-4">18 фев 2022</td>
            </tr>
          </table>
        </div>
        <div class="b-content__inline_item" data-id="99111" data-url="/series/99111-silikonovaya-dolina.html">
          <div class="b-content__inline_item-cover"><a href="/series/99111-silikonovaya-dolina.html"><img src="/uploads/rec.jpg" /></a></div>
          <div class="b-content__inline_item-link"><a href="/series/99111-silikonovaya-dolina.html">Укрытие</a><div>2023, США, Фантастика</div></div>
        </div>
        <li class="comments-tree-item" data-id="501">
          <div class="b-comment">
            <span class="name">Алексей</span>
            <span class="date">вчера, 21:15</span>
            <div class="text"><div>Отличный сериал с напряжённой атмосферой!</div></div>
          </div>
        </li>
        """

        let pageURL = URL(string: "https://rezka.ag/series/thriller/54090-razdelenie.html")!
        let detail = HDRezkaHTMLParser.parseDetailPage(from: html, pageURL: pageURL, baseURL: baseURL)

        #expect(detail.item.id == "54090")
        #expect(detail.item.title == "Разделение")
        #expect(detail.item.originalTitle == "Severance")
        #expect(detail.releaseDateText == "18 февраля 2022 года")
        #expect(detail.qualityBadge == "1080p HD")
        #expect(detail.ageRating == "18+ только для взрослых")
        #expect(detail.durationText == "55 мин.")
        #expect(detail.item.embeddedRatings?.kinopoisk?.value == 8.3)
        #expect(detail.item.embeddedRatings?.imdb?.value == 8.7)
        #expect(detail.dubbings.count == 2)
        #expect(detail.seasons.count == 2)
        #expect(detail.releasedEpisodes.count == 1)
        #expect(detail.releasedEpisodes.first?.title == "Хорошие новости об аде")
        #expect(detail.recommendations.count == 1)
        #expect(detail.recommendations.first?.title == "Укрытие")
        #expect(detail.reviews.count == 1)
        #expect(detail.reviews.first?.author == "Алексей")
    }

    @Test("Parses Latest Series Updates feed")
    func parseSeriesUpdates() {
        let html = """
        <div class="b-seriesupdate__block">
          <div class="b-seriesupdate__block_date">Сегодня</div>
          <ul class="b-seriesupdate__block_list">
            <li class="b-seriesupdate__block_list_item">
              <span class="cell-1"><a class="b-seriesupdate__block_list_link" href="/series/thriller/54090-razdelenie.html">Разделение</a> <span class="season">(2 сезон)</span></span>
              <span class="cell-2">10 серия (HDRezka Studio)</span>
            </li>
          </ul>
        </div>
        """

        let updates = HDRezkaHTMLParser.parseSeriesUpdates(from: html, baseURL: baseURL)
        #expect(updates.count == 1)
        #expect(updates[0].titleId == "54090")
        #expect(updates[0].seasonNumber == 2)
        #expect(updates[0].episodeLabel == "10 серия")
        #expect(updates[0].dubbingName == "HDRezka Studio")
        #expect(updates[0].dateGroup == "Сегодня")
    }

    @Test("Deobfuscates JSON-escaped #h stream payload and resolves MP4-to-HLS fallback")
    func streamDeobfuscatorJSONEscapedAndFallback() {
        let plain = "[480p]https://cdn.example.com/480.mp4:hls:manifest.m3u8 or https://cdn.example.com/480.mp4,[1080p]https://cdn.example.com/1080.mp4:hls:manifest.m3u8 or https://cdn.example.com/1080.mp4"
        let b64 = plain.data(using: .utf8)!.base64EncodedString()
        let trash = "@#".data(using: .utf8)!.base64EncodedString()
        let mid = b64.index(b64.startIndex, offsetBy: 12)
        // Simulate JSON-escaped `\/\/_\/\/` inside HTML `<script>`
        let obfuscated = "#h" + String(b64[..<mid]) + "\\/\\/_\\/\\/" + trash + String(b64[mid...])

        let subs = "[Русский]https:\\/\\/cdn.example.com\\/ru.vtt,[English]https:\\/\\/cdn.example.com\\/en.vtt"
        let bundle = StreamDeobfuscator.parseStreams(from: obfuscated, subtitlesRaw: subs)

        #expect(bundle.sources.count == 2)
        #expect(bundle.sources.first?.quality == .q1080p)
        #expect(bundle.subtitles.count == 2)
        #expect(bundle.subtitles[0].language == "Русский")

        let primary = bundle.resolveURL(for: .q1080p)
        #expect(primary?.1.absoluteString == "https://cdn.example.com/1080.mp4")

        // Verify fallback URL switches cleanly to HLS if MP4 fails
        let fallback = bundle.fallbackURL(for: .q1080p, after: primary!.1)
        #expect(fallback?.absoluteString == "https://cdn.example.com/1080.mp4:hls:manifest.m3u8")
    }

    @Test("Diagnoses missing cookies on stream load failure and persists AppThemeMode")
    func streamFailureDiagnosisAndThemeConfig() async throws {
        let client = CatalogClient(
            config: MirrorConfig(baseURL: "https://rezka.ag", activeAccountId: "guest_diag"),
            credentialStore: InMemoryCredentialStore()
        )
        let diag = await client.diagnoseStreamFailure(streamURL: nil, mpvError: "loading failed")
        #expect(diag.hasSessionCookies == false)
        #expect(diag.mirrorHost == "rezka.ag")

        var cfg = AppConfig()
        cfg.appearance.themeMode = .lightClean
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
        #expect(decoded.appearance.themeMode == .lightClean)
    }

    @Test("Parses HDRezka /continue/ server watch history (b-videosaves__list_item)")
    func parseServerWatchHistoryFromContinuePage() {
        let html = """
        <div class="b-videosaves__list">
          <div class="b-videosaves__list_item">
            <div class="td date">Дата</div>
            <div class="td title">Название</div>
            <div class="td info">Информация</div>
          </div>
          <div class="b-videosaves__list_item" id="videosave-991234" data-id="991234">
            <div class="td date">сегодня, 22:45</div>
            <div class="td title">
              <a href="https://rezka.ag/series/thriller/54090-razdelenie-2022-latest.html" data-id="54090" data-cover_url="https://static.hdrezka.ac/i/2022/2/18/severance.jpg">Разделение</a>
              <small>(2022, США, Сериалы)</small>
            </div>
            <div class="td info">
              2 сезон 7 серия <span>(HDRezka Studio)</span>
              <a href="#" class="continue">смотреть</a>
            </div>
          </div>
          <div class="b-videosaves__list_item" id="videosave-991200">
            <div class="td date">вчера, 19:10</div>
            <div class="td title">
              <a href="/films/fiction/70421-dyuna-chast-vtoraya-2024.html">Дюна: Часть вторая (2024)</a>
            </div>
            <div class="td info">Фильм (Дубляж)</div>
          </div>
        </div>
        """

        let entries = HDRezkaHTMLParser.parseWatchHistory(from: html, baseURL: baseURL)
        #expect(entries.count == 2)

        #expect(entries[0].item.id == "54090")
        #expect(entries[0].item.title == "Разделение")
        #expect(entries[0].item.year == 2022)
        #expect(entries[0].item.posterURL?.absoluteString == "https://static.hdrezka.ac/i/2022/2/18/severance.jpg")
        #expect(entries[0].season == 2)
        #expect(entries[0].episode == 7)
        #expect(entries[0].dubbingName == "HDRezka Studio")
        #expect(entries[0].watchDateText == "сегодня, 22:45")

        #expect(entries[1].item.id == "70421")
        #expect(entries[1].item.title == "Дюна: Часть вторая")
        #expect(entries[1].item.year == 2024)
        #expect(entries[1].dubbingName == "Дубляж")
    }

    @Test("StreamBundle exposes only actually available qualities and never offers 4K when max is 1080p Ultra")
    func streamBundleAvailableQualitiesCappedAtRealMax() {
        let raw = "[360p]https://cdn.example.com/360.mp4,[720p]https://cdn.example.com/720.mp4,[1080p]https://cdn.example.com/1080.mp4,[1080p Ultra]https://cdn.example.com/1080u.mp4"
        let bundle = StreamDeobfuscator.parseStreams(from: raw)

        #expect(bundle.availableQualities == [.auto, .q1080pUltra, .q1080p, .q720p, .q360p])
        #expect(!bundle.availableQualities.contains(.q2160p))
        #expect(!bundle.availableQualities.contains(.q480p))
        #expect(bundle.maxAvailableQuality == .q1080pUltra)
        #expect(bundle.effectiveQuality(for: .q2160p) == .q1080pUltra)
    }

    @Test("Parses order-independent dubbing attributes, active translator, ctrl_favs, and cartoon series vs anime movie")
    func orderIndependentDubbingsAndMovieVsSeriesDetection() throws {
        // Cartoon series in `/cartoons/` where `data-translator_id` comes BEFORE `class` and 2nd track is `.active`
        let cartoonSeriesHTML = """
        <h1 itemprop="name">Червен и Крикуша</h1>
        <input type="hidden" id="ctrl_favs" value="a1b2c3d4-favs-token" />
        <ul id="translators-list">
          <li data-translator_id="56" data-camrip="0" data-ads="0" class="b-translator__item" title="Дубляж">Дубляж</li>
          <li data-translator_id="111" class="b-translator__item active">HDRezka Studio</li>
        </ul>
        <ul class="b-simple_episodes__list">
          <li class="b-simple_episode__item" data-season_id="1" data-episode_id="1">Серия 1</li>
        </ul>
        <script>sof.tv.initCDNSeriesEvents(88001, 111, 1, 1, false, 'rezka.ag', false, {'streams':''});</script>
        """
        let cartoonURL = URL(string: "https://rezka.ag/cartoons/comedy/88001-cherven.html")!
        let seriesDetail = HDRezkaHTMLParser.parseDetailPage(from: cartoonSeriesHTML, pageURL: cartoonURL, baseURL: baseURL)

        #expect(seriesDetail.dubbings.count == 2)
        #expect(seriesDetail.activeDubbingId == "111")
        #expect(seriesDetail.favsToken == "a1b2c3d4-favs-token")
        #expect(seriesDetail.isSeriesPlayer == true)

        // Anime feature film in `/animation/` (no episodes, initCDNMoviesEvents -> must use `get_movie`, NOT `get_stream`)
        let animeMovieHTML = """
        <h1 itemprop="name">Кейпоп-охотницы на демонов</h1>
        <input type="hidden" id="ctrl_favs" value="movie-favs-99" />
        <ul id="translators-list">
          <li title="Дубляж" data-ads="0" data-camrip="0" data-director="1" data-translator_id="56" class="b-translator__item active">Дубляж</li>
          <li data-translator_id="238" class="b-translator__item">Оригинал (+субтитры)</li>
        </ul>
        <script>sof.tv.initCDNMoviesEvents(77555, 56, 0, 0, 1, 'rezka.ag', false, {'streams':''});</script>
        """
        let movieURL = URL(string: "https://rezka.ag/animation/fantasy/77555-kpop.html")!
        let movieDetail = HDRezkaHTMLParser.parseDetailPage(from: animeMovieHTML, pageURL: movieURL, baseURL: baseURL)

        #expect(movieDetail.isSeriesPlayer == false)
        #expect(movieDetail.dubbings.count == 2)
        #expect(movieDetail.dubbings[0].isDirector == true)
        #expect(movieDetail.activeDubbingId == "56")
        #expect(movieDetail.favsToken == "movie-favs-99")

        // Verify zero-popup local session store saves & loads with 0600 permissions
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("rezka-session-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = KeychainStore(fileURL: tempFile)
        try store.save(value: "dle_user_id=42; dle_password=hash", account: "test@rezka.ag")

        let reloaded = KeychainStore(fileURL: tempFile)
        #expect(try reloaded.load(account: "test@rezka.ag") == "dle_user_id=42; dle_password=hash")
    }

    @Test("Multi-CDN failover keeps 1080p Ultra on backup CDN without downgrading, and parses 2K/4K Premium tiers")
    func multiCDNFailoverPreserves1080pUltraAndParses2K4K() {
        let raw = """
        [720p]https://voidviral.org/ep1/720.mp4:hls:manifest.m3u8 or https://stream.voidboost.one/ep1/720.mp4:hls:manifest.m3u8 or https://voidviral.org/ep1/720.mp4 or https://stream.voidboost.one/ep1/720.mp4,[1080p]https://voidviral.org/ep1/1080.mp4 or https://stream.voidboost.one/ep1/1080.mp4,[<span>1080p</span> Ultra]https://voidviral.org/ep1/1080u.mp4:hls:manifest.m3u8 or https://stream.voidboost.one/ep1/1080u.mp4:hls:manifest.m3u8 or https://voidviral.org/ep1/1080u.mp4 or https://stream.voidboost.one/ep1/1080u.mp4
        """
        let bundle = StreamDeobfuscator.parseStreams(from: raw)

        #expect(bundle.maxAvailableQuality == .q1080pUltra)
        let ultraSource = bundle.sources.first(where: { $0.quality == .q1080pUltra })
        #expect(ultraSource?.mp4URLs.count == 2)
        #expect(ultraSource?.hlsURLs.count == 2)
        #expect(ultraSource?.allCandidateURLs.count == 4)

        // Default `.auto` resolves to `1080p Ultra` primary MP4
        let initial = bundle.resolveURL(for: .auto)
        #expect(initial?.0 == .q1080pUltra)
        #expect(initial?.1.absoluteString == "https://voidviral.org/ep1/1080u.mp4")

        // If `voidviral.org` resets TLS, failover switches to `stream.voidboost.one` 1080p Ultra MP4 (NOT 1080p/720p!)
        let firstFail = Set([initial!.1])
        let secondTry = bundle.fallbackURL(for: .auto, avoiding: firstFail)
        #expect(secondTry?.absoluteString == "https://stream.voidboost.one/ep1/1080u.mp4")

        // Subsequent `.auto` resolution with `preferringHost: "stream.voidboost.one"` picks healthy CDN immediately
        let healthyDirect = bundle.resolveURL(for: .auto, preferringHost: "stream.voidboost.one")
        #expect(healthyDirect?.0 == .q1080pUltra)
        #expect(healthyDirect?.1.absoluteString == "https://stream.voidboost.one/ep1/1080u.mp4")

        // Verify 2K (1440p) and 4K Ultra Premium tiers parse and rank properly
        let raw4K = "[1080p Ultra]https://cdn.example.com/1080u.mp4,[2K]https://cdn.example.com/1440.mp4,[4K]https://cdn.example.com/2160.mp4,[4K Ultra]https://cdn.example.com/2160u.mp4"
        let bundle4K = StreamDeobfuscator.parseStreams(from: raw4K)
        #expect(bundle4K.availableQualities == [.auto, .q2160pUltra, .q2160p, .q1440p, .q1080pUltra])
        #expect(bundle4K.maxAvailableQuality == .q2160pUltra)
        #expect(AppConfig().player.preferredQuality == .auto)
    }

    @Test("Parses HDRezka_macOS ported features: mirror normalization, bookmark folders, 10-star rating, dub popularity, franchise, spoilers & trailer")
    func parsesPortedHDRezkaMacOSFeatures() {
        // 1. Bare domain normalization (like `Mirror.normalize` in HDRezka_macOS)
        #expect(MirrorConfig.normalizeMirrorURLString("rezka.fi") == "https://rezka.fi")
        #expect(MirrorConfig.normalizeMirrorURLString("https://rezka.ag/films/drama/") == "https://rezka.ag")
        #expect(MirrorConfig.displayHost(of: "https://hdrezka.ag/") == "hdrezka.ag")

        // 2. Bookmark folders on `/favorites/`
        let favHTML = """
        <div class="b-favorites_content__cats_list">
          <div class="b-favorites_content__cats_list_item" data-cat_id="101"><span class="name">Смотрю</span><span class="num-holder">(14)</span></div>
          <div class="b-favorites_content__cats_list_item" data-cat_id="102"><span class="name">Буду смотреть</span><span class="num-holder">(28)</span></div>
        </div>
        """
        let folders = HDRezkaHTMLParser.parseBookmarkFolders(from: favHTML)
        #expect(folders.count == 2)
        #expect(folders[0].id == "101")
        #expect(folders[0].name == "Смотрю")
        #expect(folders[0].count == 14)

        // 3. Rich detail page with 10-star site rating, dub popularity tooltip, franchise, trailer, detail folders & spoiler reviews
        let richHTML = """
        <div class="b-tophead-premuser">Premium 29 дн.</div>
        <h1 itemprop="name">Дюна: Часть вторая</h1>
        <div class="b-post__rating">
          <div class="b-post__rating_wrapper"><a href="#" onclick="rate(70421, 10); return false;">10</a></div>
          <span class="num">8.64</span>
          <span class="votes"><span>4 812</span></span>
        </div>
        <table class="b-post__info">
          <tr><td><h2>Входит в списки:</h2></td><td><a href="/films/best/2024/">Лучшие фильмы 2024</a> (2 место)</td></tr>
          <tr><td><h2>Из серии:</h2></td><td><a href="/collections/sci-fi/">Эпическая фантастика</a></td></tr>
        </table>
        <a class="b-sidelinks__link show-trailer" href="#">Смотреть трейлер</a>
        <div id="user-favorites-holder">
          <div id="user-favorites-list">
            <div class="hd-label-row"><input type="checkbox" value="101" checked="checked" /><label>Смотрю <small>(<b>14</b>)</small></label></div>
            <div class="hd-label-row"><input type="checkbox" value="102" /><label>Буду смотреть <small>(<b>28</b>)</small></label></div>
          </div>
        </div>
        <ul id="translators-list">
          <li class="b-translator__item b-prem_translator active" data-translator_id="111">HDRezka Studio</li>
          <li class="b-translator__item" data-translator_id="56">Дубляж</li>
        </ul>
        <span class="b-rgstats__help" title="&lt;div class=&quot;b-rgstats__title&quot;&gt;Популярность озвучек&lt;/div&gt;&lt;div class=&quot;b-rgstats__list_item&quot;&gt;&lt;div class=&quot;inner&quot;&gt;&lt;div class=&quot;title&quot;&gt;HDRezka Studio&lt;/div&gt;&lt;div class=&quot;count&quot;&gt;68,4%&lt;/div&gt;&lt;/div&gt;&lt;/div&gt;&lt;div class=&quot;b-rgstats__list_item&quot;&gt;&lt;div class=&quot;inner&quot;&gt;&lt;div class=&quot;title&quot;&gt;Дубляж&lt;/div&gt;&lt;div class=&quot;count&quot;&gt;31,6%&lt;/div&gt;&lt;/div&gt;&lt;/div&gt;"></span>
        <div class="b-post__franchise_link_title">Все части франшизы «Дюна»</div>
        <div class="b-post__partcontent_item current">
          <div class="td num">2</div><div class="td title">Дюна: Часть вторая</div><div class="td year">2024</div><div class="td rating">8.6</div>
        </div>
        <div class="b-post__partcontent_item" data-url="/films/fiction/41001-dyuna-2021.html">
          <div class="td num">1</div><div class="td title"><a href="/films/fiction/41001-dyuna-2021.html">Дюна</a></div><div class="td year">2021</div><div class="td rating">8.1</div>
        </div>
        <li class="comments-tree-item" data-id="901" data-indent="0">
          <div class="b-comment">
            <span class="name">Мария</span>
            <span class="date">оставлен сегодня, 18:30</span>
            <div class="text"><div>Визуал потрясающий! <div class="title_spoiler">спойлер</div><div class="text_spoiler">Финальная дуэль снята невероятно.</div> Всем советую!</div></div>
            <span class="b-comment__like_it" data-likes_num="19"></span>
          </div>
        </li>
        """

        let pageURL = URL(string: "https://rezka.ag/films/fiction/70421-dyuna-2024.html")!
        let detail = HDRezkaHTMLParser.parseDetailPage(from: richHTML, pageURL: pageURL, baseURL: baseURL)

        #expect(detail.isPremiumAccountDetected == true)
        #expect(detail.hasTrailer == true)
        #expect(detail.siteRating?.value == 8.64)
        #expect(detail.siteRating?.votes == 4812)
        #expect(detail.siteRating?.canVote == true)
        #expect(detail.rankedLists.first?.title == "Лучшие фильмы 2024")
        #expect(detail.rankedLists.first?.place == 2)
        #expect(detail.collectionNames == ["Эпическая фантастика"])
        #expect(detail.bookmarkFolders.count == 2)
        #expect(detail.bookmarkedFolderIds.contains("101"))
        #expect(detail.dubPopularity?.entries.count == 2)
        #expect(detail.dubPopularity?.entries.first?.percent == 68.4)
        #expect(detail.franchise?.parts.count == 2)
        #expect(detail.franchise?.parts[0].isCurrent == true)
        #expect(detail.franchise?.parts[1].pageURL?.absoluteString == "https://rezka.ag/films/fiction/41001-dyuna-2021.html")
        #expect(detail.reviews.count == 1)
        #expect(detail.reviews[0].hasSpoiler == true)
        #expect(detail.reviews[0].likesCount == 19)
        #expect(detail.reviews[0].parts.filter(\.isSpoiler).first?.text == "Финальная дуэль снята невероятно.")

        // 4. Trailer embed iframe extraction
        let trailerCode = #"<iframe width="640" height="360" src="https:\/\/www.youtube.com\/embed\/Way9Dexny3w?autoplay=1" frameborder="0"></iframe>"#
        #expect(HDRezkaHTMLParser.parseTrailerURL(fromCode: trailerCode)?.absoluteString == "https://www.youtube.com/embed/Way9Dexny3w?autoplay=1")

        // 5. Real `ajax/get_comments/` HTML where `id="comments-tree-item-..."` precedes `class="comments-tree-item"`
        let ajaxCommentsHTML = """
        <ol class="comments-tree-list">
          <li id="comments-tree-item-6202373" class="comments-tree-item" data-id="6202373" data-indent="0">
            <div id='comment-id-6202373'><div class="b-comment clearfix">
              <div class="message">
                <div class="info"><span class="name">Dreifger</span>, <span class="date">оставлен 1 декабря 2026 10:58</span></div>
                <div class="text"><div id='comm-id-6202373'>Забавная анимка, отличный сериал!</div></div>
                <div class="actions"><span data-likes_num="5" class="show-likes-comment b-comment__like_it" data-comment_id="6202373"><i>Поддерживаю!</i></span></div>
              </div>
            </div></div>
          </li>
        </ol>
        """
        let ajaxParsed = HDRezkaHTMLParser.parseReviews(from: ajaxCommentsHTML)
        #expect(ajaxParsed.count == 1)
        #expect(ajaxParsed[0].id == "6202373")
        #expect(ajaxParsed[0].author == "Dreifger")
        #expect(ajaxParsed[0].text == "Забавная анимка, отличный сериал!")
        #expect(ajaxParsed[0].likesCount == 5)

        // 6. IMDb ID decoding from HDRezka `/help/<base64>` link + IMDb `__NEXT_DATA__` MoreLikeThis parsing
        let imdbLinkHTML = #"<span class="b-post__info_rates imdb"><a href="/help/aHR0cHMlM0ElMkYlMkZ3d3cuaW1kYi5jb20lMkZ0aXRsZSUyRnR0MTQxMTU5MzglMkY=/">IMDb</a></span>"#
        #expect(HDRezkaHTMLParser.parseIMDbTitleID(from: imdbLinkHTML) == "tt14115938")

        let imdbNextDataHTML = """
        <html><head><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"mainColumnData":{"moreLikeThisTitles":{"edges":[{"node":{"id":"tt13293588","titleText":{"text":"Реинкарнация безработного"},"originalTitleText":{"text":"Mushoku Tensei"},"releaseYear":{"year":2021},"ratingsSummary":{"aggregateRating":8.3},"primaryImage":{"url":"https://m.media-amazon.com/images/M/sample._V1_.jpg"}}}]}}}}}</script></head></html>
        """
        let recs = IMDbRecommendationsService.parseMoreLikeThis(fromHTML: imdbNextDataHTML)
        #expect(recs.count == 1)
        #expect(recs[0].id == "tt13293588")
        #expect(recs[0].title == "Реинкарнация безработного")
        #expect(recs[0].originalTitle == "Mushoku Tensei")
        #expect(recs[0].year == 2021)
        #expect(recs[0].rating == 8.3)
        #expect(recs[0].posterURL?.absoluteString == "https://m.media-amazon.com/images/M/sample._V1_QL75_UX360_.jpg")
    }

    @Test("Parses HDRezka /collections/ cards with cover, title, URL and count")
    func parsesCollectionsList() {
        let baseURL = URL(string: "https://rezka.fi")!
        let html = """
        <div class="b-content__collections_list clearfix">
          <div class="b-content__collections_item" data-url="https://rezka.fi/collections/1452-anime-2027/">
            <img class="cover" src="https://static.hdrezka.ac/i/2027/anime.jpg" alt="Аниме 2027 года" />
            <div class="title_layer"><a class="title" href="https://rezka.fi/collections/1452-anime-2027/">Аниме 2027 года</a></div>
            <div class="num">1</div>
          </div>
          <div class="b-content__collections_item" data-url="/collections/980-films-agatha-christie/">
            <img class="cover" data-src="/i/agatha.jpg" alt="Экранизации произведений Агаты Кристи" />
            <div class="title_layer"><a class="title" href="/collections/980-films-agatha-christie/">Экранизации произведений Агаты Кристи</a></div>
            <div class="num">47</div>
          </div>
        </div>
        """
        let collections = HDRezkaHTMLParser.parseCollections(from: html, baseURL: baseURL)
        #expect(collections.count == 2)
        #expect(collections[0].title == "Аниме 2027 года")
        #expect(collections[0].count == 1)
        #expect(collections[0].url.absoluteString == "https://rezka.fi/collections/1452-anime-2027/")
        #expect(collections[0].coverURL?.absoluteString == "https://static.hdrezka.ac/i/2027/anime.jpg")
        #expect(collections[1].title == "Экранизации произведений Агаты Кристи")
        #expect(collections[1].count == 47)
        #expect(collections[1].url.absoluteString == "https://rezka.fi/collections/980-films-agatha-christie/")
        #expect(collections[1].coverURL?.absoluteString == "https://rezka.fi/i/agatha.jpg")
    }

    @Test("Extracts exact HDRezka genre slugs from HTML links and resolves Russian genre titles")
    func parsesGenreSlugsAndResolvesTitles() {
        let html = """
        <tr>
          <td class="l"><h2>Жанр:</h2></td>
          <td>
            <a href="https://hdrezka.mn/animation/"><span itemprop="genre">Аниме</span></a>,
            <a href="https://hdrezka.mn/animation/comedy/"><span itemprop="genre">Комедия</span></a>,
            <a href="/animation/everyday/"><span itemprop="genre">Повседневность</span></a>,
            <a href="https://hdrezka.mn/animation/school/"><span itemprop="genre">Школа</span></a>
          </td>
        </tr>
        """
        let slugs = HDRezkaHTMLParser.parseGenreSlugs(from: html)
        #expect(slugs["аниме"] == nil) // `/animation/` — категория, не жанр
        #expect(slugs["комедия"] == "comedy")
        #expect(slugs["повседневность"] == "everyday")
        #expect(slugs["школа"] == "school")

        #expect(GenreOption.resolveSlug(forRussianTitle: "Комедия", contentType: .anime) == "comedy")
        #expect(GenreOption.resolveSlug(forRussianTitle: "Повседневность", contentType: .anime) == "everyday")
        #expect(GenreOption.resolveSlug(forRussianTitle: "Фантастика", contentType: .movie) == "fiction")
        #expect(GenreOption.resolveSlug(forRussianTitle: "Мелодрама", contentType: .movie) == "melodrama")
        #expect(GenreOption.resolveSlug(forRussianTitle: "Мелодрама", contentType: .anime) == "romance")
        #expect(GenreOption.resolveSlug(forRussianTitle: "Сёнэн", contentType: .anime) == "shounen")
    }

    @Test("Parses HDRezka ajax search suggestions with originalTitle aliases, year range and rating")
    func parsesAjaxSearchSuggestionsWithOriginalTitles() {
        let baseURL = URL(string: "https://hdrezka.mn")!
        let html = """
        <ul class="b-search__section_list">
          <li><a href="https://hdrezka.mn/animation/adventures/36797-reinkarnaciya-bezrabotnogo-tv-1-2021.html"><span class="enty">Реинкарнация безработного [ТВ-1]</span> (Mushoku Tensei: Isekai Ittara Honki Dasu / Mushoku Tensei: Jobless Reincarnation, аниме, 2021)<span class="rating"><i class="hd-tooltip rating-green-string">8.24</i></span></a></li>
          <li><a href="https://hdrezka.mn/animation/adventures/90825-reinkarnaciya-bezrabotnogo-tv-3-2026.html"><span class="enty">Реинкарнация безработного [ТВ-3]</span> (Mushoku Tensei: Isekai Ittara Honki Dasu 3 / Mushoku Tensei: Jobless Reincarnation 3, аниме, 2026 - ...)<span class="rating"><i>8.12</i></span></a></li>
          <li><a href="https://hdrezka.mn/films/crime/100-brat-1997.html"><span class="enty">Брат</span> (фильм, 1997)</a></li>
        </ul>
        """
        let items = HDRezkaHTMLParser.parseSearchSuggestions(from: html, baseURL: baseURL)
        #expect(items.count == 3)
        #expect(items[0].id == "36797")
        #expect(items[0].year == 2021)
        #expect(items[0].originalTitle == "Mushoku Tensei: Isekai Ittara Honki Dasu / Mushoku Tensei: Jobless Reincarnation")
        #expect(items[0].embeddedRatings?.kinopoisk?.value == 8.24)
        #expect(items[1].id == "90825")
        #expect(items[1].year == 2026)
        #expect(items[1].originalTitle?.contains("Jobless Reincarnation 3") == true)
        #expect(items[2].id == "100")
        #expect(items[2].year == 1997)
        #expect(items[2].originalTitle == nil)
    }
}
