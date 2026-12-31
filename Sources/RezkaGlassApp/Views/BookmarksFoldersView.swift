import SwiftUI
import RezkaCore

/// Полноценный раздел «Закладки» с папками аккаунта HDRezka («Смотрю», «Буду смотреть», «Просмотрено» и др.),
/// созданием, переименованием и удалением папок, а также переносом тайтлов между папками (по мотивам `HDRezka_macOS`).
struct BookmarksFoldersView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState

    private enum FolderEditorMode {
        case create
        case rename
    }

    @LocalState private var editorMode: FolderEditorMode?
    @LocalState private var folderNameDraft: String = ""
    @LocalState private var showDeleteConfirmation: Bool = false

    private let columns = [
        GridItem(.adaptive(minimum: 172, maximum: 210), spacing: 20)
    ]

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

            // Панель чипов папок закладок
            if !appState.bookmarkFolders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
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
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 14)
                }
            }

            ScrollView {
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
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                } else if appState.isLoadingBookmarks && appState.bookmarks.isEmpty {
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(0..<8, id: \.self) { _ in
                            CachedPosterView(url: nil, title: "", cornerRadius: 13)
                                .aspectRatio(2.0 / 3.0, contentMode: .fill)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 32)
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
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                } else {
                    VStack(spacing: 18) {
                        let _ = appState.titleReactionsVersion
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(Array(appState.bookmarks.enumerated()), id: \.element.id) { idx, item in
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
                                    onToggleLike: { appState.toggleLikeForTitle(item) },
                                    onToggleDislike: { appState.toggleDislikeForTitle(item) },
                                    fixedPosterHeight: 266,
                                    enableContextMenu: true
                                )
                                .equatable()
                                .frame(height: 329)
                                .onAppear {
                                    if idx >= max(0, appState.bookmarks.count - 6) && appState.hasMoreBookmarkPages {
                                        Task { await appState.loadMoreBookmarks() }
                                    }
                                }
                            }
                        }

                        if appState.isLoadingMoreBookmarks {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Загрузка закладок…")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(.vertical, 12)
                        } else if appState.hasMoreBookmarkPages {
                            Button("Загрузить ещё") {
                                Task { await appState.loadMoreBookmarks() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 34)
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
