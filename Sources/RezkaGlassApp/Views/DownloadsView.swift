import SwiftUI
import AppKit
import RezkaCore

/// Раздел «Загрузки» (установленные офлайн-тайтлы + активные загрузки с прогрессом серии и остатком серий).
struct DownloadsView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var downloadManager: DownloadManager

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Загрузки")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Установленные офлайн-тайтлы · папка: \(appState.config.resolvedDownloadsDirectoryURL.path)")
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
                    Text("Откройте любой фильм или сериал и нажмите «Скачать» (одиночная серия или фильм) — он появится здесь и будет доступен полностью офлайн.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 90)
            } else {
                List {
                    if !activeTitleIds.isEmpty {
                        Text("ЗАГРУЖАЮТСЯ СЕЙЧАС")
                            .font(.system(size: 11.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(palette.accent)
                            .padding(.top, 6)
                            .padding(.bottom, 4)
                            .listRowInsets(EdgeInsets(top: 0, leading: 26, bottom: 0, trailing: 26))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        ForEach(activeTitleIds, id: \.self) { titleId in
                            activeTitleDownloadRow(titleId: titleId)
                                .listRowInsets(EdgeInsets(top: 5, leading: 26, bottom: 5, trailing: 26))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    if !completedOnly.isEmpty {
                        Text("УСТАНОВЛЕННЫЕ ОФЛАЙН")
                            .font(.system(size: 11.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(palette.secondaryText)
                            .padding(.top, activeTitleIds.isEmpty ? 6 : 16)
                            .padding(.bottom, 4)
                            .listRowInsets(EdgeInsets(top: 0, leading: 26, bottom: 0, trailing: 26))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        ForEach(completedOnly) { record in
                            offlineTitleRow(record: record)
                                .listRowInsets(EdgeInsets(top: 5, leading: 26, bottom: 5, trailing: 26))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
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
            CachedPosterView(url: posterURL, title: titleText, cornerRadius: 8)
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

    private func offlineTitleRow(record: OfflineTitleRecord) -> some View {
        let item = record.detailSnapshot.item
        let validCount = record.episodes.filter(\.fileExistsOnDisk).count
        let dubsText = record.downloadedDubbingNames.joined(separator: ", ")

        return HStack(spacing: 14) {
            CachedPosterView(url: record.posterDisplayURL, title: item.title, cornerRadius: 8)
                .frame(width: 54, height: 80)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    if let y = item.year {
                        Text(String(y))
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Text("Офлайн")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16), in: Capsule())
                }

                HStack(spacing: 8) {
                    Text(record.detailSnapshot.isSeriesPlayer ? "Скачано серий: \(validCount)" : "Фильм скачан")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("· \(Self.formatBytes(record.totalBytes))")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                    if !dubsText.isEmpty {
                        Text("· \(dubsText)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.mutedText)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Button("Открыть") {
                    appState.openOfflineTitle(record)
                }
                .buttonStyle(.borderedProminent)

                if let folder = downloadManager.folderURL(for: record.id) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .help("Показать в Finder")
                }

                Button(role: .destructive) {
                    downloadManager.deleteTitle(titleId: record.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .help("Удалить скачанные файлы с диска")
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(palette.isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.84))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.75)
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onTapGesture {
            appState.openOfflineTitle(record)
        }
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

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
