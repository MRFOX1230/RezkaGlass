import SwiftUI
import AppKit
import RezkaCore

/// Панель «Оценки» в боковом меню: все лайкнутые («Нравится») и дизлайкнутые («Не моё») тайтлы
/// с возможностью быстро открыть тайтл, сменить реакцию или снять её.
struct ReactionsView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    var isActive: Bool = true

    enum ReactionTab: String, CaseIterable, Identifiable {
        case liked = "Нравится"
        case disliked = "Не моё"
        var id: String { rawValue }
    }

    @LocalState private var selectedTab: ReactionTab = .liked
    private let gridColumnCount: Int = 6
    @LocalState private var cardPosterHeight: CGFloat = 240

    private struct ReactionRowChunk: Identifiable {
        let id: String
        let items: [StoredReactionTitle]
    }

    private func chunkReactions(_ source: [StoredReactionTitle], columns: Int) -> [ReactionRowChunk] {
        guard !source.isEmpty, columns > 0 else { return [] }
        var result: [ReactionRowChunk] = []
        result.reserveCapacity((source.count + columns - 1) / columns)
        var idx = 0
        while idx < source.count {
            let end = min(idx + columns, source.count)
            let slice = Array(source[idx..<end])
            result.append(ReactionRowChunk(id: "\(slice[0].id)-\(idx)-\(columns)", items: slice))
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
        let _ = appState.titleReactionsVersion
        let items = selectedTab == .liked ? appState.likedReactionTitles : appState.dislikedReactionTitles

        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Оценки")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Ваши лайки и дизлайки — сохраняются на диске и напрямую обучают рекомендации")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                HStack(spacing: 6) {
                    reactionTabPill(
                        tab: .liked,
                        icon: "hand.thumbsup.fill",
                        count: appState.likedReactionTitles.count,
                        activeColor: .green
                    )
                    reactionTabPill(
                        tab: .disliked,
                        icon: "hand.thumbsdown.fill",
                        count: appState.dislikedReactionTitles.count,
                        activeColor: .red
                    )
                }
                .padding(4)
                .background(palette.subtleFill, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: selectedTab == .liked ? "hand.thumbsup" : "hand.thumbsdown")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(palette.mutedText)
                    Text(selectedTab == .liked ? "Пока нет лайкнутых тайтлов" : "Список «Не моё» пуст")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text(selectedTab == .liked
                         ? "Нажимайте 👍 на карточках или страницах тайтлов — они появятся здесь и усилят ваши рекомендации."
                         : "Нажимайте 👎 на неинтересных тайтлах — они скроются из рекомендаций и появятся здесь, если захотите их вернуть.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 90)
            } else {
                let rowChunks = chunkReactions(items, columns: gridColumnCount)
                let eagerCount = min(8, rowChunks.count)
                let reactionsVersion = appState.titleReactionsVersion
                GeometryReader { scrollGeo in
                let viewportW = max(320, scrollGeo.size.width)
                let computedPosterH = round(max(100, (viewportW - 52 - 16 * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount)) * 1.5)
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        // Первые 8 рядов (48 карточек) удерживаются в готовых слоях GPU — 0 пересозданий при скролле «Оценок»!
                        VStack(spacing: 16) {
                            ForEach(Array(rowChunks.prefix(eagerCount)), id: \.id) { chunk in
                                ReactionChunkRowView(
                                    isActive: isActive,
                                    chunkID: chunk.id,
                                    items: chunk.items,
                                    gridColumnCount: gridColumnCount,
                                    isLikedTab: selectedTab == .liked,
                                    posterHeight: computedPosterH,
                                    reactionsVersion: reactionsVersion,
                                    palette: palette,
                                    appState: appState
                                )
                                .equatable()
                            }
                        }

                        if rowChunks.count > eagerCount {
                            LazyVStack(spacing: 16) {
                                ForEach(Array(rowChunks.dropFirst(eagerCount)), id: \.id) { chunk in
                                    ReactionChunkRowView(
                                        isActive: isActive,
                                        chunkID: chunk.id,
                                        items: chunk.items,
                                        gridColumnCount: gridColumnCount,
                                        isLikedTab: selectedTab == .liked,
                                        posterHeight: computedPosterH,
                                        reactionsVersion: reactionsVersion,
                                        palette: palette,
                                        appState: appState
                                    )
                                    .equatable()
                                }
                            }
                            .padding(.top, 16)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 6)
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
            appState.reconcileUnlinkedReactionsInBackground()
            PosterImageCache.shared.prefetch(urls: items.compactMap(\.posterURL))
        }
        .onChange(of: selectedTab) { _, _ in
            let current = selectedTab == .liked ? appState.likedReactionTitles : appState.dislikedReactionTitles
            PosterImageCache.shared.prefetch(urls: current.compactMap(\.posterURL))
        }
    }

    private func reactionTabPill(tab: ReactionTab, icon: String, count: Int, activeColor: Color) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                selectedTab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .bold))
                Text(tab.rawValue)
                    .font(.system(size: 13, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(isSelected ? Color.white.opacity(0.22) : palette.subtleFill, in: Capsule())
            }
            .foregroundStyle(isSelected ? .white : palette.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? activeColor.opacity(0.82) : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ReactionChunkRowView: View, Equatable {
    let isActive: Bool
    let chunkID: String
    let items: [StoredReactionTitle]
    let gridColumnCount: Int
    let isLikedTab: Bool
    let posterHeight: CGFloat
    let reactionsVersion: Int
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: ReactionChunkRowView, rhs: ReactionChunkRowView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.palette.isDark == rhs.palette.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.chunkID == rhs.chunkID
            && lhs.items.count == rhs.items.count
            && lhs.isLikedTab == rhs.isLikedTab
            && lhs.posterHeight == rhs.posterHeight
            && lhs.reactionsVersion == rhs.reactionsVersion
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        let cardTotalHeight = posterHeight + 63
        HStack(alignment: .top, spacing: 16) {
            ForEach(items) { entry in
                StoredReactionCardView(
                    entry: entry,
                    isLiked: isLikedTab,
                    userScore: entry.rezkaItem.flatMap { appState.userVotedScoresByTitleId[$0.id] },
                    posterHeight: posterHeight,
                    palette: palette,
                    onOpen: {
                        let openInBg = NSEvent.modifierFlags.contains(.command)
                        appState.openStoredReactionTitle(entry, activate: !openInBg)
                    },
                    onToggleLike: {
                        appState.toggleLikeForStoredReaction(entry)
                    },
                    onToggleDislike: {
                        appState.toggleDislikeForStoredReaction(entry)
                    }
                )
                .equatable()
                .frame(maxWidth: .infinity)
                .frame(height: cardTotalHeight)
            }
            if items.count < gridColumnCount {
                ForEach(0..<(gridColumnCount - items.count), id: \.self) { _ in
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: cardTotalHeight)
                }
            }
        }
    }
}

