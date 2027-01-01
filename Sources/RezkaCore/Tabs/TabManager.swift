import Foundation
import Combine

/// Lightweight persisted browser-style tab manager for series & movies.
/// Stores pure value-type `TabSession` snapshots—zero WebViews, zero duplicate players.
/// Switching tabs updates `activeTabID` in microseconds (<50ms UI rehydration).
@MainActor
public final class TabManager: ObservableObject {
    public let tabsChangedPublisher = PassthroughSubject<[TabSession], Never>()
    public private(set) var tabs: [TabSession] = [] {
        willSet {
            if !suppressTabsPublish {
                objectWillChange.send()
            }
        }
        didSet {
            if !suppressTabsPublish {
                tabsChangedPublisher.send(tabs)
            }
        }
    }
    private var suppressTabsPublish: Bool = false
    @Published public var activeTabID: UUID?
    @Published public private(set) var closedTabStack: [TabSession] = []

    private let storageURL: URL?
    private static let ioQueue = DispatchQueue(label: "com.rezkaglass.tabs.io", qos: .utility)
    public let maxOpenTabs: Int
    private let maxClosedStackSize: Int

    public init(
        storageURL: URL? = TabManager.defaultStorageURL,
        maxOpenTabs: Int = 10,
        maxClosedStackSize: Int = 25,
        restoreSavedTabs: Bool = true
    ) {
        self.storageURL = storageURL
        self.maxOpenTabs = max(1, maxOpenTabs)
        self.maxClosedStackSize = maxClosedStackSize
        if restoreSavedTabs {
            load()
        } else {
            clearAllTabsSynchronously()
        }
    }

