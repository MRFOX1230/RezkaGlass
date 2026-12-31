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
}
