import SwiftUI
import AppKit
import RezkaCore

struct TabStripView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var tabManager: TabManager

    let themeMode: AppThemeMode
    let onSelectTheme: (AppThemeMode) -> Void
    let onToggleWindowZoom: () -> Void
    let onOpenNewHomeTab: () -> Void

    @LocalState private var draggedTabID: UUID?
    @LocalState private var dragStartIndex: Int?
    @LocalState private var dragTargetIndex: Int?
    @LocalState private var dragVisualOffset: CGFloat = 0
    @LocalState private var dragStepWidth: CGFloat = 0
    @LocalState private var isPlusHovering: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 74)

            GeometryReader { geo in
                let tabs = tabManager.tabs
                let rightGap: CGFloat = 14
                let plusButtonSize: CGFloat = 28
                let plusGap: CGFloat = 6
                let plusReserve: CGFloat = plusButtonSize + plusGap
                let usableTabsWidth = max(120, geo.size.width - rightGap - plusReserve)
                let pinnedCount = tabs.filter(\.isPinned).count
                let unpinnedCount = max(0, tabs.count - pinnedCount)
                let spacing: CGFloat = 6
                let totalSpacing = CGFloat(max(0, tabs.count - 1)) * spacing
                let pinnedWidth: CGFloat = 128
                let remainingForUnpinned = usableTabsWidth - CGFloat(pinnedCount) * pinnedWidth - totalSpacing
                let unpinnedWidth: CGFloat = unpinnedCount > 0
                    ? min(210, max(108, floor(remainingForUnpinned / CGFloat(unpinnedCount))))
                    : 210
                let tabsNaturalWidth = CGFloat(pinnedCount) * pinnedWidth
                    + CGFloat(unpinnedCount) * unpinnedWidth
                    + totalSpacing + (tabs.isEmpty ? 0 : 4)
                let stripWidth = min(usableTabsWidth, tabsNaturalWidth)

                HStack(spacing: 0) {
                    if !tabs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: spacing) {
                                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                                    let pillWidth = tab.isPinned ? pinnedWidth : unpinnedWidth
                                    let isDraggingThis = (draggedTabID == tab.id)
                                    let shiftX: CGFloat = isDraggingThis
                                        ? dragVisualOffset
                                        : neighborDisplacement(for: index)
                                    TabPillView(
                                        tab: tab,
                                        pillWidth: pillWidth,
                                        isActive: tabManager.activeTabID == tab.id,
                                        isDragging: isDraggingThis,
                                        isDark: palette.isDark,
                                        onSelect: { tabManager.selectTab(id: tab.id) },
                                        onPin: { tabManager.togglePin(id: tab.id) },
                                        onClose: { tabManager.closeTab(id: tab.id) },
                                        onDragChanged: { totalDeltaX in
                                            handleTabDragChanged(tabID: tab.id, totalDeltaX: totalDeltaX, pillWidth: pillWidth, spacing: spacing)
                                        },
                                        onDragEnded: {
                                            handleTabDragEnded()
                                        }
                                    )
                                    .equatable()
                                    .offset(x: shiftX)
                                    .zIndex(isDraggingThis ? 100 : 0)
                                    .animation(
                                        isDraggingThis ? nil : .spring(response: 0.24, dampingFraction: 0.86),
                                        value: dragTargetIndex
                                    )
                                }
                            }
                            .padding(.vertical, 3)
                        }
                        .frame(width: stripWidth, height: geo.size.height, alignment: .leading)
                        .background(TabStripWindowDragBlocker())
                        .padding(.trailing, plusGap)
                    }

                    // Кнопка «+» — новая вкладка / переход на Главную (как в браузере)
                    Button(action: onOpenNewHomeTab) {
                        Image(systemName: "plus")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(isPlusHovering ? palette.primaryText : palette.secondaryText)
                            .frame(width: plusButtonSize, height: plusButtonSize)
                            .background(
                                isPlusHovering ? palette.subtleFill.opacity(1.5) : palette.subtleFill.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.border.opacity(isPlusHovering ? 1.0 : 0.65), lineWidth: 0.7)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { isPlusHovering = $0 }
                    .help("Новая вкладка (Главная)")

                    // Пустая область верхней панели справа от «+» (до иконки темы):
                    // перетаскивание двигает окно, а двойной клик разворачивает окно на весь экран / возвращает прежний размер.
                    TitlebarEmptySpaceView(onDoubleClick: {
                        onToggleWindowZoom()
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                            onSelectTheme(mode)
                        } label: {
                            HStack {
                                Label(mode.displayName, systemImage: mode.iconName)
                                if themeMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: themeMode.iconName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 28, height: 28)
                        .background(palette.subtleFill, in: Circle())
                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Тема: \(themeMode.displayName)")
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

    private func neighborDisplacement(for index: Int) -> CGFloat {
        guard let start = dragStartIndex, let target = dragTargetIndex, dragStepWidth > 0 else {
            return 0
        }
        if target > start, index > start && index <= target {
            return -dragStepWidth
        }
        if target < start, index >= target && index < start {
            return dragStepWidth
        }
        return 0
    }

    private func handleTabDragChanged(tabID: UUID, totalDeltaX: CGFloat, pillWidth: CGFloat, spacing: CGFloat) {
        let currentTabs = tabManager.tabs
        guard let startIdx = currentTabs.firstIndex(where: { $0.id == tabID }) else { return }
        let step = pillWidth + spacing

        if draggedTabID != tabID {
            draggedTabID = tabID
            dragStartIndex = startIdx
            dragTargetIndex = startIdx
            dragStepWidth = step
        }

        let sameGroupIndices = currentTabs.indices.filter {
            currentTabs[$0].isPinned == currentTabs[startIdx].isPinned
        }
        let minGroupIdx = sameGroupIndices.first ?? startIdx
        let maxGroupIdx = sameGroupIndices.last ?? startIdx

        let minOffset = CGFloat(minGroupIdx - startIdx) * step
        let maxOffset = CGFloat(maxGroupIdx - startIdx) * step

        // Мягкое резиновое ограничение на краях группы
        let clampedOffset: CGFloat
        if totalDeltaX < minOffset {
            clampedOffset = minOffset + (totalDeltaX - minOffset) * 0.22
        } else if totalDeltaX > maxOffset {
            clampedOffset = maxOffset + (totalDeltaX - maxOffset) * 0.22
        } else {
            clampedOffset = totalDeltaX
        }
        dragVisualOffset = clampedOffset

        // Целевой индекс определяется плавно по смещению без мутации массива во время драга
        let rawTarget = startIdx + Int((clampedOffset / step).rounded())
        let newTarget = min(max(rawTarget, minGroupIdx), maxGroupIdx)
        if dragTargetIndex != newTarget {
            dragTargetIndex = newTarget
        }
    }

    private func handleTabDragEnded() {
        guard let draggedID = draggedTabID,
              let startIdx = dragStartIndex,
              let targetIdx = dragTargetIndex else {
            draggedTabID = nil
            dragStartIndex = nil
            dragTargetIndex = nil
            dragVisualOffset = 0
            dragStepWidth = 0
            return
        }

        let finalOffset = CGFloat(targetIdx - startIdx) * dragStepWidth
        let targetTabID: UUID? = (targetIdx != startIdx && tabManager.tabs.indices.contains(targetIdx))
            ? tabManager.tabs[targetIdx].id
            : nil

        // Плавно доводим перетаскиваемую вкладку точно в её конечную ячейку
        withAnimation(.easeOut(duration: 0.14)) {
            dragVisualOffset = finalOffset
        }

        // После приземления атомарно и без анимации фиксируем новый порядок в TabManager — 0 рывков
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                if let targetTabID {
                    tabManager.moveTab(fromID: draggedID, toID: targetTabID)
                }
                draggedTabID = nil
                dragStartIndex = nil
                dragTargetIndex = nil
                dragVisualOffset = 0
                dragStepWidth = 0
            }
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
    let isDragging: Bool
    let isDark: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onClose: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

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
            && lhs.isDragging == rhs.isDragging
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
                CachedPosterView(url: posterURL, title: "", cornerRadius: 3, maxPixelSize: 180)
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
                    .fill(
                        isDragging
                            ? (isDark
                                ? Color(red: 0.165, green: 0.178, blue: 0.218)
                                : Color.white)
                            : (isActive
                                ? palette.selectedFill
                                : (isHovering ? palette.subtleFill.opacity(1.3) : palette.subtleFill))
                    )
                if tab.progressFraction > 0.01 {
                    Rectangle()
                        .fill(palette.accent)
                        .frame(width: pillWidth * min(max(tab.progressFraction, 0), 1), height: 2.2)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    (isActive || isDragging) ? palette.accent.opacity(isDragging ? 0.75 : 0.45) : palette.border,
                    lineWidth: isDragging ? 1.1 : 0.75
                )
        )
        .shadow(color: isDragging ? Color.black.opacity(isDark ? 0.45 : 0.18) : .clear, radius: isDragging ? 8 : 0, y: isDragging ? 3 : 0)
        .scaleEffect(isDragging ? 1.02 : 1.0)
        .overlay(
            TabDragOverlayView(
                isActive: isActive,
                hasCloseButton: !tab.isPinned && (isHovering || isActive),
                isPinned: tab.isPinned,
                onSelect: onSelect,
                onPin: onPin,
                onClose: onClose,
                onDragChanged: onDragChanged,
                onDragEnded: onDragEnded
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { isHovering = $0 }
    }
}

/// Нативный AppKit-перехватчик клика и перетаскивания вкладки с `mouseDownCanMoveWindow = false`:
/// гарантирует, что перетаскивание вкладки в зоне titlebar НИКОГДА не двигает окно macOS.
private struct TabDragOverlayView: NSViewRepresentable {
    let isActive: Bool
    let hasCloseButton: Bool
    let isPinned: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onClose: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    func makeNSView(context: Context) -> TabDragNSView {
        let view = TabDragNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: TabDragNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: TabDragNSView) {
        view.isActive = isActive
        view.hasCloseButton = hasCloseButton
        view.isPinned = isPinned
        view.onSelect = onSelect
        view.onPin = onPin
        view.onClose = onClose
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
    }

    final class TabDragNSView: NSView {
        var isActive: Bool = false
        var hasCloseButton: Bool = false
        var isPinned: Bool = false
        var onSelect: (() -> Void)?
        var onPin: (() -> Void)?
        var onClose: (() -> Void)?
        var onDragChanged: ((CGFloat) -> Void)?
        var onDragEnded: (() -> Void)?

        private var dragStartScreenX: CGFloat = 0
        private var didStartDrag: Bool = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            // Пропускаем клики по кнопке закрытия «×» в правой части вкладки напрямую в SwiftUI Button
            if hasCloseButton && local.x >= bounds.width - 30 {
                return nil
            }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            // Переключаем вкладку мгновенно на mouseDown (как в Safari/Chrome),
            // не дожидаясь отпускания кнопки мыши и не теряя клик при микросдвиге курсора.
            if !isActive {
                onSelect?()
            }
            guard let win = self.window else { return }
            let wasMovable = win.isMovable
            win.isMovable = false
            defer {
                win.isMovable = wasMovable
            }

            dragStartScreenX = NSEvent.mouseLocation.x
            didStartDrag = false

            // Монопольный цикл отслеживания AppKit (как в Safari/Chrome):
            // пока зажата кнопка мыши на вкладке, ни NSWindow, ни NSTitlebarView, ни NSScrollView
            // не могут перехватить drag и сдвинуть окно.
            win.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: NSEvent.foreverDuration,
                mode: .eventTracking
            ) { [weak self] trackedEvent, stop in
                guard let self, let trackedEvent else {
                    stop.pointee = true
                    return
                }
                switch trackedEvent.type {
                case .leftMouseDragged:
                    let dx = NSEvent.mouseLocation.x - self.dragStartScreenX
                    if !self.didStartDrag && abs(dx) >= 5 {
                        self.didStartDrag = true
                    }
                    if self.didStartDrag {
                        self.onDragChanged?(dx)
                    }
                case .leftMouseUp:
                    stop.pointee = true
                default:
                    break
                }
            }

            if didStartDrag {
                didStartDrag = false
                onDragEnded?()
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let pinTitle = isPinned ? "Открепить вкладку" : "Закрепить вкладку"
            let pinItem = NSMenuItem(title: pinTitle, action: #selector(handlePinAction), keyEquivalent: "")
            pinItem.target = self
            menu.addItem(pinItem)

            let closeItem = NSMenuItem(title: "Закрыть вкладку", action: #selector(handleCloseAction), keyEquivalent: "")
            closeItem.target = self
            menu.addItem(closeItem)
            return menu
        }

        @objc private func handlePinAction() {
            onPin?()
        }

        @objc private func handleCloseAction() {
            onClose?()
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
            guard let win = self.window else { return }
            if event.clickCount == 2 {
                onDoubleClick?()
            } else {
                win.isMovable = true
                win.performDrag(with: event)
                win.isMovable = false
            }
        }
    }
}

/// Блокирует случайное перетаскивание окна при клике в зазоры (6 pt) между вкладками или 3 pt сверху/снизу.
private struct TabStripWindowDragBlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> BlockerNSView { BlockerNSView() }
    func updateNSView(_ nsView: BlockerNSView, context: Context) {}

    final class BlockerNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {}
    }
}
