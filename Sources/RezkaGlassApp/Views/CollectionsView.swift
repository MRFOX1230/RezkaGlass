import SwiftUI
import AppKit
import RezkaCore

struct CollectionsView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    let isActive: Bool

    var body: some View {
        CollectionsContentView(isActive: isActive, palette: palette, appState: appState)
            .equatable()
    }
}

/// Содержимое раздела «Подборки» не пересобирает списки и чипы, пока скрыто под другим экраном.
private struct CollectionsContentView: View, Equatable {
    let isActive: Bool
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: CollectionsContentView, rhs: CollectionsContentView) -> Bool {
        if !lhs.isActive && !rhs.isActive {
            return lhs.palette.isDark == rhs.palette.isDark
        }
        return false
    }

    @LocalState private var filterText: String = ""
    @LocalState private var containerWidth: CGFloat = 1280

    private var filteredCollections: [CollectionItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.collections }
        return appState.collections.filter { $0.title.lowercased().contains(q) }
    }

    private var collectionColumnCount: Int {
        containerWidth >= 1480 ? 4 : 3
    }

    private func chunkCollections(_ source: [CollectionItem], columns: Int) -> [CollectionRowChunk] {
        guard !source.isEmpty else { return [] }
        let step = max(1, columns)
        var result: [CollectionRowChunk] = []
        result.reserveCapacity((source.count + step - 1) / step)
        var idx = 0
        while idx < source.count {
            let end = min(idx + step, source.count)
            let slice = Array(source[idx..<end])
            let id = "\(idx)-\(slice.first?.id ?? "")-\(slice.count)"
            result.append(CollectionRowChunk(id: id, items: slice))
            idx = end
        }
        return result
    }

    private func chunkMediaItems(_ source: [MediaItem], columns: Int) -> [CollectionMediaRowChunk] {
        guard !source.isEmpty else { return [] }
        let step = max(1, columns)
        var result: [CollectionMediaRowChunk] = []
        result.reserveCapacity((source.count + step - 1) / step)
        var idx = 0
        while idx < source.count {
            let end = min(idx + step, source.count)
            let slice = Array(source[idx..<end])
            let id = "\(idx)-\(slice.first?.id ?? "")-\(slice.count)"
            result.append(CollectionMediaRowChunk(id: id, items: slice))
            idx = end
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            if let selected = appState.selectedCollection {
                collectionDetailHeader(for: selected)
                Divider().overlay(palette.divider)
                collectionDetailBody
            } else {
                collectionsListHeader
                Divider().overlay(palette.divider)
                collectionsListBody
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if abs(containerWidth - geo.size.width) > 4 {
                            containerWidth = geo.size.width
                        }
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        if abs(containerWidth - newWidth) > 4 {
                            containerWidth = newWidth
                        }
                    }
            }
        )
        .onAppear {
            if isActive && appState.collections.isEmpty && !appState.isLoadingCollections {
                Task { await appState.refreshCollections(force: false) }
            }
        }
        .onChange(of: isActive) { _, active in
            if active && appState.collections.isEmpty && !appState.isLoadingCollections {
                Task { await appState.refreshCollections(force: false) }
            }
        }
    }

    // MARK: - Collections List

    private var collectionsListHeader: some View {
        HStack(spacing: 12) {
            Text("Подборки")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(palette.primaryText)

            if !appState.collections.isEmpty {
                Text("\(filteredCollections.count)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(palette.subtleFill, in: Capsule())
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.mutedText)
                if isActive {
                    TextField("Фильтр подборок…", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.primaryText)
                } else {
                    Text(filterText.isEmpty ? "Фильтр подборок…" : filterText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(filterText.isEmpty ? palette.mutedText : palette.primaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !filterText.isEmpty {
                    Button {
                        filterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.mutedText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: 220)
            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.7)
            )

            Button {
                Task { await appState.refreshCollections(force: true) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Обновить")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.7)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(appState.isLoadingCollections)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var collectionsListBody: some View {
        GeometryReader { scrollGeo in
            let viewportW = max(320, scrollGeo.size.width)
            let items = filteredCollections
            let cols = viewportW >= 1480 ? 4 : 3
            let usableWidth = max(600, viewportW - 48)
            let spacing: CGFloat = 18
            let cardWidth = floor((usableWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols))
            let cardHeight = floor(cardWidth * 0.56)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    if appState.isLoadingCollections && appState.collections.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Загрузка подборок с HDRezka…")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 80)
                    } else if items.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: 40))
                                .foregroundStyle(palette.mutedText)
                            Text(appState.collectionsError ?? (filterText.isEmpty ? "Подборки не загружены" : "Ничего не найдено по запросу «\(filterText)»"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Button("Повторить") {
                                Task { await appState.refreshCollections(force: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    } else {
                        let chunks = chunkCollections(items, columns: cols)
                        let eagerCount = min(14, chunks.count)

                        // Первые 14 рядов (до 56 карточек) монтируются сразу в VStack для плавного 120 Гц скролла
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(chunks.prefix(eagerCount)) { chunk in
                                CollectionChunkRowView(
                                    chunk: chunk,
                                    columns: cols,
                                    spacing: spacing,
                                    cardHeight: cardHeight,
                                    palette: palette,
                                    onOpen: { appState.openCollection($0) }
                                )
                                .equatable()
                                .frame(height: cardHeight)
                            }
                        }

                        if chunks.count > eagerCount {
                            LazyVStack(alignment: .leading, spacing: 18) {
                                ForEach(chunks.dropFirst(eagerCount)) { chunk in
                                    CollectionChunkRowView(
                                        chunk: chunk,
                                        columns: cols,
                                        spacing: spacing,
                                        cardHeight: cardHeight,
                                        palette: palette,
                                        onOpen: { appState.openCollection($0) }
                                    )
                                    .equatable()
                                    .frame(height: cardHeight)
                                }
                            }
                        }

                        if appState.hasMoreCollections && filterText.isEmpty {
                            HStack {
                                Spacer()
                                if appState.isLoadingMoreCollections {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("Загрузка следующих подборок…")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                } else {
                                    Button("Загрузить ещё подборки") {
                                        Task { await appState.loadMoreCollections() }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .onAppear {
                                Task { await appState.loadMoreCollections() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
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

    // MARK: - Collection Detail

    private func collectionDetailHeader(for collection: CollectionItem) -> some View {
        HStack(spacing: 12) {
            Button {
                appState.closeSelectedCollection()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .bold))
                    Text("Подборки")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.subtleFill, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Text(collection.title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)

            if let count = collection.count {
                Text("\(count)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(palette.subtleFill, in: Capsule())
            }

            Spacer()

            Picker("Сортировка", selection: Binding(
                get: { appState.selectedCollectionSort },
                set: { appState.setSelectedCollectionSort($0) }
            )) {
                ForEach(CatalogSort.allCases) { sort in
                    Text(sort.displayName).tag(sort)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 164)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var collectionDetailBody: some View {
        GeometryReader { scrollGeo in
            let viewportW = max(320, scrollGeo.size.width)
            let cols = 6
            let usableWidth = max(600, viewportW - 48)
            let spacing: CGFloat = 16
            let cardWidth = floor((usableWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols))
            let posterHeight = floor(cardWidth * 1.5)
            let cardTotalHeight = posterHeight + 63

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 20) {
                    if appState.isLoadingSelectedCollection && appState.selectedCollectionItems.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Загрузка тайтлов подборки…")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 80)
                    } else if appState.selectedCollectionItems.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "film.stack")
                                .font(.system(size: 40))
                                .foregroundStyle(palette.mutedText)
                            Text("В этой подборке пока нет доступных тайтлов")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    } else {
                        let _ = appState.titleReactionsVersion
                        let chunks = chunkMediaItems(appState.selectedCollectionItems, columns: cols)
                        let eagerCount = min(8, chunks.count)

                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(chunks.prefix(eagerCount)) { chunk in
                                collectionMediaRow(chunk: chunk, cols: cols, spacing: spacing, posterHeight: posterHeight, cardTotalHeight: cardTotalHeight)
                            }
                        }

                        if chunks.count > eagerCount {
                            LazyVStack(alignment: .leading, spacing: 20) {
                                ForEach(chunks.dropFirst(eagerCount)) { chunk in
                                    collectionMediaRow(chunk: chunk, cols: cols, spacing: spacing, posterHeight: posterHeight, cardTotalHeight: cardTotalHeight)
                                }
                            }
                        }

                        if appState.hasMoreSelectedCollectionPages {
                            HStack {
                                Spacer()
                                if appState.isLoadingMoreSelectedCollection {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("Загрузка следующих тайтлов…")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                } else {
                                    Button("Загрузить ещё") {
                                        Task { await appState.loadSelectedCollection(reset: false) }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .onAppear {
                                Task { await appState.loadSelectedCollection(reset: false) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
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

    private func collectionMediaRow(
        chunk: CollectionMediaRowChunk,
        cols: Int,
        spacing: CGFloat,
        posterHeight: CGFloat,
        cardTotalHeight: CGFloat
    ) -> some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(chunk.items) { item in
                MediaCardView(
                    item: item,
                    ratings: appState.ratingsByTitleId[item.id] ?? item.embeddedRatings,
                    onOpen: { appState.openInTab(item, activate: true) },
                    onOpenNewTab: { appState.openInTab(item, activate: false) },
                    palette: palette,
                    onQuickPreview: { appState.presentQuickPreview(for: item) },
                    bookmarkFolders: appState.bookmarkFolders,
                    onAddToFolder: { folder in appState.addCardItemToBookmarkFolder(item, folder: folder) },
                    isLiked: appState.isTitleLiked(item),
                    isDisliked: appState.isTitleDisliked(item),
                    isBookmarked: appState.isTitleBookmarked(item),
                    onToggleLike: { appState.toggleLikeForTitle(item) },
                    onToggleDislike: { appState.toggleDislikeForTitle(item) },
                    onQuickBookmark: { appState.quickToggleBookmark(for: item) },
                    fixedPosterHeight: posterHeight
                )
                .equatable()
                .frame(maxWidth: .infinity)
                .frame(height: cardTotalHeight)
            }
            if chunk.items.count < cols {
                ForEach(0..<(cols - chunk.items.count), id: \.self) { _ in
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: cardTotalHeight)
                }
            }
        }
        .frame(height: cardTotalHeight)
    }
}

private struct CollectionRowChunk: Identifiable {
    let id: String
    let items: [CollectionItem]
}

private struct CollectionMediaRowChunk: Identifiable {
    let id: String
    let items: [MediaItem]
}

private struct CollectionChunkRowView: View, Equatable {
    let chunk: CollectionRowChunk
    let columns: Int
    let spacing: CGFloat
    let cardHeight: CGFloat
    let palette: ThemePalette
    let onOpen: (CollectionItem) -> Void

    static func == (lhs: CollectionChunkRowView, rhs: CollectionChunkRowView) -> Bool {
        lhs.chunk.id == rhs.chunk.id
            && lhs.columns == rhs.columns
            && lhs.cardHeight == rhs.cardHeight
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(chunk.items) { collection in
                CollectionCardView(
                    collection: collection,
                    cardHeight: cardHeight,
                    palette: palette,
                    onOpen: { onOpen(collection) }
                )
                .equatable()
                .frame(maxWidth: .infinity)
            }
            if chunk.items.count < columns {
                ForEach(0..<(columns - chunk.items.count), id: \.self) { _ in
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: cardHeight)
                }
            }
        }
    }
}

private struct CollectionCardView: View, Equatable {
    let collection: CollectionItem
    let cardHeight: CGFloat
    let palette: ThemePalette
    let onOpen: () -> Void

    static func == (lhs: CollectionCardView, rhs: CollectionCardView) -> Bool {
        lhs.collection.id == rhs.collection.id
            && lhs.collection.title == rhs.collection.title
            && lhs.collection.coverURL == rhs.collection.coverURL
            && lhs.collection.count == rhs.collection.count
            && lhs.cardHeight == rhs.cardHeight
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedPosterView(url: collection.coverURL, title: collection.title, cornerRadius: 0)
                .frame(maxWidth: .infinity)
                .frame(height: cardHeight)

            LinearGradient(
                colors: [
                    Color.clear,
                    Color.black.opacity(0.28),
                    Color.black.opacity(0.86)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()
                    if let count = collection.count {
                        Text("\(count)")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.70), in: Capsule())
                    }
                }

                Spacer()

                Text(collection.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
        }
        .frame(height: cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onOpen)
    }
}
