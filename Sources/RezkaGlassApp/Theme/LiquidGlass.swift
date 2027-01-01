import SwiftUI
import AppKit
import RezkaCore

/// Нативный SwiftUI `DynamicProperty` поверх `SwiftUI.State<Value>` для сборки через CommandLineTools.
@propertyWrapper
public struct LocalState<Value>: DynamicProperty {
    private var storage: State<Value>

    public init(wrappedValue: Value) {
        self.storage = State(initialValue: wrappedValue)
    }

    public var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    public var projectedValue: Binding<Value> {
        storage.projectedValue
    }
}

/// Семантическая палитра оформления: Тёмная (Liquid Glass) и Светлая (чистый браузерный референс).
public struct ThemePalette: Sendable {
    public let isDark: Bool

    public init(isDark: Bool) {
        self.isDark = isDark
    }

    public var primaryText: Color {
        isDark ? .white : Color(red: 0.10, green: 0.12, blue: 0.16)
    }

    public var secondaryText: Color {
        isDark ? Color.white.opacity(0.74) : Color(red: 0.30, green: 0.34, blue: 0.42)
    }

    public var mutedText: Color {
        isDark ? Color.white.opacity(0.52) : Color(red: 0.46, green: 0.50, blue: 0.58)
    }

    public var accent: Color {
        isDark ? Color(red: 0.28, green: 0.76, blue: 1.0) : Color(red: 0.07, green: 0.43, blue: 0.86)
    }

    public var windowOverlay: Color {
        isDark ? Color.black.opacity(0.42) : Color(red: 0.955, green: 0.962, blue: 0.976).opacity(0.94)
    }

    public var sidebarOverlay: Color {
        isDark ? Color.black.opacity(0.38) : Color(red: 0.925, green: 0.935, blue: 0.955).opacity(0.92)
    }

    public var tabBarOverlay: Color {
        isDark ? Color.black.opacity(0.34) : Color(red: 0.91, green: 0.92, blue: 0.945).opacity(0.95)
    }

    public var subtleFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)
    }

    public var selectedFill: Color {
        isDark ? Color.white.opacity(0.17) : Color(red: 0.07, green: 0.43, blue: 0.86).opacity(0.14)
    }

    public var border: Color {
        isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.10)
    }

    public var divider: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.09)
    }
}

private struct ThemePaletteKey: EnvironmentKey {
    static let defaultValue = ThemePalette(isDark: true)
}

public extension EnvironmentValues {
    var themePalette: ThemePalette {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }
}

/// Нативный мост `NSVisualEffectView`.
public struct VisualEffectBlur: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .active
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

/// Адаптивная поверхность: в тёмной теме — обсидиановый Liquid Glass с бликом,
/// в светлой теме — чистая белая/матовая карточка с аккуратной границей и мягкой тенью.
public struct LiquidGlassSurface: ViewModifier {
    @Environment(\.themePalette) private var palette
    public var cornerRadius: CGFloat
    public var material: NSVisualEffectView.Material
    public var tintOpacity: Double
    public var forceDarkCinema: Bool
    public var clipContent: Bool

    public init(
        cornerRadius: CGFloat = 14,
        material: NSVisualEffectView.Material = .hudWindow,
        tintOpacity: Double = 0.05,
        forceDarkCinema: Bool = false,
        clipContent: Bool = true
    ) {
        self.cornerRadius = cornerRadius
        self.material = material
        self.tintOpacity = tintOpacity
        self.forceDarkCinema = forceDarkCinema
        self.clipContent = clipContent
    }