private struct StoredReactionCardView: View, Equatable {
    let entry: StoredReactionTitle
    let isLiked: Bool
    let userScore: Int?
    let posterHeight: CGFloat
    let palette: ThemePalette
    let onOpen: () -> Void
    let onToggleLike: () -> Void
    let onToggleDislike: () -> Void

    static func == (lhs: StoredReactionCardView, rhs: StoredReactionCardView) -> Bool {
        lhs.entry.id == rhs.entry.id
            && lhs.entry.posterURL == rhs.entry.posterURL
            && lhs.isLiked == rhs.isLiked
            && lhs.userScore == rhs.userScore
            && lhs.posterHeight == rhs.posterHeight
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .topLeading) {
                CachedPosterView(url: entry.posterURL, title: entry.title, cornerRadius: 13)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        if let userScore {
                            Text("★ \(userScore)/10")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.88), in: Capsule())
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            Button(action: onToggleLike) {
                                Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(isLiked ? .green : .white.opacity(0.86))
                                    .frame(width: 24, height: 24)
                                    .background(isLiked ? Color.green.opacity(0.28) : Color.black.opacity(0.64), in: Circle())
                                    .overlay(Circle().strokeBorder(isLiked ? Color.green.opacity(0.65) : Color.white.opacity(0.20), lineWidth: 0.7))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(isLiked ? "Убрать из «Нравится»" : "Перенести в «Нравится»")

                            Button(action: onToggleDislike) {
                                Image(systemName: !isLiked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(!isLiked ? .red : .white.opacity(0.82))
                                    .frame(width: 24, height: 24)
                                    .background(!isLiked ? Color.red.opacity(0.28) : Color.black.opacity(0.64), in: Circle())
                                    .overlay(Circle().strokeBorder(!isLiked ? Color.red.opacity(0.65) : Color.white.opacity(0.20), lineWidth: 0.7))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(!isLiked ? "Убрать из «Не моё»" : "Перенести в «Не моё»")
                        }
                    }
                    Spacer()
                }
                .padding(9)
            }
            .frame(maxWidth: .infinity)
            .frame(height: posterHeight)
            .clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if let year = entry.year {
                        Text(String(year))
                    }
                    if let g = entry.genres.first {
                        Text("· \(g)")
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
            onOpen()
        }
    }
}
