import SwiftUI
import RezkaCore

struct LatestUpdatesView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    var isActive: Bool = true

    var body: some View {
        LatestUpdatesContentView(isActive: isActive, palette: palette, appState: appState)
            .equatable()
    }
}

/// Список обновлений сериалов не пересчитывает группировку по датам, пока раздел скрыт.
private struct LatestUpdatesContentView: View, Equatable {
    let isActive: Bool
    let palette: ThemePalette
    let appState: AppState

    static func == (lhs: LatestUpdatesContentView, rhs: LatestUpdatesContentView) -> Bool {
        if !lhs.isActive && !rhs.isActive {
            return lhs.palette.isDark == rhs.palette.isDark
        }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Последние обновления сериалов")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Новых серий: \(appState.unseenUpdateCount)")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                Toggle("Только мои сериалы", isOn: Binding(
                    get: { appState.filterUpdatesByBookmarked },
                    set: { appState.filterUpdatesByBookmarked = $0 }
                ))
                    .toggleStyle(.switch)

                Button("Отметить все просмотренными") {
                    appState.markAllUpdatesSeen()
                }
                .buttonStyle(.bordered)
                .disabled(appState.unseenUpdateCount == 0)

                Button {
                    Task { await appState.refreshSeriesUpdates(force: true) }
                } label: {
                    if appState.isLoadingSeriesUpdates {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(appState.isLoadingSeriesUpdates)
                .help("Синхронизировать обновления с сервером HDRezka")
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)

            if appState.antiBotChallengeURL != nil {
                HStack(spacing: 12) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.accent)
                    Text("Для загрузки обновлений сериалов требуется проверка безопасности зеркала во встроенном окне.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Button("Пройти проверку / Войти") {
                        appState.presentWebAuth(forAntiBot: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(14)
                .liquidGlass(cornerRadius: 12, material: .hudWindow, tintOpacity: 0.05)
                .padding(.horizontal, 26)
                .padding(.bottom, 12)
            }

            let list = Array(appState.filteredSeriesUpdates.prefix(20))
            let grouped = Dictionary(grouping: list, by: \.dateGroup)
            // Сохраняем точный хронологический порядок дат с сервера HDRezka (без перемешивания через Set)
            let orderedDates: [String] = {
                var seen = Set<String>()
                var result: [String] = []
                for item in list {
                    if seen.insert(item.dateGroup).inserted {
                        result.append(item.dateGroup)
                    }
                }
                return result
            }()

            if list.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bell.slash")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(palette.mutedText)
                    Text(appState.isLoadingSeriesUpdates ? "Синхронизация обновлений с HDRezka…" : "Нет обновлений по выбранному фильтру")
                        .font(.system(size: 15))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 90)
            } else {
                GeometryReader { scrollGeo in
                let viewportW = max(320, scrollGeo.size.width)
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(orderedDates, id: \.self) { date in
                            HStack(spacing: 8) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                Text(date.uppercased())
                                    .font(.system(size: 12, weight: .bold))
                                    .tracking(0.6)
                                    .foregroundStyle(palette.secondaryText)
                                Spacer()
                                Text("\((grouped[date] ?? []).count)")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundStyle(palette.mutedText)
                            }
                            .padding(.top, 10)
                            .padding(.bottom, 2)

                            ForEach(grouped[date] ?? []) { update in
                                updateRow(update)
                            }
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 24)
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
            if appState.seriesUpdates.isEmpty {
                await appState.refreshSeriesUpdates(force: true)
            }
        }
    }

    private func updateRow(_ update: SeriesUpdateItem) -> some View {
        HStack(spacing: 14) {
            Button {
                appState.openUpdateInTab(update)
            } label: {
                HStack(spacing: 14) {
                    Circle()
                        .fill(update.isSeen ? palette.mutedText.opacity(0.4) : Color.orange)
                        .frame(width: 9, height: 9)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(update.title)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            if update.isPersonalServerUpdate {
                                Text("Мои сериалы")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.88), in: Capsule())
                            }
                        }
                        HStack(spacing: 10) {
                            Text("Сезон \(update.seasonNumber) · \(update.episodeLabel)")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                            if let dub = update.dubbingName {
                                Text(dub)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(palette.subtleFill, in: Capsule())
                            }
                        }
                    }

                    Spacer(minLength: 12)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !update.isSeen {
                Button("Просмотрено") {
                    appState.markUpdateSeen(id: update.id)
                }
                .buttonStyle(.bordered)
            }

            Button("Открыть") {
                appState.openUpdateInTab(update)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.7)
        )
    }
}
