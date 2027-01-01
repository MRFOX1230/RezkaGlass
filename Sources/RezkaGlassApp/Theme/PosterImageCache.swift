import SwiftUI
import AppKit
import ImageIO
import CoreImage
import CryptoKit

/// Высокопроизводительный двухуровневый кэш постеров (память `NSCache` + диск `Library/Caches/RezkaGlass/Posters`):
/// - Все дисковые чтения, декодирование и даунсэмплинг (`CGImageSourceCreateThumbnailAtIndex`) выполняются вне `@MainActor`.
/// - Дедупликация одновременных загрузок по одному и тому же URL.
/// - Отдельный кэш предварительно размытых фоновых постеров (`blurredBackdrop`) через CoreImage,
///   чтобы не гонять тяжёлый live `.blur(radius: 78)` на GPU при прокрутке страницы тайтла.
public final class PosterImageCache: @unchecked Sendable {
    public static let shared = PosterImageCache()

    private struct PrefetchItem: Equatable {
        let key: String
        let url: URL
        let maxPixelSize: Int
    }

    private let memoryCache = NSCache<NSString, NSImage>()
    private let backdropCache = NSCache<NSString, NSImage>()
    private let diskDirectory: URL
    private let lock = NSLock()
    private var headers: [String: String] = [:]
    private var inFlightTasks: [String: Task<(NSImage?, Bool), Never>] = [:]
    private var inFlightBackdrops: [URL: Task<NSImage?, Never>] = [:]
    private var pendingPrefetchQueue: [PrefetchItem] = []
    private var pendingPrefetchKeys: Set<String> = []
    private var isPrefetchWorkerRunning: Bool = false
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let urlSession: URLSession