    public func body(content: Content) -> some View {
        let useDark = forceDarkCinema || palette.isDark
        content
            .background(
                ZStack {
                    if useDark {
                        // Настоящий `NSVisualEffectView` только для плавающих HUD/оверлеев поверх видео;
                        // для обычных карточек внутри ScrollView используем лёгкую полупрозрачную подложку
                        // (экономит десятки живых AppKit-слоёв и нагрузку на WindowServer при скролле).
                        if forceDarkCinema {
                            VisualEffectBlur(material: material, blendingMode: .withinWindow)
                            Color.black.opacity(0.36)
                        } else {
                            Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.78)
                        }
                        LinearGradient(
                            colors: [
                                Color.white.opacity(tintOpacity * 1.6),
                                Color.white.opacity(tintOpacity * 0.25),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    } else {
                        Color.white.opacity(0.92)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            )
            .modifier(OptionalRoundedClip(cornerRadius: cornerRadius, enabled: clipContent))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        useDark
                            ? LinearGradient(
                                colors: [
                                    Color.white.opacity(0.20),
                                    Color.white.opacity(0.08),
                                    Color.white.opacity(0.10)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [
                                    Color.black.opacity(0.09),
                                    Color.black.opacity(0.11)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                        lineWidth: useDark ? 0.6 : 0.8
                    )
            )
            .shadow(
                color: forceDarkCinema ? Color.black.opacity(0.30) : Color.clear,
                radius: forceDarkCinema ? 12 : 0,
                x: 0,
                y: forceDarkCinema ? 6 : 0
            )
    }
}

/// Нативная подложка тёмного матового стекла (`Dark Aqua`) для поповеров плеера:
/// принудительно переводит само окно `NSPopover` (включая стрелку и тень) в `NSAppearance.darkAqua`,
/// чтобы даже в светлой теме macOS и поверх ярких сцен был настоящий размытый тёмный эффект стекла.
public struct DarkAquaPopoverBackdrop: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> DarkPopoverEffectView {
        let view = DarkPopoverEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    public func updateNSView(_ nsView: DarkPopoverEffectView, context: Context) {
        nsView.applyDarkAppearance()
    }

    public final class DarkPopoverEffectView: NSVisualEffectView {
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyDarkAppearance()
        }

        func applyDarkAppearance() {
            let dark = NSAppearance(named: .darkAqua)
            if appearance != dark {
                appearance = dark
            }
            if let win = window, win.appearance != dark {
                win.appearance = dark
            }
        }
    }
}

public extension View {
    func playerCinemaPopoverSurface() -> some View {
        self
            .foregroundStyle(.white)
            .background {
                ZStack {
                    DarkAquaPopoverBackdrop()
                    Color(red: 0.05, green: 0.06, blue: 0.09).opacity(0.36)
                }
                .ignoresSafeArea()
            }
            .presentationBackground(.clear)
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
    }

    func liquidGlass(
        cornerRadius: CGFloat = 14,
        material: NSVisualEffectView.Material = .hudWindow,
        tintOpacity: Double = 0.05,
        forceDarkCinema: Bool = false,
        clipContent: Bool = true
    ) -> some View {
        modifier(LiquidGlassSurface(
            cornerRadius: cornerRadius,
            material: material,
            tintOpacity: tintOpacity,
            forceDarkCinema: forceDarkCinema,
            clipContent: clipContent
        ))
    }
}

private struct OptionalRoundedClip: ViewModifier {
    let cornerRadius: CGFloat
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
        }
    }
}

/// Читаемые бейджи рейтингов КП и IMDb с увеличенной типографикой.
public struct RatingBadgesView: View {
    public let ratings: RatingPair?
    public var compact: Bool = true
    public var forceDarkBackdrop: Bool = false
    public var isDark: Bool = true

    public init(ratings: RatingPair?, compact: Bool = true, forceDarkBackdrop: Bool = false, isDark: Bool = true) {
        self.ratings = ratings
        self.compact = compact
        self.forceDarkBackdrop = forceDarkBackdrop
        self.isDark = isDark
    }

    public var body: some View {
        if let ratings, !ratings.isEmpty {
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    if let kp = ratings.kinopoisk {
                        badge(
                            label: "КП",
                            score: kp.formattedValue,
                            votes: nil,
                            accent: Color(red: 1.0, green: 0.44, blue: 0.10)
                        )
                    }
                    if let imdb = ratings.imdb {
                        badge(
                            label: "IMDb",
                            score: imdb.formattedValue,
                            votes: nil,
                            accent: Color(red: 0.92, green: 0.70, blue: 0.06)
                        )
                    }
                }
            } else {
                HStack(spacing: 8) {
                    if let kp = ratings.kinopoisk {
                        badge(
                            label: "КП",
                            score: kp.formattedValue,
                            votes: kp.formattedVotes,
                            accent: Color(red: 1.0, green: 0.44, blue: 0.10)
                        )
                    }
                    if let imdb = ratings.imdb {
                        badge(
                            label: "IMDb",
                            score: imdb.formattedValue,
                            votes: imdb.formattedVotes,
                            accent: Color(red: 0.92, green: 0.70, blue: 0.06)
                        )
                    }
                }
            }
        }
    }

    private func badge(label: String, score: String, votes: String?, accent: Color) -> some View {
        let useDark = compact || forceDarkBackdrop || isDark
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: compact ? 11 : 13, weight: .bold))
                .foregroundStyle(accent)
            Text(score)
                .font(.system(size: compact ? 12 : 14, weight: .bold, design: .rounded))
                .foregroundStyle(useDark ? .white : Color(red: 0.10, green: 0.12, blue: 0.16))
            if let votes {
                Text("(\(votes))")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(useDark ? .white.opacity(0.68) : Color.black.opacity(0.55))
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, compact ? 7 : 11)
        .padding(.vertical, compact ? 3.5 : 5.5)
        .background(
            useDark ? Color.black.opacity(0.74) : accent.opacity(0.14),
            in: Capsule()
        )
        .overlay {
            if !compact {
                Capsule().strokeBorder(
                    useDark ? Color.white.opacity(0.18) : accent.opacity(0.32),
                    lineWidth: 0.75
                )
            }
        }
    }
}

