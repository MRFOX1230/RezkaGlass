import SwiftUI
import AppKit
import RezkaCore

/// Раздел «Загрузки»: активные загрузки с прогрессом + 6-колоночная сетка установленных офлайн-тайтлов
/// с большими постерами 2:3, информацией о занятой памяти, количестве серий и озвучке.
struct DownloadsView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var downloadManager: DownloadManager
    var isActive: Bool = true

    var body: some View {
        DownloadsContentView(isActive: isActive, palette: palette, appState: appState, downloadManager: downloadManager)
            .equatable()
    }
}

/// Скрытый раздел «Загрузки» не сканирует файлы и не пересчитывает прогресс на каждом тике загрузки.
private struct DownloadsContentView: View, Equatable {
    let isActive: Bool
    let palette: ThemePalette
    let appState: AppState
    let downloadManager: DownloadManager

    static func == (lhs: DownloadsContentView, rhs: DownloadsContentView) -> Bool {
        if !lhs.isActive && !rhs.isActive {
            return lhs.palette.isDark == rhs.palette.isDark
        }
        return false
    }

    private let gridColumnCount: Int = 6

    private struct DownloadRowChunk: Identifiable {
        let id: String
        let records: [OfflineTitleRecord]
    }

    private func chunkRecords(_ source: [OfflineTitleRecord], columns: Int) -> [DownloadRowChunk] {
        guard !source.isEmpty, columns > 0 else { return [] }
        var result: [DownloadRowChunk] = []
        result.reserveCapacity((source.count + columns - 1) / columns)
        var idx = 0
        while idx < source.count {
            let end = min(idx + columns, source.count)
            let slice = Array(source[idx..<end])
            result.append(DownloadRowChunk(id: "\(slice[0].id)-\(idx)-\(columns)", records: slice))
            idx = end
        }
        return result
    }

    var body: some View {
        let totalOccupiedBytes = downloadManager.offlineTitles.reduce(Int64(0)) { $0 + $1.totalBytes }
        let totalTitlesCount = downloadManager.offlineTitles.count
        let totalEpisodesCount = downloadManager.offlineTitles.reduce(0) { $0 + $1.episodes.count }

        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 10) {
                        Text("Загрузки")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(palette.primaryText)

                        if totalTitlesCount > 0 {
                            HStack(spacing: 5) {
                                Image(systemName: "internaldrive.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("\(Self.formatBytes(totalOccupiedBytes)) · \(totalTitlesCount) тайтл.")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.accent.opacity(0.14), in: Capsule())
                        }
                    }

                    Text("Офлайн-библиотека (\(totalEpisodesCount) файл.) · папка: \(appState.config.resolvedDownloadsDirectoryURL.path)")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Button {
                    let dir = appState.config.resolvedDownloadsDirectoryURL
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                } label: {
                    Label("Открыть папку", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            if let err = downloadManager.lastErrorBanner {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 26)
                .padding(.bottom, 10)
            }

            let activeTitleIds = orderedActiveTitleIds()
            let completedOnly = downloadManager.offlineTitles.filter { !activeTitleIds.contains($0.id) }

            if activeTitleIds.isEmpty && downloadManager.offlineTitles.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(palette.mutedText)
                    Text("Пока нет скачанных тайтлов")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Откройте любой фильм или сериал и нажмите «Скачать» — он появится здесь и будет доступен полностью офлайн.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 90)
            } else {
                let rowChunks = chunkRecords(completedOnly, columns: gridColumnCount)
                GeometryReader { scrollGeo in
                    let viewportW = max(320, scrollGeo.size.width)
                    let contentW = max(320, viewportW - 52)
                    let cardSpacing: CGFloat = 16
                    let cardW = floor(max(100, (contentW - cardSpacing * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount)))
                    let computedPosterH = round(cardW * 1.5)
                    let rowHeight = computedPosterH + 74

                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if !activeTitleIds.isEmpty {
                                Text("ЗАГРУЖАЮТСЯ СЕЙЧАС")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(palette.accent)
                                    .padding(.top, 4)

                                ForEach(activeTitleIds, id: \.self) { titleId in
                                    activeTitleDownloadRow(titleId: titleId)
                                        .frame(width: contentW, alignment: .leading)
                                }
                            }

                            if !completedOnly.isEmpty {
                                Text("УСТАНОВЛЕННЫЕ ОФЛАЙН")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.top, activeTitleIds.isEmpty ? 4 : 12)

                                ForEach(rowChunks) { chunk in
                                    OfflineTitleChunkRowView(
                                        isActive: isActive,
                                        chunkID: chunk.id,
                                        records: chunk.records,
                                        cardWidth: cardW,
                                        posterHeight: computedPosterH,
                                        palette: palette,
                                        onOpen: { rec in
                                            appState.openOfflineTitle(rec)
                                        },
                                        onRevealInFinder: { rec in
                                            if let folder = downloadManager.folderURL(for: rec.id) {
                                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                                            }
                                        },
                                        onDelete: { rec in
                                            downloadManager.deleteTitle(titleId: rec.id)
                                        }
                                    )
                                    .equatable()
                                    .frame(width: contentW, height: rowHeight, alignment: .topLeading)
                                }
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
            PosterImageCache.shared.prefetch(urls: downloadManager.offlineTitles.compactMap(\.posterDisplayURL))
        }
    }

    private func orderedActiveTitleIds() -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for job in downloadManager.jobs {
            if seen.insert(job.titleId).inserted {
                ids.append(job.titleId)
            }
        }
        return ids
    }

