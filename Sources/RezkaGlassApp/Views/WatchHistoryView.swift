import SwiftUI
import RezkaCore

/// Экран «История просмотров», загружающий историю напрямую с серверов HDRezka (`/continue/`)
/// и объединяющий её с точным локальным таймкодом на этом Mac.
struct WatchHistoryView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("История просмотров")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text(subtitleText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                if !appState.isAuthenticated {
                    Button("Войти в аккаунт HDRezka") {
                        appState.presentNativeLoginScreen()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    Task { await appState.refreshWatchHistory(force: true) }
                } label: {
                    HStack(spacing: 6) {
                        if appState.isLoadingHistory {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("Обновить с HDRezka")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(appState.isLoadingHistory)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            if let msg = appState.historyStatusMessage, appState.serverWatchHistory.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: appState.isAuthenticated ? "info.circle.fill" : "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.accent)
                    Text(msg)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    if !appState.isAuthenticated {
                        Button("Открыть экран входа") {
                            appState.presentNativeLoginScreen()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(palette.isDark ? Color(red: 0.09, green: 0.10, blue: 0.13) : Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.8)
                )
                .padding(.horizontal, 26)
                .padding(.bottom, 14)
            }

            // Нативный AppKit-backed List (виртуализированный NSTableView):
            // переиспользует ~15 видимых ячеек вместо удержания 800+ SwiftUI-строк в памяти — железные 120 Гц!
            List {
                // 1. Серверная история HDRezka (/continue/)
                if !appState.serverWatchHistory.isEmpty {
                    Text("Синхронизировано с серверов HDRezka (\(appState.serverWatchHistory.count))")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .padding(.bottom, 4)
                        .listRowInsets(EdgeInsets(top: 6, leading: 26, bottom: 4, trailing: 26))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    ForEach(appState.serverWatchHistory) { entry in
                        ServerHistoryRowView(
                            entry: entry,
                            ratings: appState.ratingsByTitleId[entry.item.id] ?? entry.item.embeddedRatings,
                            palette: palette,
                            onOpenDetail: {
                                appState.openServerHistoryEntry(entry, autoPlay: false, enterFullscreen: false)
                            },
                            onOpenInBackgroundTab: {
                                appState.openInTab(entry.item, activate: false)
                            },
                            onRemove: {
                                appState.removeServerHistoryEntry(entry)
                            },
                            onContinueFullscreen: {
                                appState.openServerHistoryEntry(entry, autoPlay: true, enterFullscreen: true)
                            }
                        )
                        .equatable()
                        .listRowInsets(EdgeInsets(top: 5, leading: 26, bottom: 5, trailing: 26))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                // 2. Локальный прогресс на этом Mac
                if !appState.continueWatching.isEmpty {
                    Text("Недавний прогресс на этом Mac")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .padding(.top, appState.serverWatchHistory.isEmpty ? 0 : 14)
                        .padding(.bottom, 4)
                        .listRowInsets(EdgeInsets(top: 6, leading: 26, bottom: 4, trailing: 26))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    ForEach(appState.continueWatching) { record in
                        LocalProgressRowView(
                            record: record,
                            palette: palette,
                            onOpenDetail: {
                                appState.resumeProgress(record, autoPlay: false, enterFullscreen: false)
                            },
                            onRemove: {
                                appState.removeLocalContinueWatching(record)
                            },
                            onContinueFullscreen: {
                                appState.resumeProgress(record, autoPlay: true, enterFullscreen: true)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 5, leading: 26, bottom: 5, trailing: 26))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                if appState.serverWatchHistory.isEmpty && appState.continueWatching.isEmpty && !appState.isLoadingHistory {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 38, weight: .light))
                            .foregroundStyle(palette.mutedText)
                        Text("История просмотров пуста")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                        Text("Войдите в аккаунт HDRezka или начните просмотр любого фильма или сериала.")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 70)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .task {
            if appState.serverWatchHistory.isEmpty {
                await appState.refreshBookmarksAndHistory()
            }
        }
    }

    private var subtitleText: String {
        if appState.isAuthenticated {
            return "Записи с сервера HDRezka (/continue/): \(appState.serverWatchHistory.count)"
        }
        return "Гостевой режим · Войдите в аккаунт для загрузки серверной истории HDRezka"
    }
}

/// Лёгкая строка серверной истории фиксированной высоты — без `NSVisualEffectView` и AppKit `NSButton`,
/// что обеспечивает плавный скролл 120 Гц даже при 800+ записях.
private struct ServerHistoryRowView: View, Equatable {
    let entry: ServerWatchHistoryEntry
    let ratings: RatingPair?
    let palette: ThemePalette
    let onOpenDetail: () -> Void
    let onOpenInBackgroundTab: () -> Void
    let onRemove: () -> Void
    let onContinueFullscreen: () -> Void

    static func == (lhs: ServerHistoryRowView, rhs: ServerHistoryRowView) -> Bool {
        lhs.entry.id == rhs.entry.id
            && lhs.entry.item.posterURL == rhs.entry.item.posterURL
            && lhs.entry.watchedInfo == rhs.entry.watchedInfo
            && lhs.ratings == rhs.ratings
            && lhs.palette.isDark == rhs.palette.isDark
    }

    var body: some View {
        let cardFill = palette.isDark
            ? Color(red: 0.095, green: 0.105, blue: 0.135)
            : Color.white

        HStack(spacing: 14) {
            // Вся область строки (кроме правых кнопок) открывает страницу тайтла
            Button(action: onOpenDetail) {
                HStack(spacing: 16) {
                    CachedPosterView(url: entry.item.posterURL, title: entry.item.title, cornerRadius: 9)
                        .frame(width: 58, height: 86)
                        .clipped()
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 0.6)
                        )

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(entry.item.title)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)

                            if let year = entry.item.year {
                                Text("(\(String(year)))")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(palette.secondaryText)
                            }

                            if let ratings {
                                RatingBadgesView(ratings: ratings, compact: true)
                            }
                        }

                        HStack(spacing: 10) {
                            Text(entry.watchedInfo)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)

                            if let dub = entry.dubbingName, !dub.isEmpty {
                                Text(dub)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(palette.subtleFill, in: Capsule())
                            }
                        }

                        if !entry.watchDateText.isEmpty {
                            Text("Дата просмотра: \(entry.watchDateText)")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.mutedText)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Button(action: onOpenInBackgroundTab) {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 32, height: 28)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
                .help("Открыть в фоновой вкладке")

                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 32, height: 28)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
                .help("Удалить запись из истории на сервере HDRezka")

                Button(action: onContinueFullscreen) {
                    Text("Продолжить")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .frame(height: 28)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Сразу открыть нужную серию с места остановки во весь экран")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 112)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.75)
        )
    }
}

private struct LocalProgressRowView: View {
    let record: WatchProgressRecord
    let palette: ThemePalette
    let onOpenDetail: () -> Void
    let onRemove: () -> Void
    let onContinueFullscreen: () -> Void

    var body: some View {
        let cardFill = palette.isDark
            ? Color(red: 0.095, green: 0.105, blue: 0.135)
            : Color.white

        HStack(spacing: 14) {
            Button(action: onOpenDetail) {
                HStack(spacing: 16) {
                    CachedPosterView(url: record.posterURL, title: record.title, cornerRadius: 9)
                        .frame(width: 54, height: 80)
                        .clipped()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.title)
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)

                        HStack(spacing: 8) {
                            if record.contentType.isEpisodic {
                                Text("Сезон \(record.season) · Серия \(record.episode)")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            }
                            if let dub = record.dubbingName {
                                Text(dub)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                            }
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(palette.subtleFill)
                                    .frame(height: 4)
                                Capsule()
                                    .fill(palette.accent)
                                    .frame(width: max(0, min(1, record.progressFraction)) * geo.size.width, height: 4)
                            }
                        }
                        .frame(maxWidth: 260, maxHeight: 4)
                    }

                    Spacer(minLength: 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 32, height: 28)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
                .help("Убрать с локальной полки «Продолжить просмотр»")

                Button(action: onContinueFullscreen) {
                    Text("Продолжить")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .frame(height: 28)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Сразу продолжить с места остановки во весь экран")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 106)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.75)
        )
    }
}