/// Обработчик клика + `Cmd+Click` / клика колёсиком мыши для открытия в новой вкладке.
public struct CardClickModifier: NSViewRepresentable {
    public let onPrimaryClick: () -> Void
    public let onNewTabClick: () -> Void

    public func makeNSView(context: Context) -> ClickCaptureNSView {
        let view = ClickCaptureNSView()
        view.onPrimaryClick = onPrimaryClick
        view.onNewTabClick = onNewTabClick
        return view
    }

    public func updateNSView(_ nsView: ClickCaptureNSView, context: Context) {
        nsView.onPrimaryClick = onPrimaryClick
        nsView.onNewTabClick = onNewTabClick
    }
}

public final class ClickCaptureNSView: NSView {
    var onPrimaryClick: (() -> Void)?
    var onNewTabClick: (() -> Void)?

    public override var isOpaque: Bool { false }

    public override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            onNewTabClick?()
        } else {
            onPrimaryClick?()
        }
    }

    public override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onNewTabClick?()
        } else {
            super.otherMouseDown(with: event)
        }
    }
}

// MARK: - Горизонтальная карусель с плавными стрелками навигации по бокам при наведении

/// Единый диспетчер вертикальной прокрутки поверх горизонтальных полос без перехвата чужой инерции:
/// - Если вертикальный жест тачпада начался ВНЕ горизонтальной карусели (`phase == .began`),
///   монитор ставит маршрут `.nativePassthrough` и ВООБЩЕ НЕ вмешивается в поток событий и инерции (`momentumPhase`),
///   даже когда горизонтальные полки проезжают под неподвижным курсором (0 рывков и сбоев инерции ProMotion 120 Гц!).
/// - Если жест начался НАД горизонтальной каруселью и направлен по вертикали — весь жест вместе с `momentumPhase`
///   плавно доводится до родительского вертикального `NSScrollView`.
@MainActor
private final class VerticalScrollForwarder {
    static let shared = VerticalScrollForwarder()
    static var lastVerticalScrollTimestamp: CFTimeInterval = 0

    private struct Entry {
        weak var horizontalSV: NSScrollView?
        weak var parentVerticalSV: NSScrollView?
    }

    private enum GestureRoute {
        case idle
        case nativePassthrough
        case undecided(hsv: NSScrollView, psv: NSScrollView, win: NSWindow)
        case forwardToVertical(psv: NSScrollView, win: NSWindow)
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var monitor: Any?
    private var route: GestureRoute = .idle

