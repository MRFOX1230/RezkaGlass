import SwiftUI
import AppKit
import RezkaCore

struct TabStripView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager

    var body: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 74)

            GeometryReader { geo in
                let tabs = tabManager.tabs
                let rightGap: CGFloat = 16
                let usableWidth = max(160, geo.size.width - rightGap)
                let pinnedCount = tabs.filter(\.isPinned).count
                let unpinnedCount = max(0, tabs.count - pinnedCount)
                let spacing: CGFloat = 6
                let totalSpacing = CGFloat(max(0, tabs.count - 1)) * spacing
                let pinnedWidth: CGFloat = 128
                let remainingForUnpinned = usableWidth - CGFloat(pinnedCount) * pinnedWidth - totalSpacing
                let unpinnedWidth: CGFloat = unpinnedCount > 0
                    ? min(210, max(112, floor(remainingForUnpinned / CGFloat(unpinnedCount))))
                    : 210
                let tabsNaturalWidth = CGFloat(pinnedCount) * pinnedWidth
                    + CGFloat(unpinnedCount) * unpinnedWidth
                    + totalSpacing + 4
                let stripWidth = min(usableWidth, tabsNaturalWidth)

                ZStack(alignment: .leading) {
                    // Пустая область верхней панели позади и справа от вкладок (до иконки темы):
                    // перетаскивание двигает окно, а двойной клик разворачивает окно на весь экран / возвращает прежний размер.
                    TitlebarEmptySpaceView(onDoubleClick: {
                        appState.toggleWindowZoom()
                    })
                    .frame(width: geo.size.width, height: geo.size.height)

                    if !tabs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: spacing) {
                                ForEach(tabs) { tab in
                                    TabPillView(
                                        tab: tab,
                                        pillWidth: tab.isPinned ? pinnedWidth : unpinnedWidth,
                                        isActive: tabManager.activeTabID == tab.id,
                                        isDark: palette.isDark,
                                        onSelect: { tabManager.selectTab(id: tab.id) },
                                        onPin: { tabManager.togglePin(id: tab.id) },
                                        onClose: { tabManager.closeTab(id: tab.id) }
                                    )
                                    .equatable()
                                }
                            }
                            .padding(.vertical, 3)
                        }
                        .frame(width: stripWidth, height: geo.size.height, alignment: .leading)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                if !tabManager.closedTabStack.isEmpty {
                    Button {
                        _ = tabManager.reopenLastClosedTab()
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Восстановить закрытую вкладку (⌘⇧T)")
                }

                // Быстрый переключатель темы оформления — только иконка без текста и стрелки
                Menu {
                    ForEach(AppThemeMode.allCases) { mode in
                        Button {
                            appState.setThemeMode(mode)
                        } label: {
                            HStack {
                                Label(mode.displayName, systemImage: mode.iconName)
                                if appState.config.appearance.themeMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: appState.config.appearance.themeMode.iconName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 28, height: 28)
                        .background(palette.subtleFill, in: Circle())
                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Тема: \(appState.config.appearance.themeMode.displayName)")
            }
            .padding(.trailing, 10)
        }
        .frame(height: 44)
        .padding(.trailing, 6)
        .background(
            palette.isDark
                ? Color(red: 0.085, green: 0.09, blue: 0.112)
                : Color(red: 0.92, green: 0.93, blue: 0.955)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.75)
        }
    }

    private func shortThemeLabel(_ mode: AppThemeMode) -> String {
        switch mode {
        case .darkGlass: return "Тёмная"
        case .lightClean: return "Светлая"
        case .system: return "Авто"
        }
    }
}

private struct TabPillView: View, Equatable {
    @Environment(\.themePalette) private var palette
    let tab: TabSession
    let pillWidth: CGFloat
    let isActive: Bool
    let isDark: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onClose: () -> Void

    @LocalState private var isHovering = false

    static func == (lhs: TabPillView, rhs: TabPillView) -> Bool {
        lhs.tab.id == rhs.tab.id
            && lhs.pillWidth == rhs.pillWidth
            && lhs.tab.title == rhs.tab.title
            && lhs.tab.posterURL == rhs.tab.posterURL
            && lhs.tab.season == rhs.tab.season
            && lhs.tab.episode == rhs.tab.episode
            && lhs.tab.isPinned == rhs.tab.isPinned
            && lhs.tab.unreadUpdateCount == rhs.tab.unreadUpdateCount
            && lhs.isActive == rhs.isActive
            && lhs.isDark == rhs.isDark
    }

    var body: some View {
        HStack(spacing: 7) {
            if tab.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.accent)
            }

            if let posterURL = tab.posterURL {
                CachedPosterView(url: posterURL, title: "", cornerRadius: 3)
                    .frame(width: 16, height: 23)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(palette.border, lineWidth: 0.5)
                    )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.subtleFill)
                    Image(systemName: "film")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(palette.mutedText)
                }
                .frame(width: 16, height: 23)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(palette.border, lineWidth: 0.5)
                )
            }

            Text(tab.title)
                .font(.system(size: 13.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            if let ep = tab.episodeBadge {
                Text(ep)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(palette.subtleFill, in: Capsule())
                    .fixedSize()
            }

            if tab.unreadUpdateCount > 0 {
                Text("+\(tab.unreadUpdateCount)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.orange, in: Capsule())
                    .fixedSize()
            }

            if !tab.isPinned {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(isHovering ? palette.subtleFill : Color.clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity((isHovering || isActive) ? 1 : 0)
                .allowsHitTesting(isHovering || isActive)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: pillWidth, height: 32, alignment: .leading)
        .background(
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive ? palette.selectedFill : (isHovering ? palette.subtleFill.opacity(1.3) : palette.subtleFill))
                if tab.progressFraction > 0.01 {
                    GeometryReader { geo in
                        Rectangle()
                            .fill(palette.accent)
                            .frame(width: geo.size.width * tab.progressFraction, height: 2.2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? palette.accent.opacity(0.45) : palette.border, lineWidth: 0.75)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button(tab.isPinned ? "Открепить вкладку" : "Закрепить вкладку", action: onPin)
            Button("Закрыть вкладку", action: onClose)
        }
    }
}

private struct TitlebarEmptySpaceView: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> EmptyBarNSView {
        let view = EmptyBarNSView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: EmptyBarNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class EmptyBarNSView: NSView {
        var onDoubleClick: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
