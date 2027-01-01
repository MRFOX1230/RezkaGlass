import Foundation
import Testing
@testable import RezkaCore

@Suite("Изоляция (аккаунт, зеркало), антибот и очередь прогресса")
struct WatchProgressAndScopeTests {

    @Test("Изолирует ключи Keychain и директории хранения по паре (аккаунт, зеркало)")
    func accountMirrorScopeIsolation() {
        let s1 = AccountMirrorScope(accountId: "user_a", mirrorString: "https://rezka.ag")
        let s2 = AccountMirrorScope(accountId: "user_a", mirrorString: "https://hdrezka.co")
        let s3 = AccountMirrorScope(accountId: "user_b", mirrorString: "https://rezka.ag")
        let s1www = AccountMirrorScope(accountId: "User_A", mirrorString: "https://www.rezka.ag/")

        #expect(s1 == s1www)
        #expect(s1.keychainCookieAccount == s1www.keychainCookieAccount)
        #expect(s1.keychainCookieAccount != s2.keychainCookieAccount)
        #expect(s1.keychainCookieAccount != s3.keychainCookieAccount)
        #expect(s1.storageDirectoryName != s2.storageDirectoryName)
        #expect(s1.storageDirectoryName != s3.storageDirectoryName)
    }

    @Test("Дедуплицирует офлайн-очередь прогресса и сохраняет при сбое сети")
    func progressQueueDeduplicationAndOfflineFlush() async {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("rezkaglass-progress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let scope = AccountMirrorScope(accountId: "tester", mirrorString: "https://rezka.ag")
        let store = WatchProgressStore(scope: scope, baseDirectory: tempBase)
        let pageURL = URL(string: "https://rezka.ag/series/54090-razdelenie.html")!
        let t0 = Date()

        // Два обновления для одного (тайтл, сезон, серия, озвучка) -> дедупликация, побеждает последнее
        await store.saveProgress(WatchProgressRecord(
            titleId: "54090", title: "Разделение", contentType: .series, pageURL: pageURL,
            season: 2, episode: 3, dubbingId: "111", positionSeconds: 120, durationSeconds: 3000, updatedAt: t0
        ))
        await store.saveProgress(WatchProgressRecord(
            titleId: "54090", title: "Разделение", contentType: .series, pageURL: pageURL,
            season: 2, episode: 3, dubbingId: "111", positionSeconds: 455, durationSeconds: 3000, updatedAt: t0.addingTimeInterval(30)
        ))

        let queued = await store.pendingSyncItems()
        #expect(queued.count == 1)
        #expect(queued.first?.positionSeconds == 455)

        // Имитация сбоя сети: запись остаётся в очереди
        let failedFlush = await store.flushPendingSync { _ in
            throw URLError(.notConnectedToInternet)
        }
        #expect(failedFlush == 0)
        #expect(await store.pendingSyncItems().count == 1)

        // Сеть вернулась: очередь очищается
        let okFlush = await store.flushPendingSync { _ in }
        #expect(okFlush == 1)
        #expect(await store.pendingSyncItems().isEmpty)
    }

    @Test("Фильтрует завершённые с полки «Продолжить просмотр» и откатывает позицию на -5с")
    func continueWatchingAutoHideAndRollback() async {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("rezkaglass-cw-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let scope = AccountMirrorScope(accountId: "tester", mirrorString: "https://rezka.ag")
        let store = WatchProgressStore(scope: scope, baseDirectory: tempBase)
        let url1 = URL(string: "https://rezka.ag/films/1-movie.html")!
        let url2 = URL(string: "https://rezka.ag/films/2-done.html")!

        // В процессе просмотра (500 / 3600 с)
        let activeRec = WatchProgressRecord(
            titleId: "1", title: "Дюна: Часть вторая", contentType: .movie, pageURL: url1,
            positionSeconds: 500, durationSeconds: 3600
        )
        // Завершённый фильм (3560 / 3600 с -> 98.8% >= 92%)
        let doneRec = WatchProgressRecord(
            titleId: "2", title: "Интерстеллар", contentType: .movie, pageURL: url2,
            positionSeconds: 3560, durationSeconds: 3600
        )

        await store.saveProgress(activeRec, enqueueRemoteSync: false)
        await store.saveProgress(doneRec, enqueueRemoteSync: false)

        let shelfAutoHide = await store.continueWatchingItems(autoHideCompleted: true)
        #expect(shelfAutoHide.count == 1)
        #expect(shelfAutoHide.first?.titleId == "1")
        #expect(shelfAutoHide.first?.resumePosition(rollbackSeconds: 5) == 495)

        let shelfShowAll = await store.continueWatchingItems(autoHideCompleted: false)
        #expect(shelfShowAll.count == 2)
    }

    @Test("Никогда не парсит заглушку «Проверяем, что вы не бот!» как название фильма")
    func antiBotPageNeverParsedAsMovieTitle() {
        let challengeHTML = """
        <!DOCTYPE html>
        <html>
        <head><title>Проверяем, что вы не бот!</title></head>
        <body>
          <h1>Проверяем, что вы не бот!</h1>
          <p>Пожалуйста, подождите, выполняется проверка браузера...</p>
        </body>
        </html>
        """

        #expect(AntiBotDetector.isChallengePage(html: challengeHTML, statusCode: 200) == true)
        #expect(AntiBotDetector.isChallengePage(html: challengeHTML, statusCode: 403) == true)

        let anubisHTML = "<html><head><title>Making sure you're not a bot!</title></head><script id=\"anubis_challenge\"></script></html>"
        #expect(AntiBotDetector.isChallengePage(html: anubisHTML, statusCode: 200) == true)

        let parsed = HDRezkaHTMLParser.parseCatalogItems(
            from: challengeHTML,
            baseURL: URL(string: "https://rezka.ag")!
        )
        #expect(parsed.isEmpty)
    }

    @Test("Находит следующую серию включая переход на следующий сезон")
    func crossSeasonNextEpisodeResolution() {
        let detail = MediaDetail(
            item: MediaItem(
                id: "54090",
                title: "Разделение",
                contentType: .series,
                pageURL: URL(string: "https://rezka.ag/series/54090.html")!
            ),
            description: "",
            seasons: [
                SeasonInfo(number: 1, episodes: [EpisodeInfo(season: 1, episode: 1), EpisodeInfo(season: 1, episode: 2)]),
                SeasonInfo(number: 2, episodes: [EpisodeInfo(season: 2, episode: 1)])
            ]
        )

        let ep2 = detail.nextEpisode(afterSeason: 1, episode: 1)
        #expect(ep2?.season == 1 && ep2?.episode == 2)

        let s2e1 = detail.nextEpisode(afterSeason: 1, episode: 2)
        #expect(s2e1?.season == 2 && s2e1?.episode == 1)

        let end = detail.nextEpisode(afterSeason: 2, episode: 1)
        #expect(end == nil)
    }

    @Test("Офлайн-загрузки: скачивание одних и тех же серий в разных озвучках и авто-миграция в подпапки озвучек")
    func multiDubbingOfflineLookupAndFolderMigration() throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("rezkaglass_offline_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: rootDir) }

        let titleDir = rootDir.appendingPathComponent("Даже у студсовета есть косяки! [92943]", isDirectory: true)
        try fm.createDirectory(at: titleDir, withIntermediateDirectories: true)

        // Создаём плоский файл первой озвучки (старый формат) + постер + субтитры
        let flatEp1 = titleDir.appendingPathComponent("S01E01 - ТО Дубляжная [1080p Ultra].mp4")
        let flatSub1 = titleDir.appendingPathComponent("S01E01_sub0_Русский.vtt")
        let posterFile = titleDir.appendingPathComponent("poster.jpg")
        try Data("video-dub-618".utf8).write(to: flatEp1)
        try Data("WEBVTT".utf8).write(to: flatSub1)
        try Data("poster".utf8).write(to: posterFile)

        let detail = MediaDetail(
            item: MediaItem(
                id: "92943",
                title: "Даже у студсовета есть косяки!",
                contentType: .anime,
                pageURL: URL(string: "https://hdrezka.mn/animation/92943.html")!
            ),
            description: "Описание",
            dubbings: [
                DubbingTrack(id: "618", name: "ТО Дубляжная"),
                DubbingTrack(id: "238", name: "AniLibria")
            ],
            activeDubbingId: "618",
            isSeriesPlayer: true,
            seasons: [
                SeasonInfo(number: 1, episodes: [EpisodeInfo(season: 1, episode: 1), EpisodeInfo(season: 1, episode: 2)])
            ]
        )

        let recDub1 = DownloadedEpisodeRecord(
            titleId: "92943",
            season: 1,
            episode: 1,
            dubbingId: "618",
            dubbingName: "ТО Дубляжная",
            quality: .q1080pUltra,
            localFilePath: flatEp1.path,
            subtitleLocalPaths: [DownloadedSubtitleRecord(language: "Русский", localFilePath: flatSub1.path)],
            fileSizeBytes: 13
        )
        let titleRecord = OfflineTitleRecord(
            id: "92943",
            detailSnapshot: detail,
            localPosterPath: posterFile.path,
            episodes: [recDub1]
        )
        OfflineDownloadsStore.save([titleRecord], in: rootDir)

        // 1. Загрузка должна автоматически перенести плоский файл и субтитры в `<Тайтл>/ТО Дубляжная/`
        let loaded = OfflineDownloadsStore.load(in: rootDir)
        #expect(loaded.count == 1)
        let migratedRec = try #require(loaded.first)
        let migratedEp1 = try #require(migratedRec.episodes.first)
        let expectedDub1Dir = titleDir.appendingPathComponent("ТО Дубляжная", isDirectory: true)
        #expect(URL(fileURLWithPath: migratedEp1.localFilePath).deletingLastPathComponent().standardizedFileURL == expectedDub1Dir.standardizedFileURL)
        #expect(fm.fileExists(atPath: migratedEp1.localFilePath))
        #expect(!fm.fileExists(atPath: flatEp1.path))
        #expect(fm.fileExists(atPath: posterFile.path))
        #expect(URL(fileURLWithPath: migratedEp1.subtitleLocalPaths[0].localFilePath).deletingLastPathComponent().standardizedFileURL == expectedDub1Dir.standardizedFileURL)

        // 2. Поиск с конкретным dubbingId НЕ должен блокировать скачивание другой озвучки ("238")!
        #expect(migratedRec.findDownloadedEpisode(season: 1, episode: 1, dubbingId: "618") != nil)
        #expect(migratedRec.findDownloadedEpisode(season: 1, episode: 1, dubbingId: "238") == nil)
        #expect(migratedRec.findDownloadedEpisode(season: 1, episode: 1, dubbingId: nil) != nil)

        // 3. Добавляем ту же S01E01 во второй озвучке в `<Тайтл>/AniLibria/`
        let dub2Folder = OfflineDownloadsStore.dubbingFolderName(
            dubbingName: "AniLibria",
            dubbingId: "238",
            existingEpisodes: migratedRec.episodes,
            allDubbings: detail.dubbings
        )
        #expect(dub2Folder == "AniLibria")
        let dub2Dir = titleDir.appendingPathComponent(dub2Folder, isDirectory: true)
        try fm.createDirectory(at: dub2Dir, withIntermediateDirectories: true)
        let dub2File = dub2Dir.appendingPathComponent("S01E01 [1080p].mp4")
        try Data("video-dub-238".utf8).write(to: dub2File)

        let recDub2 = DownloadedEpisodeRecord(
            titleId: "92943",
            season: 1,
            episode: 1,
            dubbingId: "238",
            dubbingName: "AniLibria",
            quality: .q1080p,
            localFilePath: dub2File.path,
            fileSizeBytes: 13
        )
        var multiRecord = migratedRec
        multiRecord.episodes.append(recDub2)

        #expect(multiRecord.uniqueEpisodeCount == 1)
        #expect(multiRecord.downloadedDubbingIds == Set(["618", "238"]))
        #expect(multiRecord.findDownloadedEpisode(season: 1, episode: 1, dubbingId: "618")?.dubbingName == "ТО Дубляжная")
        #expect(multiRecord.findDownloadedEpisode(season: 1, episode: 1, dubbingId: "238")?.dubbingName == "AniLibria")

        let offlineDetail238 = multiRecord.toOfflineMediaDetail(preferredDubbingId: "238")
        #expect(offlineDetail238.dubbings.count == 2)
        #expect(offlineDetail238.activeDubbingId == "238")
        #expect(offlineDetail238.seasons.first?.episodes.count == 1)
    }

    @Test("Регистрация HDRezka: проверка требований к паролю и парсинг ошибок сервера")
    func registrationPasswordAndErrorParsing() {
        let weak = CatalogClient.validateRegistrationPassword("short1")
        #expect(weak.hasMinLength == false)
        #expect(weak.hasLowerAndUpper == false)
        #expect(weak.hasDigit == true)
        #expect(weak.hasSpecialChar == false)
        #expect(weak.isValid == false)

        let strong = CatalogClient.validateRegistrationPassword("Rezka2027!")
        #expect(strong.hasMinLength == true)
        #expect(strong.hasLowerAndUpper == true)
        #expect(strong.hasDigit == true)
        #expect(strong.hasSpecialChar == true)
        #expect(strong.isValid == true)

        let dictError: [String: Any] = [
            "success": false,
            "message": ["email": "Этот Email уже зарегистрирован."]
        ]
        #expect(CatalogClient.parseRegistrationErrorMessage(from: dictError) == "Этот Email уже зарегистрирован.")

        let htmlListError: [String: Any] = [
            "success": false,
            "message": "<ul><li>Неверный код подтверждения</li></ul>"
        ]
        #expect(CatalogClient.parseRegistrationErrorMessage(from: htmlListError) == "Неверный код подтверждения")

        // Спецсимволы в пароле и email должны строго экранироваться по RFC 3986 (как encodeURIComponent)
        let encodedPass = CatalogClient.formURLEncode("Ab1!@#$%^&*+=?/")
        #expect(encodedPass == "Ab1%21%40%23%24%25%5E%26%2A%2B%3D%3F%2F")
    }

    @Test("Экспорт/импорт оценок, рецензии Кинопоиска и парсинг актёров/фильмографии HDRezka")
    func reactionsBackupKinopoiskReviewsAndPersonsParsing() throws {
        let itemA = StoredReactionTitle(id: "rezka-1", normalizedKey: "matrix", title: "Матрица", year: 1999)
        let itemB = StoredReactionTitle(id: "rezka-2", normalizedKey: "dune", title: "Дюна", year: 2021)
        let base = UserReactionsSnapshot(
            likedItems: [itemA],
            likedKeys: ["matrix"],
            userVotedScores: ["1": 9]
        )
        let incoming = UserReactionsSnapshot(
            likedItems: [itemB],
            likedKeys: ["dune"],
            userVotedScores: ["2": 8, "3": 4]
        )

        let data = try UserReactionsStore.exportData(incoming)
        let decoded = try UserReactionsStore.decode(from: data)
        let merged = base.merged(with: decoded)
        #expect(merged.likedItems.count == 2)
        #expect(merged.userVotedScores["1"] == 9)
        #expect(merged.userVotedScores["2"] == 8)
        #expect(merged.userVotedScores["3"] == 4)

        // Парсинг kinopoiskId из /help/<base64>
        let b64KP = Data("https://www.kinopoisk.ru/film/301/".utf8).base64EncodedString()
        let kpHTML = "<span class=\"b-post__info_rates kp\"><a href=\"/help/\(b64KP)/\">Кинопоиск</a></span>"
        #expect(HDRezkaHTMLParser.parseKinopoiskTitleID(from: kpHTML) == 301)

        // Парсинг актёров и режиссёров HDRezka
        let baseURL = URL(string: "https://hdrezka.mn")!
        let castHTML = """
        <span class="person-name-item" itemprop="director"><a href="/person/10-wachowski/" itemprop="url"><span itemprop="name">Лана Вачовски</span></a></span>
        <span class="person-name-item" itemprop="actor" data-photo="https://static.hdrezka.ac/i/keanu.jpg"><a href="/person/20-keanu-reeves/" itemprop="url"><span itemprop="name">Киану Ривз</span></a></span>
        """
        let persons = HDRezkaHTMLParser.parsePersons(from: castHTML, baseURL: baseURL)
        #expect(persons.count == 2)
        #expect(persons[0].role == .director && persons[0].name == "Лана Вачовски")
        #expect(persons[1].role == .actor && persons[1].name == "Киану Ривз" && persons[1].photoURL != nil)
    }
}
