import SwiftUI
import RezkaCore

/// Полноценный раздел «Закладки» с папками аккаунта HDRezka («Смотрю», «Буду смотреть», «Просмотрено» и др.),
/// созданием, переименованием и удалением папок, а также переносом тайтлов между папками (по мотивам `HDRezka_macOS`).
struct BookmarksFoldersView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    var isActive: Bool = true

    var body: some View {
        BookmarksFoldersContentView(isActive: isActive, palette: palette, appState: appState)
            .equatable()
    }
}

/// Тяжёлая сетка закладок не пересобирается, пока раздел скрыт под другим экраном.
private struct BookmarksFoldersContentView: View, Equatable {
    let isActive: Bool
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: BookmarksFoldersContentView, rhs: BookmarksFoldersContentView) -> Bool {
        if !lhs.isActive && !rhs.isActive {
            return lhs.palette.isDark == rhs.palette.isDark
        }
        return false
    }

    private enum FolderEditorMode {
        case create
        case rename
    }

    @LocalState private var editorMode: FolderEditorMode?
    @LocalState private var folderNameDraft: String = ""
    @LocalState private var showDeleteConfirmation: Bool = false
    private let gridColumnCount: Int = 6
    @LocalState private var cardPosterHeight: CGFloat = 240

    private struct BookmarkRowChunk: Identifiable {
        let id: String
        let items: [MediaItem]
    }

    private func chunkBookmarks(_ source: [MediaItem], columns: Int) -> [BookmarkRowChunk] {
        guard !source.isEmpty, columns > 0 else { return [] }
        var result: [BookmarkRowChunk] = []
        result.reserveCapacity((source.count + columns - 1) / columns)
        var idx = 0
        while idx < source.count {
            let end = min(idx + columns, source.count)
            let slice = Array(source[idx..<end])
            result.append(BookmarkRowChunk(id: "\(slice[0].id)-\(idx)-\(columns)", items: slice))
            idx = end
        }
        return result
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

    var body: some View {
        VStack(spacing: 0) {
            // Заголовок и управление папками
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Закладки")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    if let folder = appState.selectedBookmarkFolder {
                        Text("Папка «\(folder.name)» · Синхронизация с аккаунтом HDRezka")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.secondaryText)
                    } else {
                        Text("Ваши списки «Смотрю», «Буду смотреть», «Просмотрено» с сервера HDRezka")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                }

                Spacer()

                if appState.isAuthenticated {
                    Button {
                        folderNameDraft = ""
                        editorMode = .create
                    } label: {
                        Label("Новая папка", systemImage: "folder.badge.plus")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)

                    if let selected = appState.selectedBookmarkFolder {
                        Menu {
                            Button {
                                folderNameDraft = selected.name
                                editorMode = .rename
                            } label: {
                                Label("Переименовать «\(selected.name)»", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                showDeleteConfirmation = true
                            } label: {
                                Label("Удалить папку «\(selected.name)»", systemImage: "trash")
                            }
                        } label: {
                            Label("Папка", systemImage: "ellipsis.circle")
                                .font(.system(size: 13.5, weight: .medium))
                        }
                        .menuStyle(.borderedButton)
                        .fixedSize()
                    }

                    Button {
                        Task { await appState.refreshBookmarkFoldersAndItems() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13.5))
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.isLoadingBookmarks)
                    .help("Обновить папки закладок с сервера")
                } else {
                    Button("Войти в аккаунт HDRezka") {
                        appState.presentNativeLoginScreen()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            // Панель чипов папок закладок (с боковыми стрелками при переполнении)
            if !appState.bookmarkFolders.isEmpty {
                HorizontalArrowCarousel(arrowVerticalOffset: -7) {
                    HStack(spacing: 10) {
                        ForEach(appState.bookmarkFolders) { folder in
                            let isSelected = folder.id == (appState.selectedBookmarkFolder?.id)
                            Button {
                                appState.selectBookmarkFolder(folder.id)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isSelected ? "folder.fill" : "folder")
                                        .font(.system(size: 13))
                                    Text(folder.name)
                                        .font(.system(size: 14, weight: isSelected ? .bold : .medium))
                                    if let count = folder.count {
                                        Text("\(count)")
                                            .font(.system(size: 12, weight: .bold, design: .rounded))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(
                                                isSelected ? Color.white.opacity(0.24) : palette.subtleFill,
                                                in: Capsule()
                                            )
                                    }
                                }
                                .foregroundStyle(isSelected ? .white : palette.primaryText)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 9)
                                .background(
                                    Capsule().fill(isSelected ? palette.accent : palette.subtleFill)
                                )
                                .overlay(
                                    Capsule().strokeBorder(isSelected ? palette.accent : palette.border, lineWidth: 0.8)
                                )
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 14)
                }
            }

            if !appState.isAuthenticated && appState.bookmarks.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "bookmark.circle")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(palette.accent)
                    Text("Войдите в профиль HDRezka для доступа к закладкам")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Ваши папки «Смотрю», «Буду смотреть», «Просмотрено» синхронизируются напрямую с аккаунтом.")
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    Button("Открыть экран входа") {
                        appState.presentNativeLoginScreen()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 80)
            } else if appState.isLoadingBookmarks && appState.bookmarks.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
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
                    .padding(.horizontal, 26)
                    .padding(.vertical, 8)
                }
            } else if appState.bookmarks.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(palette.mutedText)
                    Text(appState.bookmarkFolders.isEmpty ? "Папок закладок пока нет" : "В этой папке пока пусто")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Добавляйте фильмы и сериалы кнопкой «В закладки» на странице тайтла или правым кликом по постеру.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 80)
            } else {
                let rowChunks = chunkBookmarks(appState.bookmarks, columns: gridColumnCount)
                let _ = appState.titleReactionsVersion
                GeometryReader { scrollGeo in
                let viewportW = max(320, scrollGeo.size.width)
                let computedPosterH = round(max(100, (viewportW - 52 - 16 * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount)) * 1.5)
                let cardTotalHeight = computedPosterH + 63
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 16) {
                        ForEach(Array(rowChunks.enumerated()), id: \.element.id) { rowIndex, chunk in
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(chunk.items) { item in
                                    MediaCardView(
                                        item: item,
                                        ratings: appState.ratingsByTitleId[item.id] ?? item.embeddedRatings,
                                        onOpen: { appState.openInTab(item, activate: true) },
                                        onOpenNewTab: { appState.openInTab(item, activate: false) },
                                        palette: palette,
                                        onQuickPreview: { appState.presentQuickPreview(for: item) },
                                        bookmarkFolders: appState.bookmarkFolders,
                                        currentBookmarkFolder: appState.selectedBookmarkFolder,
                                        onMoveToFolder: { target in Task { await appState.moveBookmarkItem(item, to: target) } },
                                        onRemoveFromCurrentFolder: { Task { await appState.removeBookmarkFromCurrentFolder(item) } },
                                        isLiked: appState.isTitleLiked(item),
                                        isDisliked: appState.isTitleDisliked(item),
                                        isBookmarked: true,
                                        onToggleLike: { appState.toggleLikeForTitle(item) },
                                        onToggleDislike: { appState.toggleDislikeForTitle(item) },
                                        onQuickBookmark: { Task { await appState.removeBookmarkFromCurrentFolder(item) } },
                                        fixedPosterHeight: computedPosterH,
                                        enableContextMenu: true
                                    )
                                    .equatable()
                                    .frame(maxWidth: .infinity)
                                    .frame(height: cardTotalHeight)
                                }
                                if chunk.items.count < gridColumnCount {
                                    ForEach(0..<(gridColumnCount - chunk.items.count), id: \.self) { _ in
                                        Color.clear
                                            .frame(maxWidth: .infinity)
                                            .frame(height: cardTotalHeight)
                                    }
                                }
                            }
                            .onAppear {
                                if rowIndex % 3 == 0 {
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
                                if rowIndex >= max(0, rowChunks.count - 2) && appState.hasMoreBookmarkPages && !appState.isLoadingMoreBookmarks {
                                    Task { await appState.loadMoreBookmarks() }
                                }
                            }
                        }

                        if appState.isLoadingMoreBookmarks || appState.hasMoreBookmarkPages {
                            HStack(spacing: 10) {
                                Spacer()
                                ProgressView().controlSize(.small)
                                Text("Загрузка закладок…")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(palette.secondaryText)
                                Spacer()
                            }
                            .frame(height: 52)
                            .padding(.top, 6)
                            .id("bookmarks-autoload-\(appState.bookmarks.count)")
                            .onAppear {
                                if appState.hasMoreBookmarkPages && !appState.isLoadingMoreBookmarks {
                                    Task { await appState.loadMoreBookmarks() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 4)
                    .padding(.bottom, 26)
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
        .task {
            if appState.bookmarkFolders.isEmpty && appState.isAuthenticated {
                await appState.refreshBookmarkFoldersAndItems()
            }
        }
        .alert(
            editorMode == .rename ? "Переименовать папку закладок" : "Новая папка закладок",
            isPresented: Binding(
                get: { editorMode != nil },
                set: { if !$0 { editorMode = nil } }
            )
        ) {
            TextField("Название папки", text: $folderNameDraft)
            Button(editorMode == .rename ? "Сохранить" : "Создать") {
                let mode = editorMode
                let name = folderNameDraft
                editorMode = nil
                Task {
                    if mode == .rename {
                        await appState.renameSelectedBookmarkFolder(to: name)
                    } else {
                        await appState.createNewBookmarkFolder(name: name)
                    }
                }
            }
            Button("Отмена", role: .cancel) { editorMode = nil }
        }
        .confirmationDialog(
            "Удалить папку «\(appState.selectedBookmarkFolder?.name ?? "")» вместе с её закладками?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Удалить папку", role: .destructive) {
                Task { await appState.deleteSelectedBookmarkFolder() }
            }
            Button("Отмена", role: .cancel) {}
        }
        .alert(
            "Операция с закладками",
            isPresented: Binding(
                get: { appState.bookmarkActionError != nil },
                set: { if !$0 { appState.bookmarkActionError = nil } }
            )
        ) {
            Button("ОК", role: .cancel) { appState.bookmarkActionError = nil }
        } message: {
            Text(appState.bookmarkActionError ?? "")
        }
    }
}