    func register(horizontal: NSScrollView, parentVertical: NSScrollView) {
        entries = entries.filter { $0.value.horizontalSV != nil && $0.value.parentVerticalSV != nil }
        entries[ObjectIdentifier(horizontal)] = Entry(horizontalSV: horizontal, parentVerticalSV: parentVertical)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleScrollWheel(event)
            }
        }
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard let win = event.window else { return event }
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)
        if dy > dx && dy > 0.2 {
            Self.lastVerticalScrollTimestamp = CACurrentMediaTime()
        }

        // 1. Классическое дискретное колёсико мыши (без трекпадных фаз phase и momentumPhase)
        if event.phase == [] && event.momentumPhase == [] {
            route = .idle
            guard dy > dx else { return event }
            if let match = hitVisibleCarousel(at: event.locationInWindow, in: win) {
                match.psv.scrollWheel(with: event)
                return nil
            }
            return event
        }

        // 2. Начало нового жеста на трекпаде / Magic Mouse — определяем цель СТРОГО ОДИН РАЗ
        if event.phase == .began || event.phase == .mayBegin {
            if let match = hitVisibleCarousel(at: event.locationInWindow, in: win) {
                if dy > 0.1 || dx > 0.1 {
                    if dy > dx {
                        route = .forwardToVertical(psv: match.psv, win: win)
                        match.psv.scrollWheel(with: event)
                        return nil
                    } else {
                        route = .nativePassthrough
                        return event
                    }
                } else {
                    route = .undecided(hsv: match.hsv, psv: match.psv, win: win)
                    return event
                }
            } else {
                // Жест начался вне горизонтальной карусели — отдаём 100% жеста и его инерции нативному движку AppKit!
                route = .nativePassthrough
                return event
            }
        }

        // 3. Продолжение активного жеста или его инерции (momentumPhase)
        switch route {
        case .nativePassthrough:
            if event.momentumPhase == .ended || event.momentumPhase == .cancelled || event.phase == .cancelled {
                route = .idle
            }
            return event

        case .undecided(_, let psv, let targetWin):
            guard targetWin === win else {
                route = .idle
                return event
            }
            guard dy > 0.1 || dx > 0.1 else { return event }
            if dy > dx, !psv.isHiddenOrHasHiddenAncestor, Self.isEffectivelyVisible(psv) {
                route = .forwardToVertical(psv: psv, win: win)
                psv.scrollWheel(with: event)
                return nil
            } else {
                route = .nativePassthrough
                return event
            }

        case .forwardToVertical(let psv, let targetWin):
            guard targetWin === win, !psv.isHiddenOrHasHiddenAncestor, Self.isEffectivelyVisible(psv) else {
                route = .idle
                return event
            }
            if event.momentumPhase == .ended || event.momentumPhase == .cancelled || event.phase == .cancelled {
                route = .idle
            }
            psv.scrollWheel(with: event)
            return nil

        case .idle:
            // Если идёт чужая инерция (momentumPhase != []), НИКОГДА не перехватываем её на лету!
            if event.momentumPhase != [] {
                return event
            }
            // Редкий случай, когда macOS прислал `.changed` без `.began`
            if event.phase == .changed {
                if let match = hitVisibleCarousel(at: event.locationInWindow, in: win), dy > dx {
                    route = .forwardToVertical(psv: match.psv, win: win)
                    match.psv.scrollWheel(with: event)
                    return nil
                } else {
                    route = .nativePassthrough
                    return event
                }
            }
            return event
        }
    }

    private func hitVisibleCarousel(at loc: NSPoint, in win: NSWindow) -> (hsv: NSScrollView, psv: NSScrollView)? {
        var candidates: [(hsv: NSScrollView, psv: NSScrollView)] = []
        for entry in entries.values {
            guard let hsv = entry.horizontalSV,
                  let psv = entry.parentVerticalSV,
                  hsv.window === win,
                  !hsv.isHiddenOrHasHiddenAncestor,
                  !psv.isHiddenOrHasHiddenAncestor else { continue }
            let pt = hsv.convert(loc, from: nil)
            if hsv.bounds.contains(pt),
               Self.isEffectivelyVisible(hsv),
               Self.isEffectivelyVisible(psv) {
                candidates.append((hsv, psv))
            }
        }
        guard !candidates.isEmpty, let hitView = win.contentView?.hitTest(loc) else {
            return nil
        }
        for candidate in candidates where hitView.isDescendant(of: candidate.hsv) {
            return candidate
        }
        return nil
    }

    private static func isEffectivelyVisible(_ view: NSView) -> Bool {
        var cur: NSView? = view
        while let v = cur {
            if v.isHidden || v.alphaValue <= 0.01 { return false }
            if let layer = v.layer, layer.isHidden || layer.opacity <= 0.01 { return false }
            cur = v.superview
        }
        return true
    }

    func unregister(horizontal: NSScrollView) {
        entries.removeValue(forKey: ObjectIdentifier(horizontal))
        entries = entries.filter { $0.value.horizontalSV != nil && $0.value.parentVerticalSV != nil }
        if entries.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            self.route = .idle
        }
    }
}