    private init() {
        memoryCache.countLimit = 1800
        memoryCache.totalCostLimit = 300 * 1024 * 1024
        backdropCache.countLimit = 64
        backdropCache.totalCostLimit = 16 * 1024 * 1024

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.diskDirectory = caches.appendingPathComponent("RezkaGlass/Posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil // мы управляем дисковым кэшем сами, без двойной записи
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.timeoutIntervalForRequest = 15
        self.urlSession = URLSession(configuration: cfg)
    }

    public func updateHeaders(_ newHeaders: [String: String]) {
        lock.withLock {
            headers = newHeaders
        }
    }

    /// Ключ памяти учитывает и URL, и запрошенный размер: иначе маленький превью-постер (180 px)
    /// из истории или «Продолжить просмотр» подменял бы большой постер на странице тайтла и в каталоге.
    private func memoryCacheKey(for url: URL, maxPixelSize: Int) -> String {
        "\(url.absoluteString)|px=\(maxPixelSize)"
    }

    /// Мгновенная синхронная проверка памяти (для отрисовки на 1-м кадре без мигания скелетона).
    public func cachedImage(for url: URL, maxPixelSize: Int = 512) -> NSImage? {
        memoryCache.object(forKey: memoryCacheKey(for: url, maxPixelSize: maxPixelSize) as NSString)
    }

    /// Если запрошен крупный постер (например, 720px на странице тайтла), а в RAM уже есть постер карточки (512px),
    /// отдаёт его мгновенно на 1-м кадре без серой вспышки, пока фоном догружается 720px.
    public func fallbackCachedPreview(for url: URL, targetPixelSize: Int) -> NSImage? {
        if let exact = cachedImage(for: url, maxPixelSize: targetPixelSize) {
            return exact
        }
        if targetPixelSize > 512, let cardSized = cachedImage(for: url, maxPixelSize: 512) {
            return cardSized
        }
        if targetPixelSize <= 512, let heroSized = cachedImage(for: url, maxPixelSize: 720) {
            return heroSized
        }
        return nil
    }

    public func cachedBackdrop(for url: URL) -> NSImage? {
        backdropCache.object(forKey: url.absoluteString as NSString)
    }

    /// Фоново прогревает дисковый/сетевой кэш и предекодирует постеры в RAM (`memoryCache`) через единую LIFO-очередь:
    /// свежие видимые ряды при быстром скролле декодируются первыми, а пролистанные старые хвосты автоматически отбрасываются.
    public func prefetch(urls: [URL], maxPixelSize: Int = 512) {
        guard !urls.isEmpty else { return }
        var batch: [PrefetchItem] = []
        batch.reserveCapacity(urls.count)
        for url in urls {
            let key = memoryCacheKey(for: url, maxPixelSize: maxPixelSize)
            if memoryCache.object(forKey: key as NSString) == nil {
                batch.append(PrefetchItem(key: key, url: url, maxPixelSize: maxPixelSize))
            }
        }
        guard !batch.isEmpty else { return }

        var shouldStartWorker = false
        lock.withLock {
            var freshToPrepend: [PrefetchItem] = []
            freshToPrepend.reserveCapacity(batch.count)
            var seenInBatch = Set<String>()
            for item in batch where seenInBatch.insert(item.key).inserted {
                if inFlightTasks[item.key] != nil { continue }
                if pendingPrefetchKeys.contains(item.key) {
                    pendingPrefetchQueue.removeAll { $0.key == item.key }
                } else {
                    pendingPrefetchKeys.insert(item.key)
                }
                freshToPrepend.append(item)
            }
            if !freshToPrepend.isEmpty {
                // Новые запросы текущего экрана ставим в начало очереди (приоритет видимой области скролла)
                pendingPrefetchQueue.insert(contentsOf: freshToPrepend, at: 0)
                let maxQueueLimit = 160
                if pendingPrefetchQueue.count > maxQueueLimit {
                    let dropped = pendingPrefetchQueue.suffix(from: maxQueueLimit)
                    for d in dropped {
                        pendingPrefetchKeys.remove(d.key)
                    }
                    pendingPrefetchQueue.removeSubrange(maxQueueLimit..<pendingPrefetchQueue.count)
                }
            }
            if !isPrefetchWorkerRunning && !pendingPrefetchQueue.isEmpty {
                isPrefetchWorkerRunning = true
                shouldStartWorker = true
            }
        }

        guard shouldStartWorker else { return }
        Task.detached(priority: .utility) { [weak self] in
            await self?.runPrefetchWorker()
        }
    }

    private func runPrefetchWorker() async {
        var diskBatch = 0
        while true {
            let nextItem: PrefetchItem? = lock.withLock {
                guard !pendingPrefetchQueue.isEmpty else {
                    isPrefetchWorkerRunning = false
                    return nil
                }
                let item = pendingPrefetchQueue.removeFirst()
                pendingPrefetchKeys.remove(item.key)
                return item
            }
            guard let item = nextItem else { break }
            if memoryCache.object(forKey: item.key as NSString) != nil {
                continue
            }
            let (_, wasLocal) = await imageInternal(for: item.url, maxPixelSize: item.maxPixelSize)
            if wasLocal {
                diskBatch += 1
                if diskBatch % 6 == 0 {
                    await Task.yield()
                }
            } else {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    public func image(for url: URL, maxPixelSize: Int = 512) async -> NSImage? {
        await imageInternal(for: url, maxPixelSize: maxPixelSize).0
    }

    private func imageInternal(for url: URL, maxPixelSize: Int) async -> (NSImage?, Bool) {
        let memKey = memoryCacheKey(for: url, maxPixelSize: maxPixelSize)
        let key = memKey as NSString
        if let mem = memoryCache.object(forKey: key) {
            return (mem, true)
        }

        // Дедупликация параллельных запросов на один URL и один размер
        let existing: Task<(NSImage?, Bool), Never>? = lock.withLock { inFlightTasks[memKey] }
        if let existing {
            return await existing.value
        }

        let task = Task.detached(priority: .utility) { [weak self] () -> (NSImage?, Bool) in
            guard let self else { return (nil, true) }
            defer {
                self.lock.withLock {
                    _ = self.inFlightTasks.removeValue(forKey: memKey)
                }
            }

            // Локальные файлы (`file://`, например сохранённый офлайн-постер в папке загрузок) читаем напрямую с диска!
            if url.isFileURL {
                if let data = try? Data(contentsOf: url),
                   let localImg = Self.decodeDownsampled(data: data, maxPixelSize: maxPixelSize) {
                    let cost = Int(localImg.size.width * localImg.size.height * 4)
                    self.memoryCache.setObject(localImg, forKey: key, cost: max(1, cost))
                    return (localImg, true)
                }
                return (nil, true)
            }

            let fileURL = self.diskFileURL(for: url)
            if let data = try? Data(contentsOf: fileURL),
               let diskImg = Self.decodeDownsampled(data: data, maxPixelSize: maxPixelSize) {
                let cost = Int(diskImg.size.width * diskImg.size.height * 4)
                self.memoryCache.setObject(diskImg, forKey: key, cost: max(1, cost))
                return (diskImg, true)
            }

            var request = URLRequest(url: url, timeoutInterval: 15)
            let currentHeaders = self.lock.withLock { self.headers }
            // Никогда не отправляем cookies аккаунта HDRezka на сторонние хосты (IMDb/Amazon, AniList и т.д.)
            // — отправляем Cookie/Referer/Origin только на хост самого зеркала HDRezka.
            let mirrorHost = currentHeaders["Referer"].flatMap { URL(string: $0)?.host?.lowercased() }
            let targetHost = url.host?.lowercased()
            let isSameMirrorHost = (mirrorHost != nil && targetHost == mirrorHost)
            for (k, v) in currentHeaders {
                let lower = k.lowercased()
                if lower == "cookie" || lower == "origin" {
                    if isSameMirrorHost {
                        request.setValue(v, forHTTPHeaderField: k)
                    }
                } else if lower == "referer" {
                    let isRezkaCDN = targetHost?.contains("rezka") == true || isSameMirrorHost
                    if isRezkaCDN {
                        request.setValue(v, forHTTPHeaderField: k)
                    }
                } else {
                    request.setValue(v, forHTTPHeaderField: k)
                }
            }

            guard let (data, response) = try? await self.urlSession.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let img = Self.decodeDownsampled(data: data, maxPixelSize: maxPixelSize) else {
                return (nil, false)
            }

            let cost = Int(img.size.width * img.size.height * 4)
            self.memoryCache.setObject(img, forKey: key, cost: max(1, cost))
            try? data.write(to: fileURL, options: .atomic)
            return (img, false)
        }

        lock.withLock {
            inFlightTasks[memKey] = task
        }
        return await task.value
    }

    /// Предварительно размытый и насыщенный фоновый постер (120px + `CIColorControls` + `CIGaussianBlur`), кэшируется в памяти.
    /// Полностью устраняет live SwiftUI `.blur` и `.saturation` внутри `ScrollView` с экономией ~98% GPU.
    public func blurredBackdrop(for url: URL) async -> NSImage? {
        let key = url.absoluteString as NSString
        if let cached = backdropCache.object(forKey: key) {
            return cached
        }

        let existing: Task<NSImage?, Never>? = lock.withLock { inFlightBackdrops[url] }
        if let existing {
            return await existing.value
        }

        let task = Task.detached(priority: .utility) { [weak self] () -> NSImage? in
            guard let self else { return nil }
            defer {
                self.lock.withLock {
                    _ = self.inFlightBackdrops.removeValue(forKey: url)
                }
            }

            let baseImage: NSImage?
            if let fast = self.cachedImage(for: url, maxPixelSize: 512) ?? self.cachedImage(for: url, maxPixelSize: 720) {
                baseImage = fast
            } else {
                baseImage = await self.image(for: url, maxPixelSize: 512)
            }
            guard let baseImage,
                  let cgBase = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return nil
            }

            let ciInput = CIImage(cgImage: cgBase)
            // Даунсэмплим до ~120px ширины: мягкое размытие и насыщенность считаются один раз за <2мс
            let scale = min(1.0, 120.0 / max(1.0, ciInput.extent.width))
            let scaled = ciInput
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.30])
            let extent = scaled.extent

            let clamped = scaled.clampedToExtent()
            let blurred = clamped
                .applyingGaussianBlur(sigma: 14.0)
                .cropped(to: extent)

            guard let outCG = self.ciContext.createCGImage(blurred, from: extent) else {
                return baseImage
            }
            let result = NSImage(cgImage: outCG, size: NSSize(width: extent.width, height: extent.height))
            let cost = Int(extent.width * extent.height * 4)
            self.backdropCache.setObject(result, forKey: key, cost: max(1, cost))
            return result
        }

        lock.withLock {
            inFlightBackdrops[url] = task
        }
        return await task.value
    }

    private static func decodeDownsampled(data: Data, maxPixelSize: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return NSImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return NSImage(data: data)
        }
        // Предекодируем в нативный sRGB BGRA8888 bitmap на фоновом потоке,
        // чтобы CoreAnimation/Metal НЕ декодировал JPEG на Main Thread во время 120Hz прокрутки!
        let w = cgImage.width
        let h = cgImage.height
        if w > 0, h > 0,
           let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(
               data: nil,
               width: w,
               height: h,
               bitsPerComponent: 8,
               bytesPerRow: 0,
               space: colorSpace,
               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
           ) {
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            if let decoded = ctx.makeImage() {
                return NSImage(cgImage: decoded, size: NSSize(width: w, height: h))
            }
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: w, height: h))
    }

    private func diskFileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(name + ".img")
    }
}

