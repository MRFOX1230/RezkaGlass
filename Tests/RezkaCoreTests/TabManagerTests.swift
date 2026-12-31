import Foundation
import Testing
@testable import RezkaCore

@Suite("TabManager Session Lifecycle & Speed")
@MainActor
struct TabManagerTests {
    private func tempStorageURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rezkaglass-tabs-\(UUID().uuidString).json")
    }

    private func sampleItem(id: String, title: String, type: ContentType = .series) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            contentType: type,
            pageURL: URL(string: "https://rezka.ag/series/\(id)-test.html")!
        )
    }

    @Test("Opens, pins, closes, reopens (Cmd+Shift+T), and persists tab state")
    func openPinCloseReopenAndPersistence() {
        let storage = tempStorageURL()
        defer { try? FileManager.default.removeItem(at: storage) }

        let manager = TabManager(storageURL: storage)
        let tab1 = manager.open(item: sampleItem(id: "100", title: "Severance"), activate: true)
        let tab2 = manager.open(item: sampleItem(id: "200", title: "Solo Leveling", type: .anime), activate: false)

        #expect(manager.tabs.count == 2)
        #expect(manager.activeTabID == tab1.id)

        manager.updatePlaybackState(
            tabID: tab1.id,
            timestamp: 1432.5,
            duration: 3000,
            dubbingId: "111",
            dubbingName: "HDRezka Studio",
            quality: .q1080p,
            season: 2,
            episode: 7
        )

        manager.togglePin(id: tab2.id)
        #expect(manager.tabs.first?.id == tab2.id)
        #expect(manager.tabs.first?.isPinned == true)

        manager.closeTab(id: tab1.id)
        #expect(manager.tabs.count == 1)
        let reopened = manager.reopenLastClosedTab()
        #expect(reopened?.id == tab1.id)
        #expect(reopened?.playbackTimestamp == 1432.5)
        #expect(reopened?.season == 2)
        #expect(reopened?.episode == 7)
        #expect(reopened?.selectedDubbingId == "111")

        let reloaded = TabManager(storageURL: storage)
        #expect(reloaded.tabs.count == 2)
        #expect(reloaded.tabs.first(where: { $0.titleId == "100" })?.playbackTimestamp == 1432.5)
    }

    @Test("Enforces maximum of 6 open tabs, preserving pinned tabs and moving evicted tab to closed stack")
    func enforcesSixTabLimit() {
        let manager = TabManager(storageURL: nil)
        #expect(manager.maxOpenTabs == 6)

        let t1 = manager.open(item: sampleItem(id: "1", title: "Show 1"), activate: true)
        manager.togglePin(id: t1.id)
        _ = manager.open(item: sampleItem(id: "2", title: "Show 2"), activate: false)
        _ = manager.open(item: sampleItem(id: "3", title: "Show 3"), activate: false)
        _ = manager.open(item: sampleItem(id: "4", title: "Show 4"), activate: false)
        _ = manager.open(item: sampleItem(id: "5", title: "Show 5"), activate: false)
        _ = manager.open(item: sampleItem(id: "6", title: "Show 6"), activate: false)
        #expect(manager.tabs.count == 6)

        let t7 = manager.open(item: sampleItem(id: "7", title: "Show 7"), activate: true)
        #expect(manager.tabs.count == 6)
        #expect(manager.activeTabID == t7.id)
        #expect(manager.tabs.contains(where: { $0.id == t1.id }), "Pinned tab must not be evicted")
        #expect(manager.closedTabStack.count == 1, "Evicted tab should be restorable via Cmd+Shift+T")
    }

    @Test("Switches tabs in well under 50ms")
    func tabSwitchRehydrationSpeedUnder50ms() {
        let manager = TabManager(storageURL: nil, maxOpenTabs: 30)
        let tabs = (1...30).map { i in
            manager.open(item: sampleItem(id: "\(i)", title: "Show \(i)"), activate: false)
        }

        let start = CFAbsoluteTimeGetCurrent()
        for tab in tabs {
            manager.selectTab(id: tab.id)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let avgSwitchMs = elapsedMs / Double(tabs.count)
        #expect(avgSwitchMs < 50.0)
    }
}