@MainActor
final class CarouselArrowState: ObservableObject {
    @Published var isHovered: Bool = false
    @Published var canScrollLeft: Bool = false
    @Published var canScrollRight: Bool = false
}

@MainActor
final class HorizontalCarouselScrollController: ObservableObject {
    weak var scrollView: NSScrollView?
    private var endScrollObserver: NSObjectProtocol?
    let arrowState = CarouselArrowState()

    deinit {
        if let obs = endScrollObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func setHovered(_ hovering: Bool) {
        if hovering {
            refreshArrowState()
        }
        if arrowState.isHovered != hovering {
            arrowState.isHovered = hovering
        }
    }

    func refreshArrowState() {
        let state = boundsState()
        if arrowState.canScrollLeft != state.canLeft { arrowState.canScrollLeft = state.canLeft }
        if arrowState.canScrollRight != state.canRight { arrowState.canScrollRight = state.canRight }
    }

    func detach() {
        if let old = scrollView {
            VerticalScrollForwarder.shared.unregister(horizontal: old)
            scrollView = nil
        }
        if let obs = endScrollObserver {
            NotificationCenter.default.removeObserver(obs)
            endScrollObserver = nil
        }
    }

    func attach(to view: NSScrollView) {
        guard scrollView !== view else { return }
        if let old = scrollView {
            VerticalScrollForwarder.shared.unregister(horizontal: old)
        }
        if let obs = endScrollObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        scrollView = view
        view.verticalScrollElasticity = .none
        view.hasVerticalScroller = false

        var cursor = view.superview
        while let v = cursor {
            if let parentSV = v as? NSScrollView, parentSV !== view {
                VerticalScrollForwarder.shared.register(horizontal: view, parentVertical: parentSV)
                break
            }
            cursor = v.superview
        }

        endScrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: view,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshArrowState()
            }
        }
        refreshArrowState()
    }

    func boundsState() -> (canLeft: Bool, canRight: Bool) {
        guard let sv = scrollView, let docView = sv.documentView else {
            return (false, true)
        }
        let visible = sv.documentVisibleRect
        let docWidth = docView.bounds.width
        guard docWidth > visible.width + 6 else {
            return (false, false)
        }
        let canLeft = visible.minX > 4
        let canRight = visible.maxX < docWidth - 4
        return (canLeft, canRight)
    }

    func scrollToStart() {
        guard let sv = scrollView else { return }
        let clipView = sv.contentView
        let targetOrigin = NSPoint(x: 0, y: clipView.bounds.origin.y)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clipView.animator().setBoundsOrigin(targetOrigin)
        } completionHandler: { [weak self, weak sv] in
            Task { @MainActor in
                if let sv {
                    sv.reflectScrolledClipView(sv.contentView)
                }
                self?.refreshArrowState()
            }
        }
    }

    func scroll(direction: Int) {
        guard let sv = scrollView, let docView = sv.documentView else { return }
        let clipView = sv.contentView
        let visible = sv.documentVisibleRect
        let docWidth = docView.bounds.width
        let maxX = max(0, docWidth - visible.width)
        let step = max(240, visible.width * 0.78)
        let targetX = min(max(0, visible.minX + CGFloat(direction) * step), maxX)
        let targetOrigin = NSPoint(x: targetX, y: clipView.bounds.origin.y)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.30
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clipView.animator().setBoundsOrigin(targetOrigin)
        } completionHandler: { [weak self, weak sv] in
            Task { @MainActor in
                if let sv {
                    sv.reflectScrolledClipView(sv.contentView)
                }
                self?.refreshArrowState()
            }
        }
    }
}

private struct HorizontalScrollViewLocator: NSViewRepresentable {
    let controller: HorizontalCarouselScrollController

    func makeNSView(context: Context) -> LocatorNSView {
        let view = LocatorNSView()
        view.onFoundScrollView = { [weak controller] sv in
            Task { @MainActor in
                controller?.attach(to: sv)
            }
        }
        view.onDetachedFromWindow = { [weak controller] in
            Task { @MainActor in
                controller?.detach()
            }
        }
        return view
    }

    func updateNSView(_ nsView: LocatorNSView, context: Context) {
        nsView.locateIfNeeded()
    }