/// Сверхлёгкий постер `2:3` без `@Environment` и без `.task` на закэшированных карточках:
/// - Если постер уже в RAM (`memoryCache`) — синхронный показ на 1-м кадре, 0 аллокаций `Task` при 120Hz скролле.
/// - Загрузка с диска/сети запускается только при отсутствии в памяти.
public struct CachedPosterView: View, Equatable {
    public let url: URL?
    public let title: String
    public var cornerRadius: CGFloat = 13
    public var maxPixelSize: Int = 512

    public static func == (lhs: CachedPosterView, rhs: CachedPosterView) -> Bool {
        lhs.url == rhs.url && lhs.cornerRadius == rhs.cornerRadius && lhs.maxPixelSize == rhs.maxPixelSize
    }

    @LocalState private var image: NSImage?
    @LocalState private var loadedURL: URL?
    @LocalState private var isExactResolution: Bool = false
    @LocalState private var loadTask: Task<Void, Never>?

    public init(url: URL?, title: String, cornerRadius: CGFloat = 13, maxPixelSize: Int = 512) {
        self.url = url
        self.title = title
        self.cornerRadius = cornerRadius
        self.maxPixelSize = maxPixelSize
        if let url, let exact = PosterImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
            self._image = LocalState(wrappedValue: exact)
            self._loadedURL = LocalState(wrappedValue: url)
            self._isExactResolution = LocalState(wrappedValue: true)
        } else if let url, let fallback = PosterImageCache.shared.fallbackCachedPreview(for: url, targetPixelSize: maxPixelSize) {
            self._image = LocalState(wrappedValue: fallback)
            self._loadedURL = LocalState(wrappedValue: url)
            self._isExactResolution = LocalState(wrappedValue: false)
        } else {
            self._image = LocalState(wrappedValue: nil)
            self._loadedURL = LocalState(wrappedValue: nil)
            self._isExactResolution = LocalState(wrappedValue: false)
        }
    }

    public var body: some View {
        let exactCached = url.flatMap { PosterImageCache.shared.cachedImage(for: $0, maxPixelSize: maxPixelSize) }
        let resolvedImage: NSImage? = {
            if let exactCached { return exactCached }
            if loadedURL == url, let image { return image }
            return url.flatMap { PosterImageCache.shared.fallbackCachedPreview(for: $0, targetPixelSize: maxPixelSize) }
        }()
        let needsAsyncFetch = (url != nil && exactCached == nil && !(loadedURL == url && isExactResolution))

        Group {
            if let resolvedImage {
                Image(nsImage: resolvedImage)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .onAppear {
                        if needsAsyncFetch { triggerLoadIfNeeded() }
                    }
            } else {
                Color.gray.opacity(0.14)
                    .onAppear {
                        triggerLoadIfNeeded()
                    }
                    .onDisappear {
                        loadTask?.cancel()
                        loadTask = nil
                    }
            }
        }
        .modifier(OptionalCornerClip(cornerRadius: cornerRadius))
        .onChange(of: url) { _, newURL in
            loadTask?.cancel()
            loadTask = nil
            guard let newURL else {
                image = nil
                loadedURL = nil
                isExactResolution = false
                return
            }
            if let exact = PosterImageCache.shared.cachedImage(for: newURL, maxPixelSize: maxPixelSize) {
                image = exact
                loadedURL = newURL
                isExactResolution = true
            } else if let preview = PosterImageCache.shared.fallbackCachedPreview(for: newURL, targetPixelSize: maxPixelSize) {
                image = preview
                loadedURL = newURL
                isExactResolution = false
                triggerLoadIfNeeded()
            } else {
                image = nil
                loadedURL = nil
                isExactResolution = false
                triggerLoadIfNeeded()
            }
        }
    }

    private func triggerLoadIfNeeded() {
        guard let targetURL = url else { return }
        if let cached = PosterImageCache.shared.cachedImage(for: targetURL, maxPixelSize: maxPixelSize) {
            image = cached
            loadedURL = targetURL
            isExactResolution = true
            return
        }
        loadTask?.cancel()
        let pixelLimit = maxPixelSize
        loadTask = Task {
            let loaded = await PosterImageCache.shared.image(for: targetURL, maxPixelSize: pixelLimit)
            guard !Task.isCancelled else { return }
            if self.url == targetURL, let loaded {
                self.image = loaded
                self.loadedURL = targetURL
                self.isExactResolution = true
            }
        }
    }
}

