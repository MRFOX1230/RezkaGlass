import Foundation
import AppKit

public enum AppUpdateState: Equatable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case downloading(version: String, progress: Double)
    case installing(version: String)
    case relaunching(version: String)
    case error(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing, .relaunching:
            return true
        case .idle, .upToDate, .error:
            return false
        }
    }
}

/// Автоматическая проверка и тихая установка обновлений RezkaGlass из GitHub Releases
/// без открытия окна DMG и ручного перетаскивания: скачивает DMG, монтирует его в фоне
/// (`hdiutil attach -nobrowse -noautoopen`), копирует новый `.app`, заменяет текущий бандл
/// и автоматически перезапускает приложение.
@MainActor
public final class AppUpdater: ObservableObject {
    public static let repoOwner = "MRFOX1230"
    public static let repoName = "RezkaGlass"
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!

    @Published public private(set) var state: AppUpdateState = .idle
    @Published public private(set) var latestKnownVersion: String?

    public var onStatusBanner: ((String) -> Void)?
    public var onBeforeRelaunch: (() -> Void)?

    private var periodicTask: Task<Void, Never>?
    private var activeUpdateTask: Task<Void, Never>?

    public init() {}

    public var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "1.0.0"
    }

    public var currentBuildNumber: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "100"
    }

    public var formattedCurrentVersion: String {
        "\(currentVersion) (\(currentBuildNumber))"
    }

    /// Запускает или останавливает фоновую проверку обновлений (при запуске и каждые 6 часов).
    public func configureAutoCheck(enabled: Bool) {
        periodicTask?.cancel()
        periodicTask = nil
        guard enabled else { return }

        periodicTask = Task { [weak self] in
            // Небольшая задержка после старта, чтобы не нагружать запуск приложения.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if !self.state.isBusy {
                    await self.checkForUpdates(manual: false)
                }
                // Повторная проверка каждые 6 часов
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
            }
        }
    }

    /// Проверяет наличие новой версии на GitHub Releases и при нахождении сразу запускает
    /// скачивание, установку и автоматический перезапуск.
    public func checkForUpdates(manual: Bool) async {
        guard !state.isBusy else { return }
        state = .checking

        do {
            var request = URLRequest(url: Self.latestReleaseAPIURL)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("RezkaGlass/\(currentVersion)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw UpdaterError.network("Некорректный ответ сервера обновлений.")
            }
            if http.statusCode == 404 {
                state = .upToDate(checkedAt: Date())
                return
            }
            guard (200...299).contains(http.statusCode) else {
                throw UpdaterError.network("GitHub API вернул статус \(http.statusCode).")
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let remoteVersion = Self.normalizeVersion(release.tagName)
            latestKnownVersion = remoteVersion

            guard Self.isRemoteVersionNewer(remote: remoteVersion, current: currentVersion) else {
                state = .upToDate(checkedAt: Date())
                return
            }

            guard let dmgAsset = Self.pickDMGAsset(from: release.assets),
                  let downloadURL = URL(string: dmgAsset.browserDownloadURL) else {
                throw UpdaterError.missingAsset("В релизе v\(remoteVersion) не найден файл .dmg.")
            }

            onStatusBanner?("Найдено обновление RezkaGlass \(remoteVersion) — скачивание и установка…")
            await downloadInstallAndRelaunch(version: remoteVersion, downloadURL: downloadURL)
        } catch is CancellationError {
            state = .idle
        } catch {
            if manual {
                state = .error(error.localizedDescription)
            } else {
                // В фоновом режиме не засоряем UI сетевыми ошибками
                state = .idle
            }
        }
    }

    private func downloadInstallAndRelaunch(version: String, downloadURL: URL) async {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension.lowercased() == "app" else {
            state = .error("Автообновление доступно только при запуске из RezkaGlass.app.")
            return
        }

        let parentDir = bundleURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            state = .error("Нет прав на запись в папку \(parentDir.path). Переместите RezkaGlass.app в /Applications.")
            return
        }

        state = .downloading(version: version, progress: 0)

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RezkaGlassUpdate-\(UUID().uuidString)", isDirectory: true)
        let dmgFileURL = workDir.appendingPathComponent("RezkaGlass-\(version).dmg")

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            var request = URLRequest(url: downloadURL)
            request.timeoutInterval = 180
            request.setValue("RezkaGlass/\(currentVersion)", forHTTPHeaderField: "User-Agent")

            // Скачиваем DMG напрямую на диск через нативный URLSessionDownloadTask (на максимальной скорости канала,
            // без побайтового await на MainActor).
            let downloadedTempURL = try await Self.downloadFileFast(request: request) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .downloading(let v, _) = self.state, v == version {
                        self.state = .downloading(version: version, progress: progress)
                    }
                }
            }
            if FileManager.default.fileExists(atPath: dmgFileURL.path) {
                try? FileManager.default.removeItem(at: dmgFileURL)
            }
            try FileManager.default.moveItem(at: downloadedTempURL, to: dmgFileURL)
            state = .downloading(version: version, progress: 1.0)

            // Тихое монтирование DMG и извлечение нового .app вне main thread
            state = .installing(version: version)
            onStatusBanner?("Установка RezkaGlass \(version)… Приложение сейчас перезапустится.")

            let stagedAppURL = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                try Self.extractAppFromDMG(dmgURL: dmgFileURL, workDir: workDir)
            }.value

            state = .relaunching(version: version)
            onBeforeRelaunch?()

            try Self.launchReplacementScript(
                currentPID: ProcessInfo.processInfo.processIdentifier,
                targetAppURL: bundleURL,
                stagedAppURL: stagedAppURL,
                workDir: workDir
            )

            // Завершаем текущий процесс, чтобы скрипт-заменитель подменил .app и перезапустил его
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                exit(0)
            }
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            state = .error(error.localizedDescription)
        }
    }

    // MARK: - Silent DMG extraction & atomic swap helper

    nonisolated private static func extractAppFromDMG(dmgURL: URL, workDir: URL) throws -> URL {
        let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedAppURL = workDir.appendingPathComponent("RezkaGlass.app", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

        // 1. Монтируем DMG полностью скрыто и без долгой проверки контрольных сумм (-noverify)
        let attach = try runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-noautoopen", "-noverify", "-readonly", "-mountpoint", mountDir.path]
        )
        guard attach.exitCode == 0 else {
            throw UpdaterError.install("Не удалось смонтировать образ обновления: \(attach.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        defer {
            _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force"])
            try? FileManager.default.removeItem(at: dmgURL)
        }

        // 2. Ищем RezkaGlass.app внутри смонтированного образа
        let preferredApp = mountDir.appendingPathComponent("RezkaGlass.app", isDirectory: true)
        let sourceAppURL: URL
        if FileManager.default.fileExists(atPath: preferredApp.path) {
            sourceAppURL = preferredApp
        } else if let found = (try? FileManager.default.contentsOfDirectory(at: mountDir, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension.lowercased() == "app" }) {
            sourceAppURL = found
        } else {
            throw UpdaterError.install("Внутри образа обновления не найден RezkaGlass.app.")
        }

        // 3. Копируем бандл целиком через ditto (сохраняет права, симлинки и подписи)
        let copy = try runProcess("/usr/bin/ditto", arguments: [sourceAppURL.path, stagedAppURL.path])
        guard copy.exitCode == 0 else {
            throw UpdaterError.install("Ошибка копирования новой версии: \(copy.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        // 4. Проверяем целостность исполняемого файла и снимаем карантин
        let executableURL = stagedAppURL.appendingPathComponent("Contents/MacOS/RezkaGlass")
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw UpdaterError.install("Повреждённый образ обновления (отсутствует исполняемый файл).")
        }

        _ = try? runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path])
        return stagedAppURL
    }

    nonisolated private static func launchReplacementScript(
        currentPID: Int32,
        targetAppURL: URL,
        stagedAppURL: URL,
        workDir: URL
    ) throws {
        let scriptURL = workDir.appendingPathComponent("apply_update.sh")
        let backupPath = targetAppURL.path + ".backup-\(currentPID)"

        let script = """
        #!/bin/zsh
        OLD_PID=\(currentPID)
        TARGET=\(shellQuote(targetAppURL.path))
        STAGED=\(shellQuote(stagedAppURL.path))
        BACKUP=\(shellQuote(backupPath))
        WORKDIR=\(shellQuote(workDir.path))

        # Ждём завершения текущего процесса RezkaGlass (до 15 секунд)
        COUNT=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
            sleep 0.2
            COUNT=$((COUNT + 1))
            if [ "$COUNT" -ge 75 ]; then
                kill -9 "$OLD_PID" 2>/dev/null || true
                break
            fi
        done

        # Атомарная замена с резервной копией на случай ошибки
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP"; then
            if mv "$STAGED" "$TARGET"; then
                rm -rf "$BACKUP"
            else
                mv "$BACKUP" "$TARGET" 2>/dev/null || true
                rm -rf "$WORKDIR"
                open -n "$TARGET"
                exit 1
            fi
        else
            rm -rf "$WORKDIR"
            open -n "$TARGET"
            exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        /usr/bin/touch "$TARGET" 2>/dev/null || true
        /usr/bin/open -n "$TARGET"
        rm -rf "$WORKDIR"
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "nohup \(shellQuote(scriptURL.path)) >/dev/null 2>&1 &"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    nonisolated private static func runProcess(_ executable: String, arguments: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }

    nonisolated private static func downloadFileFast(
        request: URLRequest,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = FastDownloadDelegate(onProgress: onProgress, continuation: continuation)
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 300
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            let task = session.downloadTask(with: request)
            task.resume()
        }
    }

    private final class FastDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let onProgress: @Sendable (Double) -> Void
        var session: URLSession?
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var lastProgressTime: TimeInterval = 0
        private var movedFileURL: URL?

        init(onProgress: @escaping @Sendable (Double) -> Void, continuation: CheckedContinuation<URL, Error>) {
            self.onProgress = onProgress
            self.continuation = continuation
        }

        private func finish(with result: Result<URL, Error>) {
            let cont: CheckedContinuation<URL, Error>? = lock.withLock {
                let c = continuation
                continuation = nil
                return c
            }
            session?.finishTasksAndInvalidate()
            session = nil
            cont?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let shouldEmit: Bool = lock.withLock {
                if now - lastProgressTime >= 0.08 || totalBytesWritten >= totalBytesExpectedToWrite {
                    lastProgressTime = now
                    return true
                }
                return false
            }
            if shouldEmit {
                onProgress(min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))))
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(with: .failure(UpdaterError.network("Ошибка загрузки обновления (HTTP \(http.statusCode)).")))
                return
            }
            let safeTemp = FileManager.default.temporaryDirectory
                .appendingPathComponent("rezka-dl-\(UUID().uuidString).dmg")
            do {
                try FileManager.default.moveItem(at: location, to: safeTemp)
                lock.withLock { movedFileURL = safeTemp }
                finish(with: .success(safeTemp))
            } catch {
                finish(with: .failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(with: .failure(error))
            } else if lock.withLock({ movedFileURL == nil }) {
                finish(with: .failure(UpdaterError.network("Загрузка обновления завершилась без файла.")))
            }
        }
    }

    nonisolated private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - SemVer & Asset helpers

    public static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s
    }

    public static func isRemoteVersionNewer(remote: String, current: String) -> Bool {
        let rParts = normalizeVersion(remote).split(separator: ".").map { Int($0) ?? 0 }
        let cParts = normalizeVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(rParts.count, cParts.count)
        for i in 0..<count {
            let rv = i < rParts.count ? rParts[i] : 0
            let cv = i < cParts.count ? cParts[i] : 0
            if rv != cv {
                return rv > cv
            }
        }
        return false
    }

    private static func pickDMGAsset(from assets: [GitHubReleaseAsset]) -> GitHubReleaseAsset? {
        let dmgs = assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        return dmgs.first(where: { $0.name.lowercased().contains("arm64") }) ?? dmgs.first
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let assets: [GitHubReleaseAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case assets
        }
    }

    private struct GitHubReleaseAsset: Decodable {
        let name: String
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    private enum UpdaterError: LocalizedError {
        case network(String)
        case missingAsset(String)
        case install(String)

        var errorDescription: String? {
            switch self {
            case .network(let msg), .missingAsset(let msg), .install(let msg):
                return msg
            }
        }
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