    final class LocatorNSView: NSView {
        var onFoundScrollView: ((NSScrollView) -> Void)?
        var onDetachedFromWindow: (() -> Void)?
        private weak var lastFound: NSScrollView?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            locateIfNeeded()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                lastFound = nil
                onDetachedFromWindow?()
            } else {
                locateIfNeeded()
            }
        }

        func locateIfNeeded() {
            var current: NSView? = superview
            while let v = current {
                if let sv = v as? NSScrollView {
                    if lastFound !== sv {
                        lastFound = sv
                        onFoundScrollView?(sv)
                    }
                    return
                }
                current = v.superview
            }
        }
    }
}

/// Пассивный трекер наведения на карусель (`hitTest == nil`),
/// который НИКОГДА не перехватывает клики по карточкам и жесты горизонтального скролла тачпада.
private struct PassiveHoverOverlay: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> PassiveHoverNSView {
        let v = PassiveHoverNSView()
        v.onHoverChanged = onHoverChanged
        return v
    }

    func updateNSView(_ nsView: PassiveHoverNSView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
    }

    final class PassiveHoverNSView: NSView {
        var onHoverChanged: ((Bool) -> Void)?
        private var trackingArea: NSTrackingArea?
        private var deferredHoverWork: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area = trackingArea {
                removeTrackingArea(area)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            deferredHoverWork?.cancel()
            // Не запускаем анимации появления стрелок каруселей во время быстрого вертикального скролла страницы
            let elapsedSinceScroll = CACurrentMediaTime() - VerticalScrollForwarder.lastVerticalScrollTimestamp
            if elapsedSinceScroll < 0.22 {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let win = self.window else { return }
                    let mouseInWin = win.mouseLocationOutsideOfEventStream
                    let pt = self.convert(mouseInWin, from: nil)
                    if self.bounds.contains(pt) {
                        self.onHoverChanged?(true)
                    }
                }
                deferredHoverWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
            } else {
                onHoverChanged?(true)
            }
        }

        override func mouseExited(with event: NSEvent) {
            deferredHoverWork?.cancel()
            onHoverChanged?(false)
        }
    }
}

/// Отключает горизонтальный резиновый отскок у основного вертикального `NSScrollView`,
/// чтобы лёгкое диагональное смещение пальцев на тачпаде не дёргало страницу по горизонтали,
/// и при смене `scrollToTopToken` надёжно сбрасывает прокрутку `NSScrollView` строго в начало (`y = 0`).
public struct VerticalScrollElasticityLock: NSViewRepresentable {
    public let scrollToTopToken: AnyHashable?

    public init(scrollToTopToken: AnyHashable? = nil) {
        self.scrollToTopToken = scrollToTopToken
    }

    public func makeNSView(context: Context) -> LockNSView {
        LockNSView()
    }

    public func updateNSView(_ nsView: LockNSView, context: Context) {
        nsView.configureIfNeeded()
        nsView.handleScrollToTopToken(scrollToTopToken)
    }

    public final class LockNSView: NSView {
        private weak var configuredSV: NSScrollView?
        private var lastToken: AnyHashable?
        private var hasInitializedToken = false
        private var resetGeneration: Int = 0

        public override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            configureIfNeeded()
        }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureIfNeeded()
        }

        func configureIfNeeded() {
            var cur: NSView? = superview
            while let v = cur {
                if let sv = v as? NSScrollView {
                    if configuredSV !== sv {
                        configuredSV = sv
                        sv.horizontalScrollElasticity = .none
                        sv.hasHorizontalScroller = false
                    }
                    return
                }
                cur = v.superview
            }
        }

        func handleScrollToTopToken(_ token: AnyHashable?) {
            guard let token else { return }
            if !hasInitializedToken {
                hasInitializedToken = true
                lastToken = token
                // При первом появлении вкладки также гарантируем старт с самого верха
                scheduleScrollToTop()
                return
            }
            if lastToken != token {
                lastToken = token
                scheduleScrollToTop()
            }
        }

        private func scheduleScrollToTop() {
            resetGeneration &+= 1
            let gen = resetGeneration
            performScrollToTopNow()
            // Повторяем на следующем runloop-тике и через 50 мс после пересчёта LazyVStack нового тайтла
            DispatchQueue.main.async { [weak self] in
                guard let self, self.resetGeneration == gen else { return }
                self.performScrollToTopNow()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.resetGeneration == gen else { return }
                self.performScrollToTopNow()
            }
        }

        private func performScrollToTopNow() {
            configureIfNeeded()
            guard let sv = configuredSV, let docView = sv.documentView else { return }
            let topY: CGFloat = docView.isFlipped
                ? 0
                : max(0, docView.bounds.height - sv.contentView.bounds.height)
            let targetPoint = NSPoint(x: 0, y: topY)
            if abs(sv.contentView.bounds.origin.y - topY) > 0.5 || sv.contentView.bounds.origin.x != 0 {
                sv.contentView.scroll(to: targetPoint)
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
    }
}

