import SwiftUI
import AppKit
import RezkaCore

struct MediaCardView: View, Equatable {
    let item: MediaItem
    let ratings: RatingPair?
    let onOpen: () -> Void
    let onOpenNewTab: () -> Void
    var palette: ThemePalette = ThemePalette(isDark: true)
    var onQuickPreview: (() -> Void)? = nil
    var bookmarkFolders: [BookmarkFolder] = []
    var currentBookmarkFolder: BookmarkFolder? = nil
    var onAddToFolder: ((BookmarkFolder) -> Void)? = nil
    var onMoveToFolder: ((BookmarkFolder) -> Void)? = nil
    var onRemoveFromCurrentFolder: (() -> Void)? = nil
    var isLiked: Bool = false
    var isDisliked: Bool = false
    var isBookmarked: Bool = false
    var onToggleLike: (() -> Void)? = nil
    var onToggleDislike: (() -> Void)? = nil
    var onQuickBookmark: (() -> Void)? = nil
    var fixedPosterHeight: CGFloat? = nil
    var enableContextMenu: Bool = false

    static func == (lhs: MediaCardView, rhs: MediaCardView) -> Bool {
        lhs.item.id == rhs.item.id
            && lhs.item.title == rhs.item.title
            && lhs.item.posterURL == rhs.item.posterURL
            && lhs.item.statusBadge == rhs.item.statusBadge
            && lhs.ratings == rhs.ratings
            && lhs.isLiked == rhs.isLiked
            && lhs.isDisliked == rhs.isDisliked
            && lhs.isBookmarked == rhs.isBookmarked
            && lhs.bookmarkFolders.count == rhs.bookmarkFolders.count
            && lhs.currentBookmarkFolder?.id == rhs.currentBookmarkFolder?.id
            && lhs.fixedPosterHeight == rhs.fixedPosterHeight
            && lhs.enableContextMenu == rhs.enableContextMenu
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Group {
                if let fixedH = fixedPosterHeight {
                    posterCardContent
                        .frame(maxWidth: .infinity)
                        .frame(height: fixedH)
                        .clipped()
                } else {
                    Color.clear
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .overlay { posterCardContent }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if let year = item.year {
                        Text(String(year))
                    }
                    if let country = item.country {
                        Text("· \(country)")
                    }
                    if let firstGenre = item.genres.first {
                        Text("· \(firstGenre)")
                    }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            }
            .frame(height: 54, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                onOpenNewTab()
            } else {
                onOpen()
            }
        }
        .modifier(ConditionalCardContextMenu(
            enabled: enableContextMenu,
            item: item,
            onOpen: onOpen,
            onOpenNewTab: onOpenNewTab,
            onQuickPreview: onQuickPreview,
            bookmarkFolders: bookmarkFolders,
            currentBookmarkFolder: currentBookmarkFolder,
            onAddToFolder: onAddToFolder,
            onMoveToFolder: onMoveToFolder,
            onRemoveFromCurrentFolder: onRemoveFromCurrentFolder,
            isLiked: isLiked,
            isDisliked: isDisliked,
            onToggleLike: onToggleLike,
            onToggleDislike: onToggleDislike
        ))
    }

    private var posterCardContent: some View {
        ZStack(alignment: .topLeading) {
            CachedPosterView(url: item.posterURL, title: item.title, cornerRadius: 13)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let badge = item.statusBadge, !badge.isEmpty {
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.62)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .cornerRadius(13)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    if let onQuickBookmark {
                        Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(isBookmarked ? .yellow : .white.opacity(0.92))
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.78), in: Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        isBookmarked ? Color.yellow.opacity(0.80) : Color.white.opacity(0.18),
                                        lineWidth: 0.9
                                    )
                            )
                            .contentShape(Circle())
                            .onTapGesture(perform: onQuickBookmark)
                    }
                    RatingBadgesView(ratings: ratings ?? item.embeddedRatings, compact: true, isDark: palette.isDark)
                    Spacer(minLength: 4)
                    if onToggleLike != nil || onToggleDislike != nil {
                        HStack(spacing: 4) {
                            if let onToggleLike {
                                Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(isLiked ? .green : .white.opacity(0.88))
                                    .frame(width: 24, height: 24)
                                    .background(
                                        isLiked ? Color.green.opacity(0.32) : Color.black.opacity(0.64),
                                        in: Circle()
                                    )
                                    .contentShape(Circle())
                                    .onTapGesture(perform: onToggleLike)
                            }

                            if let onToggleDislike {
                                Image(systemName: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(isDisliked ? .red : .white.opacity(0.84))
                                    .frame(width: 24, height: 24)
                                    .background(
                                        isDisliked ? Color.red.opacity(0.32) : Color.black.opacity(0.64),
                                        in: Circle()
                                    )
                                    .contentShape(Circle())
                                    .onTapGesture(perform: onToggleDislike)
                            }
                        }
                    }
                }
                Spacer()
                if let badge = item.statusBadge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.72), in: Capsule())
                }
            }
            .padding(9)
        }
    }
}

private struct ConditionalCardContextMenu: ViewModifier {
    let enabled: Bool
    let item: MediaItem
    let onOpen: () -> Void
    let onOpenNewTab: () -> Void
    let onQuickPreview: (() -> Void)?
    let bookmarkFolders: [BookmarkFolder]
    let currentBookmarkFolder: BookmarkFolder?
    let onAddToFolder: ((BookmarkFolder) -> Void)?
    let onMoveToFolder: ((BookmarkFolder) -> Void)?
    let onRemoveFromCurrentFolder: (() -> Void)?
    let isLiked: Bool
    let isDisliked: Bool
    let onToggleLike: (() -> Void)?
    let onToggleDislike: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu {
                Button { onOpen() } label: { Label("Открыть", systemImage: "play.circle") }
                Button { onOpenNewTab() } label: { Label("Открыть в новой вкладке (⌘+Клик)", systemImage: "plus.rectangle.on.rectangle") }
                if let onQuickPreview {
                    Button { onQuickPreview() } label: { Label("Быстрый просмотр описания…", systemImage: "info.circle") }
                }
                if let onToggleLike {
                    Button(action: onToggleLike) {
                        Label(isLiked ? "Убрать «Нравится»" : "Нравится (для рекомендаций)", systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                }
                if let onToggleDislike {
                    Button(action: onToggleDislike) {
                        Label(isDisliked ? "Убрать «Не моё»" : "Не моё (скрыть из рекомендаций)", systemImage: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    }
                }
                Divider()
                if let currentFolder = currentBookmarkFolder {
                    let otherFolders = bookmarkFolders.filter { $0.id != currentFolder.id }
                    if !otherFolders.isEmpty, let onMoveToFolder {
                        Menu("Перенести в папку") {
                            ForEach(otherFolders) { target in
                                Button(target.name) { onMoveToFolder(target) }
                            }
                        }
                    }
                    if let onRemoveFromCurrentFolder {
                        Button(role: .destructive) { onRemoveFromCurrentFolder() } label: {
                            Label("Убрать из «\(currentFolder.name)»", systemImage: "trash")
                        }
                    }
                    Divider()
                } else if !bookmarkFolders.isEmpty, let onAddToFolder {
                    Menu("Добавить в папку закладок") {
                        ForEach(bookmarkFolders) { folder in
                            Button(folder.name) { onAddToFolder(folder) }
                        }
                    }
                    Divider()
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.pageURL.absoluteString, forType: .string)
                } label: {
                    Label("Скопировать ссылку", systemImage: "doc.on.doc")
                }
            }
        } else {
            content
        }
    }
}