private struct OptionalCornerClip: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if cornerRadius > 0 {
            // Строгое обрезание по границам фрейма + аппаратный CALayer.cornerRadius без offscreen alpha-mask pass
            content
                .clipped()
                .cornerRadius(cornerRadius)
        } else {
            content.clipped()
        }
    }
}

/// Предварительно размытый фоновый постер для шапки страницы тайтла (нулевая нагрузка на GPU при скролле).
public struct PreblurredBackdropView: View {
    public let url: URL?
    @LocalState private var backdrop: NSImage?

    public init(url: URL?) {
        self.url = url
        if let url, let cached = PosterImageCache.shared.cachedBackdrop(for: url) {
            self._backdrop = LocalState(wrappedValue: cached)
        } else {
            self._backdrop = LocalState(wrappedValue: nil)
        }
    }

    public var body: some View {
        let resolved = backdrop ?? url.flatMap { PosterImageCache.shared.cachedBackdrop(for: $0) }
        Group {
            if let resolved {
                Image(nsImage: resolved)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            guard let url else {
                backdrop = nil
                return
            }
            if let cached = PosterImageCache.shared.cachedBackdrop(for: url) {
                if backdrop !== cached { backdrop = cached }
                return
            }
            let generated = await PosterImageCache.shared.blurredBackdrop(for: url)
            if !Task.isCancelled {
                self.backdrop = generated
            }
        }
    }
}