/// Лёгкий горизонтальный `ScrollView` без боковых стрелок, который прозрачно пробрасывает
/// вертикальную прокрутку родительскому вертикальному `List` / `ScrollView` (для чипов сезонов, жанров и фильтров).
public struct PassthroughHorizontalScrollView<Content: View>: View {
    private let content: () -> Content
    @StateObject private var controller = HorizontalCarouselScrollController()

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            content()
                .background(
                    HorizontalScrollViewLocator(controller: controller)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                )
        }
    }
}

/// Горизонтальный `ScrollView` с плавными кнопками `‹` / `›` по бокам,
/// которые появляются только при наведении на область карусели и листают плавно через CoreAnimation.
/// ВАЖНО:
/// - Наведение отслеживается через `PassiveHoverOverlay` (`hitTest == nil`), чтобы клики по карточкам
///   и горизонтальные жесты тачпада проходили на 100% нативно.
/// - Состояние кнопок изолировано в `CarouselArrowEdgeButton`, чтобы прохождение курсора
///   во время вертикального скролла НИКОГДА не перерисовывало `content()` (карточки).
public struct HorizontalArrowCarousel<Content: View>: View {
    private let arrowVerticalOffset: CGFloat
    private let forceDarkArrows: Bool
    private let resetScrollToken: Int
    private let content: () -> Content

    @StateObject private var controller = HorizontalCarouselScrollController()

    public init(
        arrowVerticalOffset: CGFloat = 0,
        forceDarkArrows: Bool = false,
        resetScrollToken: Int = 0,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.arrowVerticalOffset = arrowVerticalOffset
        self.forceDarkArrows = forceDarkArrows
        self.resetScrollToken = resetScrollToken
        self.content = content
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            content()
                .background(
                    HorizontalScrollViewLocator(controller: controller)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                )
        }
        .onChange(of: resetScrollToken) { _, _ in
            controller.scrollToStart()
        }
        .overlay {
            PassiveHoverOverlay { hovering in
                controller.setHovered(hovering)
            }
        }
        .overlay(alignment: .leading) {
            CarouselArrowEdgeButton(
                controller: controller,
                arrowState: controller.arrowState,
                direction: -1,
                systemName: "chevron.left",
                arrowVerticalOffset: arrowVerticalOffset,
                forceDarkArrows: forceDarkArrows
            )
        }
        .overlay(alignment: .trailing) {
            CarouselArrowEdgeButton(
                controller: controller,
                arrowState: controller.arrowState,
                direction: 1,
                systemName: "chevron.right",
                arrowVerticalOffset: arrowVerticalOffset,
                forceDarkArrows: forceDarkArrows
            )
        }
    }
}

private struct CarouselArrowEdgeButton: View {
    @Environment(\.themePalette) private var palette
    let controller: HorizontalCarouselScrollController
    @ObservedObject var arrowState: CarouselArrowState
    let direction: Int
    let systemName: String
    let arrowVerticalOffset: CGFloat
    let forceDarkArrows: Bool

    var body: some View {
        let isVisible = arrowState.isHovered && (direction < 0 ? arrowState.canScrollLeft : arrowState.canScrollRight)
        let darkStyle = forceDarkArrows || palette.isDark
        Button {
            controller.scroll(direction: direction)
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(darkStyle ? Color.white : Color(red: 0.12, green: 0.14, blue: 0.18))
                .frame(width: 38, height: 38)
                .background(
                    Circle()
                        .fill(darkStyle ? Color.black.opacity(0.76) : Color.white.opacity(0.94))
                )
                .overlay(
                    Circle()
                        .strokeBorder(darkStyle ? Color.white.opacity(0.24) : Color.black.opacity(0.14), lineWidth: 0.9)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .offset(y: arrowVerticalOffset)
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(isVisible ? 1 : 0.86)
        .allowsHitTesting(isVisible)
        .animation(.easeOut(duration: 0.16), value: isVisible)
    }
}