    private func activeTitleDownloadRow(titleId: String) -> some View {
        let titleJobs = downloadManager.jobsForTitle(titleId)
        let currentJob = titleJobs.first(where: {
            if case .downloading = $0.status { return true }
            if case .resolving = $0.status { return true }
            return false
        }) ?? titleJobs.first
        let remainingCount = downloadManager.remainingEpisodesCount(for: titleId)
        let existingOffline = downloadManager.offlineRecord(for: titleId)
        let titleText = existingOffline?.detailSnapshot.item.title ?? currentJob?.title ?? "Загрузка"
        let posterURL = existingOffline?.posterDisplayURL ?? currentJob?.posterURL

        return HStack(spacing: 14) {
            CachedPosterView(url: posterURL, title: titleText, cornerRadius: 8, maxPixelSize: 180)
                .frame(width: 54, height: 80)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(titleText)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    if remainingCount > 0 {
                        Text("Осталось серий: \(remainingCount)")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(palette.accent, in: Capsule())
                    }
                }

                if let job = currentJob {
                    HStack(spacing: 8) {
                        Text(job.isSeries ? "Сезон \(job.season) · Серия \(job.episode)" : "Фильм")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("· \(job.dubbingName)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                        Spacer()
                        Text(statusLabel(for: job))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                    }

                    ProgressView(value: job.progress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(palette.accent)
                }

                if let existingOffline, !existingOffline.episodes.isEmpty {
                    Text("Уже скачано серий: \(existingOffline.episodes.count) · \(Self.formatBytes(existingOffline.totalBytes))")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.mutedText)
                }
            }

            VStack(spacing: 6) {
                if let existingOffline {
                    Button("Открыть офлайн") {
                        appState.openOfflineTitle(existingOffline)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Отменить") {
                    downloadManager.cancelAllJobs(for: titleId)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(palette.isDark ? Color.white.opacity(0.055) : Color.white.opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(palette.accent.opacity(0.45), lineWidth: 0.9)
        )
    }

    private func statusLabel(for job: DownloadJob) -> String {
        switch job.status {
        case .queued:
            return "В очереди…"
        case .resolving:
            return "Подготовка потока…"
        case .downloading:
            let pct = Int((job.progress * 100).rounded())
            if job.totalBytes > 0 {
                return "\(pct)% · \(Self.formatBytes(job.bytesDownloaded)) / \(Self.formatBytes(job.totalBytes))"
            }
            return "\(pct)%"
        case .completed:
            return "Готово"
        case .failed(let msg):
            return "Ошибка: \(msg)"
        case .cancelled:
            return "Отменено"
        }
    }

    fileprivate static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

private struct OfflineTitleChunkRowView: View, Equatable {
    let isActive: Bool
    let chunkID: String
    let records: [OfflineTitleRecord]
    let cardWidth: CGFloat
    let posterHeight: CGFloat
    let palette: ThemePalette
    let onOpen: (OfflineTitleRecord) -> Void
    let onRevealInFinder: (OfflineTitleRecord) -> Void
    let onDelete: (OfflineTitleRecord) -> Void

    static func == (lhs: OfflineTitleChunkRowView, rhs: OfflineTitleChunkRowView) -> Bool {
        if !lhs.isActive && !rhs.isActive && lhs.palette.isDark == rhs.palette.isDark {
            return true
        }
        return lhs.isActive == rhs.isActive
            && lhs.chunkID == rhs.chunkID
            && lhs.records.count == rhs.records.count
            && lhs.records.map(\.totalBytes) == rhs.records.map(\.totalBytes)
            && lhs.records.map(\.episodes.count) == rhs.records.map(\.episodes.count)
            && lhs.cardWidth == rhs.cardWidth
            && lhs.posterHeight == rhs.posterHeight
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        let cardTotalHeight = posterHeight + 74
        HStack(alignment: .top, spacing: 16) {
            ForEach(records) { record in
                OfflineTitleGridCardView(
                    record: record,
                    cardWidth: cardWidth,
                    posterHeight: posterHeight,
                    palette: palette,
                    onOpen: { onOpen(record) },
                    onRevealInFinder: { onRevealInFinder(record) },
                    onDelete: { onDelete(record) }
                )
                .equatable()
                .frame(width: cardWidth, height: cardTotalHeight, alignment: .topLeading)
            }
        }
    }
}

private struct OfflineTitleGridCardView: View, Equatable {
    let record: OfflineTitleRecord
    let cardWidth: CGFloat
    let posterHeight: CGFloat
    let palette: ThemePalette
    let onOpen: () -> Void
    let onRevealInFinder: () -> Void
    let onDelete: () -> Void

    static func == (lhs: OfflineTitleGridCardView, rhs: OfflineTitleGridCardView) -> Bool {
        lhs.record.id == rhs.record.id
            && lhs.record.totalBytes == rhs.record.totalBytes
            && lhs.record.episodes.count == rhs.record.episodes.count
            && lhs.record.localPosterPath == rhs.record.localPosterPath
            && lhs.cardWidth == rhs.cardWidth
            && lhs.posterHeight == rhs.posterHeight
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        let item = record.detailSnapshot.item
        let validEpisodes = record.episodes
        let uniqueCount = max(1, record.uniqueEpisodeCount)
        let sizeText = DownloadsContentView.formatBytes(record.totalBytes)
        let qualityText = validEpisodes.first?.quality.rawValue ?? ""
        let dubNames = record.downloadedDubbingNames
        let dubLabel: String = dubNames.joined(separator: ", ")
        let seriesBadgeText: String = {
            guard record.detailSnapshot.isSeriesPlayer else {
                return dubNames.count > 1 ? "Фильм · \(dubNames.count) озв." : "Фильм"
            }
            if dubNames.count > 1 {
                return "\(uniqueCount) сер. · \(dubNames.count) озв."
            }
            return "\(uniqueCount) сер."
        }()

        VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .topLeading) {
                CachedPosterView(url: record.posterDisplayURL, title: item.title, cornerRadius: 13)
                    .frame(width: cardWidth, height: posterHeight)

                // Нижний градиент для читаемости бейджа серий и качества
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.72)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .cornerRadius(13)
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    // Верхний ряд: объём на диске слева + быстрые кнопки Finder / Удалить справа
                    HStack(spacing: 4) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "internaldrive.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text(sizeText)
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.black.opacity(0.72), in: Capsule())

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            Button(action: onRevealInFinder) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .frame(width: 24, height: 24)
                                    .background(Color.black.opacity(0.68), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)

                            Button(action: onDelete) {
                                Image(systemName: "trash.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.red.opacity(0.95))
                                    .frame(width: 24, height: 24)
                                    .background(Color.black.opacity(0.68), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()

                    // Нижний ряд: статус (кол-во серий / озвучек / фильм) + качество
                    HStack(spacing: 5) {
                        Text(seriesBadgeText)
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.84), in: Capsule())

                        if !qualityText.isEmpty {
                            Text(qualityText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.65), in: Capsule())
                        }
                    }
                }
                .padding(9)
            }
            .frame(width: cardWidth, height: posterHeight)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    if let y = item.year {
                        Text(String(y))
                    }
                    if !dubLabel.isEmpty {
                        Text("· \(dubLabel)")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            }
            .frame(width: cardWidth, height: 65, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
        .contextMenu {
            Button("Открыть офлайн", action: onOpen)
            Button("Показать в Finder", action: onRevealInFinder)
            Divider()
            Button("Удалить с диска", role: .destructive, action: onDelete)
        }
    }
}
