import SwiftUI
import AppKit
import RezkaCore

struct SidebarView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @LocalState private var showProfilePopover = false

    private static let cachedAppIcon: NSImage? = {
        guard let iconURL = Bundle.main.url(forResource: "AppIcon1024", withExtension: "png") else { return nil }
        return NSImage(contentsOf: iconURL)
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                if let nsIcon = Self.cachedAppIcon {
                    Image(nsImage: nsIcon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 36, height: 36)
                } else {
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 34, height: 34)
                        .background(palette.selectedFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 0.75)
                        )
                }
                Text("RezkaGlass")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.primaryText)
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)

            // Основные разделы (крупная типографика 14.5pt)
            VStack(spacing: 4) {
                ForEach(SidebarSection.allCases) { section in
                    sidebarRow(section)
                }
            }
            .padding(.horizontal, 10)

            Divider().overlay(palette.divider).padding(.horizontal, 14)

            // Категории
            VStack(alignment: .leading, spacing: 4) {
                Text("КАТЕГОРИИ")
                    .font(.system(size: 11.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(palette.mutedText)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)

                ForEach(ContentType.allCases, id: \.self) { type in
                    categoryButton(title: type.displayName, type: type, icon: icon(for: type))
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Кнопка входа / управления аккаунтом строго внутри приложения
            if appState.isAuthenticated {
                Button {
                    showProfilePopover.toggle()
                } label: {
                    HStack(spacing: 11) {
                        ZStack {
                            if let avatarURL = appState.accountAvatarURL {
                                CachedPosterView(url: avatarURL, title: "", cornerRadius: 18, maxPixelSize: 180)
                                    .frame(width: 36, height: 36)
                                    .clipShape(Circle())
                            } else {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: appState.isPremiumAccount
                                                ? [Color.orange.opacity(0.85), Color.yellow.opacity(0.65)]
                                                : [palette.accent.opacity(0.85), palette.accent.opacity(0.45)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 36, height: 36)
                                    .overlay {
                                        if let first = appState.accountNickname?.first {
                                            Text(String(first).uppercased())
                                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                                .foregroundStyle(.white)
                                        } else {
                                            Image(systemName: "person.fill")
                                                .font(.system(size: 16, weight: .semibold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                            }
                        }
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    appState.isPremiumAccount ? Color.orange.opacity(0.75) : Color.green.opacity(0.65),
                                    lineWidth: 1.5
                                )
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(appState.accountNickname ?? "Аккаунт HDRezka")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(appState.isPremiumAccount ? Color.orange : Color.green)
                                    .frame(width: 6, height: 6)
                                Text(appState.isPremiumAccount ? "Premium" : "В сети")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(appState.isPremiumAccount ? Color.orange : palette.secondaryText)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(palette.subtleFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showProfilePopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            showProfilePopover = false
                            appState.presentWebAuth(forAntiBot: false)
                        } label: {
                            Label("Обновить сессию во встроенном окне", systemImage: "shield.lefthalf.filled")
                                .font(.system(size: 13, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            showProfilePopover = false
                            appState.presentNativeLoginScreen()
                        } label: {
                            Label("Сменить аккаунт / зеркало", systemImage: "person.badge.key")
                                .font(.system(size: 13, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider()

                        Button {
                            showProfilePopover = false
                            Task { await appState.logoutSession() }
                        } label: {
                            Label("Выйти из аккаунта", systemImage: "rectangle.portrait.and.arrow.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .frame(width: 270)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            } else {
                Button {
                    appState.presentNativeLoginScreen()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 16))
                            .foregroundStyle(palette.accent)
                        Text("Войти в HDRezka")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .liquidGlass(cornerRadius: 11, material: .hudWindow, tintOpacity: 0.05)
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }
        }
        .frame(width: 236)
        .background(
            palette.isDark
                ? Color(red: 0.075, green: 0.08, blue: 0.098)
                : Color(red: 0.93, green: 0.94, blue: 0.96)
        )
        .overlay(alignment: .trailing) {
            Rectangle().fill(palette.divider).frame(width: 0.75)
        }
    }

    private func sidebarRow(_ section: SidebarSection) -> some View {
        let isSelected = tabManager.activeTabID == nil
            && appState.selectedSection == section
            && (section != .home || appState.filter.contentType == nil)
        return Button {
            appState.selectedSection = section
            tabManager.showCatalogHome()
            if section == .home {
                let hadSearchOrCategory = !appState.searchQuery.isEmpty
                    || !appState.searchSuggestions.isEmpty
                    || appState.filter.contentType != nil
                    || appState.filter.genre != nil
                    || appState.filter.year != nil
                appState.searchQuery = ""
                appState.searchSuggestions = []
                appState.filter.contentType = nil
                appState.filter.genre = nil
                appState.activeGenreDisplayTitle = nil
                appState.filter.year = nil
                appState.filter.page = 1
                if hadSearchOrCategory {
                    appState.switchCatalogPage(force: false)
                }
            } else if section == .collections {
                Task { await appState.refreshCollections(force: false) }
            } else if section == .bookmarks {
                Task { await appState.refreshBookmarkFoldersAndItems(force: false) }
            } else if section == .history {
                Task { await appState.refreshWatchHistory(force: false) }
            } else if section == .updates {
                Task { await appState.refreshSeriesUpdates(force: false) }
            } else if section == .reactions {
                appState.reconcileUnlinkedReactionsInBackground()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: section.iconName)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                    .frame(width: 20)
                Text(section.rawValue)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if section == .updates && appState.unseenUpdateCount > 0 {
                    Text("\(appState.unseenUpdateCount)")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange, in: Capsule())
                } else if section == .downloads && downloadManager.activeDownloadCount > 0 {
                    Text("\(downloadManager.activeDownloadCount)")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.accent, in: Capsule())
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? palette.selectedFill : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? palette.border : Color.clear, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func categoryButton(title: String, type: ContentType?, icon: String) -> some View {
        let isSelected = appState.selectedSection == .home && appState.filter.contentType == type && tabManager.activeTabID == nil
        return Button {
            appState.selectedSection = .home
            appState.filter.contentType = type
            appState.filter.genre = nil
            appState.activeGenreDisplayTitle = nil
            appState.filter.page = 1
            tabManager.showCatalogHome()
            appState.switchCatalogPage(force: false)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13.5))
                    .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.primaryText : palette.secondaryText)
                Spacer()
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? palette.selectedFill : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func icon(for type: ContentType) -> String {
        switch type {
        case .movie: return "film"
        case .series: return "tv"
        case .cartoon: return "sparkles"
        case .anime: return "wand.and.stars"
        }
    }
}