    public nonisolated static var defaultStorageURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("RezkaGlass/tabs.json")
    }

    public var activeTab: TabSession? {
        guard let activeTabID else { return nil }
        return tabs.first(where: { $0.id == activeTabID })
    }

    /// Opens a media item in a tab. If a tab for `item.id` already exists,
    /// activates it instead of duplicating; otherwise appends a new lightweight session.
    @discardableResult
    public func open(
        item: MediaItem,
        preferredQuality: StreamQuality = .auto,
        activate: Bool = true
    ) -> TabSession {
        if let existingIndex = tabs.firstIndex(where: { $0.titleId == item.id }) {
            tabs[existingIndex].lastAccessedAt = Date()
            if tabs[existingIndex].posterURL == nil, let poster = item.posterURL {
                tabs[existingIndex].posterURL = poster
            }
            if activate {
                activeTabID = tabs[existingIndex].id
            }
            save()
            return tabs[existingIndex]
        }

        enforceTabLimitBeforeAdding()
        let session = TabSession(from: item, preferredQuality: preferredQuality)
        tabs.append(session)
        sortPinnedFirst()
        if activate {
            activeTabID = session.id
        }
        save()
        return session
    }

    public func selectTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let unreadChanged = tabs[idx].unreadUpdateCount != 0
        guard activeTabID != id || unreadChanged else { return }
        suppressTabsPublish = !unreadChanged
        tabs[idx].lastAccessedAt = Date()
        if unreadChanged {
            tabs[idx].unreadUpdateCount = 0
        }
        suppressTabsPublish = false
        if activeTabID != id {
            activeTabID = id
        }
        save()
    }

    public func showCatalogHome() {
        activeTabID = nil
    }

    public func togglePin(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].isPinned.toggle()
        sortPinnedFirst()
        save()
    }

    /// Перемещает вкладку `sourceID` на позицию вкладки `targetID` (как в браузере).
    /// Закреплённые вкладки перемещаются только среди закреплённых, обычные — среди обычных.
    public func moveTab(fromID sourceID: UUID, toID targetID: UUID) {
        guard sourceID != targetID,
              let fromIndex = tabs.firstIndex(where: { $0.id == sourceID }),
              let toIndex = tabs.firstIndex(where: { $0.id == targetID }),
              tabs[fromIndex].isPinned == tabs[toIndex].isPinned else {
            return
        }
        let item = tabs.remove(at: fromIndex)
        tabs.insert(item, at: toIndex)
        save()
    }

    public func closeTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: idx)
        closedTabStack.append(removed)
        if closedTabStack.count > maxClosedStackSize {
            closedTabStack.removeFirst(closedTabStack.count - maxClosedStackSize)
        }

        if activeTabID == id {
            if tabs.isEmpty {
                activeTabID = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                activeTabID = tabs[nextIdx].id
            }
        }
        save()
    }

    /// Reopens the most recently closed tab (`Cmd+Shift+T`).
    @discardableResult
    public func reopenLastClosedTab() -> TabSession? {
        guard var restored = closedTabStack.popLast() else { return nil }
        restored.lastAccessedAt = Date()
        enforceTabLimitBeforeAdding()
        tabs.append(restored)
        sortPinnedFirst()
        activeTabID = restored.id
        save()
        return restored
    }

    /// Удерживает количество открытых вкладок в пределах `maxOpenTabs` (по умолчанию 5):
    /// вытесняет самую давно не использовавшуюся незакреплённую вкладку в стек закрытых (`Cmd+Shift+T`).
    private func enforceTabLimitBeforeAdding() {
        while tabs.count >= maxOpenTabs {
            evictOneTab()
        }
    }

    private func evictOneTab() {
        let candidate = tabs
            .filter { !$0.isPinned && $0.id != activeTabID }
            .min(by: { $0.lastAccessedAt < $1.lastAccessedAt })
            ?? tabs.filter { !$0.isPinned }.min(by: { $0.lastAccessedAt < $1.lastAccessedAt })
            ?? tabs.filter { $0.id != activeTabID }.min(by: { $0.lastAccessedAt < $1.lastAccessedAt })
            ?? tabs.first

        guard let victim = candidate,
              let idx = tabs.firstIndex(where: { $0.id == victim.id }) else {
            return
        }
        let removed = tabs.remove(at: idx)
        closedTabStack.append(removed)
        if closedTabStack.count > maxClosedStackSize {
            closedTabStack.removeFirst(closedTabStack.count - maxClosedStackSize)
        }
        if activeTabID == removed.id {
            activeTabID = tabs.last?.id
        }
    }

    public func updatePlaybackState(
        tabID: UUID,
        timestamp: Double,
        duration: Double? = nil,
        dubbingId: String? = nil,
        dubbingName: String? = nil,
        quality: StreamQuality? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        persistToDisk: Bool = true
    ) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let old = tabs[idx]
        let clampedTime = max(0, timestamp)
        let newDuration = (duration != nil && duration! > 0) ? duration! : old.duration
        let newDubId = dubbingId ?? old.selectedDubbingId
        let newDubName = dubbingName ?? old.selectedDubbingName
        let newQuality = quality ?? old.selectedQuality
        let newSeason = season ?? old.season
        let newEpisode = episode ?? old.episode

        // Тики воспроизведения меняют только playbackTimestamp/duration — не перерисовываем всё дерево UI
        // (TabStrip, Sidebar, MainShell, TitleDetail), если видимые поля вкладки не изменились!
        let visibleChanged = (newDubId != old.selectedDubbingId)
            || (newDubName != old.selectedDubbingName)
            || (newQuality != old.selectedQuality)
            || (newSeason != old.season)
            || (newEpisode != old.episode)
            || ((old.playbackTimestamp <= 15) != (clampedTime <= 15))

        suppressTabsPublish = !visibleChanged
        tabs[idx].playbackTimestamp = clampedTime
        tabs[idx].duration = newDuration
        tabs[idx].selectedDubbingId = newDubId
        tabs[idx].selectedDubbingName = newDubName
        tabs[idx].selectedQuality = newQuality
        tabs[idx].season = newSeason
        tabs[idx].episode = newEpisode
        suppressTabsPublish = false
        if persistToDisk {
            save()
        }
    }

    public func updateMetadata(
        tabID: UUID,
        title: String? = nil,
        originalTitle: String? = nil,
        posterURL: URL? = nil,
        year: Int? = nil
    ) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        var changed = false
        if let posterURL, tabs[idx].posterURL != posterURL {
            tabs[idx].posterURL = posterURL
            changed = true
        }
        if let title, !title.isEmpty, tabs[idx].title != title {
            tabs[idx].title = title
            changed = true
        }
        if let originalTitle, !originalTitle.isEmpty, tabs[idx].originalTitle != originalTitle {
            tabs[idx].originalTitle = originalTitle
            changed = true
        }
        if let year, tabs[idx].year != year {
            tabs[idx].year = year
            changed = true
        }
        if changed {
            save()
        }
    }

    public func updateScrollPosition(tabID: UUID, offset: Double) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].scrollPosition = offset
    }

    public func resetAllTabsQualityToAuto() {
        var changed = false
        for idx in tabs.indices where tabs[idx].selectedQuality != .auto {
            tabs[idx].selectedQuality = .auto
            changed = true
        }
        for idx in closedTabStack.indices where closedTabStack[idx].selectedQuality != .auto {
            closedTabStack[idx].selectedQuality = .auto
            changed = true
        }
        if changed {
            save()
        }
    }

    public func applyUnreadUpdates(_ updates: [SeriesUpdateItem]) {
        let unseenCounts = Dictionary(grouping: updates.filter { !$0.isSeen }, by: \.titleId)
            .mapValues(\.count)
        var changed = false
        for idx in tabs.indices {
            let newCount = unseenCounts[tabs[idx].titleId] ?? 0
            if tabs[idx].unreadUpdateCount != newCount {
                tabs[idx].unreadUpdateCount = newCount
                changed = true
            }
        }
        if changed {
            save()
        }
    }

    // MARK: - Persistence

    private struct PersistedState: Codable {
        let tabs: [TabSession]
        let activeTabID: UUID?
    }

    private func sortPinnedFirst() {
        let pinned = tabs.filter(\.isPinned)
        let unpinned = tabs.filter { !$0.isPinned }
        tabs = pinned + unpinned
    }

    public func save() {
        guard let storageURL else { return }
        let snapshot = PersistedState(tabs: tabs, activeTabID: activeTabID)
        Self.ioQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: storageURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: storageURL, options: .atomic)
            } catch {
                // Non-fatal persistence error
            }
        }
    }

    public func clearAllTabsSynchronously() {
        tabs = []
        activeTabID = nil
        closedTabStack = []
        guard let storageURL else { return }
        let snapshot = PersistedState(tabs: [], activeTabID: nil)
        Self.ioQueue.sync {
            do {
                try FileManager.default.createDirectory(
                    at: storageURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: storageURL, options: .atomic)
            } catch {
                // Non-fatal persistence error
            }
        }
    }

    public func load() {
        guard let storageURL else { return }
        let data: Data? = Self.ioQueue.sync {
            try? Data(contentsOf: storageURL)
        }
        guard let data,
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        self.tabs = state.tabs
        if let active = state.activeTabID, tabs.contains(where: { $0.id == active }) {
            self.activeTabID = active
        } else {
            self.activeTabID = nil
        }
        while tabs.count > maxOpenTabs {
            evictOneTab()
        }
    }
}
