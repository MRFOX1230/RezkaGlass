import Foundation
import CoreVideo
import CoreMedia
import IOSurface
import OpenGL.GL3
import VideoToolbox

/// Аппаратный нейросетевой генератор промежуточных кадров на базе **Apple VideoToolbox `VTFrameProcessor`
/// (`VTFrameRateConversionConfiguration`)** — использует встроенную ML-модель Apple Neural Engine / Metal GPU
/// (ту же, что в Final Cut Pro Optical Flow) с zero-copy обменом через `IOSurface`.
///
/// Ключевая архитектура (**1-кадровый конвейер / 41 мс**):
/// - Замер на Apple Silicon показал, что `VTFrameProcessor` в полном `1920×1080` считает ML-кадр за ~40–43 мс.
/// - Вместо ожидания ML внутри половины кадра (20 мс, когда нейросеть не успевала), мы отображаем видео
///   ровно на **1 кадр (41 мс) позади декодера** (незаметно для синхронизации звука):
///   пока экран плавно показывает `F_{k-2} → ML_{k-1.5}` из **уже готового** буфера, нейросеть в фоне
///   спокойно достраивает `ML_{k-0.5}` для пары `(F_{k-1}, F_k)` к следующему такту!
/// - **5-слотовый кольцевой буфер входов** + **2 изолированных набора ML-выходов (`PairSlot`)** + авто-очередь
///   `queuedJob` (если расчёт опоздал на 1–2 мс, следующий кадр стартует мгновенно по завершению предыдущего).
/// - **Единая сессия `1920×1080`** для `2x` и `3x` + **AMD FidelityFX CAS** при блите с точным `glViewport` (16:9).
@available(macOS 15.4, *)
@available(macOS, deprecated: 10.14)
final class AppleNeuralFrameGen {
    private struct IOSurfaceSlot {
        let pixelBuffer: CVPixelBuffer
        let surface: IOSurfaceRef
        let tex: GLuint
        let fbo: GLuint
    }

    private struct PreparedSession {
        let processor: VTFrameProcessor
        let width: Int32
        let height: Int32
        let sourceAttrs: [String: Any]
        let destAttrs: [String: Any]
    }

    private struct PairSlot {
        var sourceInputIdx: Int = 0
        var nextInputIdx: Int = 0
        var mlOutputs: [IOSurfaceSlot]
        var readyMLCount: Int = 0
        var mlPhase: Float = 0.5
        var generation: UInt64 = 0
        var isPopulated: Bool = false
    }

    private struct QueuedMLJob {
        let pairSlotIndex: Int
        let sourceInputIdx: Int
        let nextInputIdx: Int
        let generation: UInt64
        let mode: OpticalFlowOutputMode
        let phase: Float
    }

    static var isAvailableOnThisMac: Bool {
        VTFrameRateConversionConfiguration.isSupported
    }

    // 8 слотов вместо 5: глубина кольца обязана превышать худшую задержку VTFrameProcessor (~40–45 мс на 1080p).
    // При 5 слотах на 120 Гц кольцо замыкалось за ~41 мс, и mpv успевал перезаписать входной слот,
    // который ANE ещё читал — на экран попадал «мусорный» кадр (вплоть до сплошной синей плоскости).
    private static let inputRingCount = 8

    private let sessionQueue = DispatchQueue(label: "com.rezkaglass.neural.session", qos: .userInitiated)
    private let stateLock = NSLock()

    // Текущая активная сессия на GL-потоке
    private var processor: VTFrameProcessor?
    private var procWidth: Int32 = 0
    private var procHeight: Int32 = 0
    private var isSessionActive = false

    // Асинхронный прогрев сессии (чтобы никогда не вызывать startSession на Main Thread)
    private var warmingTargetSize: (Int32, Int32)?
    private var pendingPreparedSession: PreparedSession?
    private var sessionWarmupGeneration: UInt64 = 0

    // 5-слотовый кольцевой буфер входов (display, in-flight ML prev/curr, mpv write, spare — без гонок!)
    private var inputSlots: [IOSurfaceSlot] = []
    private var writeInputIndex: Int = 0
    private var prevInputIndex: Int = 0
    private var capturedCount: Int = 0

    // 2 буфера пар для 1-кадрового конвейера: displayPair показывается прямо сейчас, computePair считается на ANE
    private var pairSlots: [PairSlot] = []
    private var displayPairIndex: Int = 0
    private var computePairIndex: Int = 1

    // Потокобезопасная синхронизация ML-очереди
    private var isProcessingML = false
    private var queuedJob: QueuedMLJob?
    private var retiredProcessorsAwaitingFinish: [VTFrameProcessor] = []
    private var pairGenerationCounter: UInt64 = 0
    private var needsRandomSubmission = true
    private var frameCounter: Int64 = 0
    private var consecutiveErrors: Int = 0

    var hasFailedPermanently: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return consecutiveErrors >= 3
    }

    // GL-блиттер с CAS-резкостью для GL_TEXTURE_RECTANGLE -> CoreAnimation FBO
    private var blitProgram: GLuint = 0
    private var vao: GLuint = 0

    // Тайминги декодированных кадров для выбора фазы
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var estimatedFrameInterval: CFTimeInterval = 1.0 / 24.0
    private var lastRenderedBucket: Int = -1
    private var skippedMLForDisplayPair: Bool = false
    private var seekSettleUntil: CFTimeInterval = 0
    private var lastPreparedFallbackGeneration: UInt64 = 0

    // Метаданные пейсинга: частота исходника и частота дисплея (защищены `metaLock`).
    // Нужны, чтобы частота кадров не «плавала» из-за квантования захвата по vsync.
    private let metaLock = NSLock()
    private var sourceFPSHint: Double = 0
    private var displayRefreshRate: Double = 60.0

    func setSourceFrameRate(_ fps: Double) {
        metaLock.lock()
        sourceFPSHint = (fps.isFinite && fps >= 1.0 && fps <= 240.0) ? fps : 0
        metaLock.unlock()
    }

    func setDisplayRefreshRate(_ hz: Double) {
        metaLock.lock()
        displayRefreshRate = (hz.isFinite && hz >= 24.0 && hz <= 480.0) ? hz : 60.0
        metaLock.unlock()
    }

    private func effectiveFrameInterval() -> Double {
        metaLock.lock()
        let fps = sourceFPSHint
        metaLock.unlock()
        if fps > 1.0 { return 1.0 / fps }
        return max(0.008, estimatedFrameInterval)
    }

    private func currentDisplayRefreshRate() -> Double {
        metaLock.lock()
        let hz = displayRefreshRate
        metaLock.unlock()
        return hz
    }

    /// Фаза единственного ML-кадра, которая попадает ровно на средний такт vsync между
    /// двумя исходными кадрами (24 к/с @ 120 Гц → 0.4, 30 к/с @ 120 Гц → 0.5, 24 к/с @ 60 Гц → 0.4).
    /// Остальные такты синтезирует GPU-фолбэк для той же пары — без пропусков и лишней нагрузки на ANE.
    private func preferredMLPhase() -> Float {
        let ticks = effectiveFrameInterval() * currentDisplayRefreshRate()
        guard ticks >= 1.5 else { return 0.5 }
        let tickIndex = max(1, Int(floor(ticks * 0.5)))
        let phase = Float(Double(tickIndex) / ticks)
        return min(max(phase, 0.15), 0.85)
    }

    deinit {
        stateLock.lock()
        let busy = isProcessingML
        // Если Process Frame Dispatch Queue прямо сейчас считает кадр — НЕ вызываем endSession() здесь!
        // Замыкание завершения process() само вызовет retainedProcessor.endSession() строго после окончания расчёта.
        let procToEnd = busy ? nil : processor
        let pendingProc = pendingPreparedSession?.processor
        let retired = busy ? [] : retiredProcessorsAwaitingFinish
        if !busy {
            retiredProcessorsAwaitingFinish.removeAll()
        }
        queuedJob = nil
        stateLock.unlock()

        if procToEnd != nil || pendingProc != nil || !retired.isEmpty {
            sessionQueue.async {
                procToEnd?.endSession()
                pendingProc?.endSession()
                for p in retired {
                    p.endSession()
                }
            }
        }
    }

    /// Единое нативное разрешение `1920×1080` для `2x` и `3x`:
    /// - На Apple Silicon `VTFrameProcessor` на `1920×1080` работает на нативном тайлинге ANE (даже быстрее, чем `1280×720`),
    ///   а переключение `2x ↔ 3x` происходит мгновенно без пересоздания сессии.
    /// - Сохраняет честные Full HD без даунскейла и не ломает `//!WHEN`-условия GLSL-апскейлеров (`FSRCNNX`, `Anime4K`, `SSimSuperRes`).
    private func workingDimensions(for mode: OpticalFlowOutputMode) -> (Int32, Int32) {
        return (1920, 1080)
    }

    /// Предварительный асинхронный прогрев ML-сессии в фоне (вызывается сразу при включении режима, до нажатия Play).
    func prewarm(mode: OpticalFlowOutputMode) {
        guard mode != .off else { return }
        let (targetW, targetH) = workingDimensions(for: mode)
        requestBackgroundWarmupIfNeeded(width: targetW, height: targetH)
    }

    func resetHistory() {
        stateLock.lock()
        pairGenerationCounter &+= 1
        queuedJob = nil
        needsRandomSubmission = true
        lastPreparedFallbackGeneration = 0
        for idx in pairSlots.indices {
            pairSlots[idx].readyMLCount = 0
            pairSlots[idx].generation = 0
            pairSlots[idx].isPopulated = false
        }
        stateLock.unlock()

        capturedCount = 0
        lastFrameTimestamp = 0
        lastRenderedBucket = -1
        skippedMLForDisplayPair = false
        // Короткое окно стабилизации (180 мс) после перемотки/сброса, чтобы не интерполировать сквозь скачок сцены
        seekSettleUntil = CFAbsoluteTimeGetCurrent() + 0.18
    }

    /// Подготавливает следующий свободный `IOSurface`-FBO в 5-слотовом кольце для записи кадра от `libmpv`
    /// и продвигает 1-кадровый конвейер (`computePair → displayPair`).
    func beginCaptureNewMPVFrame(
        in ctx: CGLContextObj,
        mode: OpticalFlowOutputMode,
        now: CFTimeInterval
    ) -> (fbo: GLint, width: Int32, height: Int32)? {
        let (targetW, targetH) = workingDimensions(for: mode)
        guard ensureResourcesNonBlocking(in: ctx, width: targetW, height: targetH) else {
            return nil
        }

        if lastFrameTimestamp > 0 {
            let dt = now - lastFrameTimestamp
            if dt > 0.16 {
                // Разрыв таймлайна (перемотка / пауза) — сбрасываем историю, чтобы не смешивать старую и новую сцену
                stateLock.lock()
                pairGenerationCounter &+= 1
                queuedJob = nil
                needsRandomSubmission = true
                lastPreparedFallbackGeneration = 0
                for idx in pairSlots.indices {
                    pairSlots[idx].readyMLCount = 0
                    pairSlots[idx].generation = 0
                    pairSlots[idx].isPopulated = false
                }
                stateLock.unlock()
                capturedCount = 0
            } else if dt > 0.012 && dt < 0.12 {
                metaLock.lock()
                let hasHint = sourceFPSHint > 1.0
                metaLock.unlock()
                if !hasHint {
                    estimatedFrameInterval = estimatedFrameInterval * 0.78 + dt * 0.22
                }
            }
        }

        // Пока идёт стабилизация после перемотки — просто рисуем свежие кадры без ML-интерполяции
        if CFAbsoluteTimeGetCurrent() < seekSettleUntil {
            capturedCount = 0
            lastFrameTimestamp = now
            lastRenderedBucket = -1
            skippedMLForDisplayPair = false
            writeInputIndex = (writeInputIndex + 1) % Self.inputRingCount
            capturedCount = 1
            return (GLint(inputSlots[writeInputIndex].fbo), procWidth, procHeight)
        }

        // Продвигаем конвейер: пара, которая считалась в прошлом интервале, становится активной для показа!
        if capturedCount >= 2 {
            stateLock.lock()
            swap(&displayPairIndex, &computePairIndex)
            stateLock.unlock()
        }

        prevInputIndex = writeInputIndex
        writeInputIndex = (writeInputIndex + 1) % Self.inputRingCount
        capturedCount = min(capturedCount + 1, Self.inputRingCount)
        lastFrameTimestamp = now
        lastRenderedBucket = -1
        skippedMLForDisplayPair = false

        return (GLint(inputSlots[writeInputIndex].fbo), procWidth, procHeight)
    }

    /// Откатывает состояние захвата, если `rezka_mpv_render_draw_gl` вернул ошибку при записи в capture-слот.
    func abortCurrentCapture() {
        resetHistory()
    }

    /// Запускает асинхронный расчёт ML-кадра(ов) на Apple Neural Engine для новой пары `(prev, curr)` в `computePair`.
    /// Если предыдущий кадр заканчивает расчёт (осталось 1–2 мс), ставит задачу в `queuedJob` — она стартанёт мгновенно.
    func submitNeuralInterpolation(mode: OpticalFlowOutputMode) {
        guard capturedCount >= 2, isSessionActive, processor != nil else { return }
        guard inputSlots.count == Self.inputRingCount, pairSlots.count == 2 else { return }

        let phase: Float = (mode == .displayRate) ? preferredMLPhase() : 0.5

        stateLock.lock()
        pairGenerationCounter &+= 1
        let gen = pairGenerationCounter
        let targetSlotIdx = computePairIndex
        pairSlots[targetSlotIdx].sourceInputIdx = prevInputIndex
        pairSlots[targetSlotIdx].nextInputIdx = writeInputIndex
        pairSlots[targetSlotIdx].readyMLCount = 0
        pairSlots[targetSlotIdx].mlPhase = phase
        pairSlots[targetSlotIdx].generation = gen
        pairSlots[targetSlotIdx].isPopulated = true

        let job = QueuedMLJob(
            pairSlotIndex: targetSlotIdx,
            sourceInputIdx: prevInputIndex,
            nextInputIdx: writeInputIndex,
            generation: gen,
            mode: mode,
            phase: phase
        )

        if isProcessingML {
            // Предыдущий кадр на финише (1–2 мс) — сохраняем свежую пару в очередь на мгновенный автозапуск!
            if queuedJob != nil {
                // Если в очереди уже что-то лежало и мы его перезаписываем — сбрасываем .sequential
                needsRandomSubmission = true
            }
            queuedJob = job
            stateLock.unlock()
            return
        }

        isProcessingML = true
        let submissionMode: VTFrameRateConversionParameters.SubmissionMode = needsRandomSubmission ? .random : .sequential
        needsRandomSubmission = false
        frameCounter += 1
        let ptsIndex = frameCounter
        stateLock.unlock()

        dispatchMLJob(job, submissionMode: submissionMode, ptsIndex: ptsIndex)
    }

    private func dispatchMLJob(
        _ job: QueuedMLJob,
        submissionMode: VTFrameRateConversionParameters.SubmissionMode,
        ptsIndex: Int64
    ) {
        guard let retainedProcessor = processor,
              job.sourceInputIdx < inputSlots.count,
              job.nextInputIdx < inputSlots.count,
              job.pairSlotIndex < pairSlots.count else {
            finishMLJobAndDrainQueue(job: job, producedCount: 0, error: nil)
            return
        }

        let prevSlot = inputSlots[job.sourceInputIdx]
        let currSlot = inputSlots[job.nextInputIdx]
        let destOutputs = pairSlots[job.pairSlotIndex].mlOutputs

        let ptsPrev = CMTime(value: ptsIndex * 1000, timescale: 24000)
        let ptsCurr = CMTime(value: (ptsIndex + 1) * 1000, timescale: 24000)

        guard let sourceFrame = VTFrameProcessorFrame(buffer: prevSlot.pixelBuffer, presentationTimeStamp: ptsPrev),
              let nextFrame = VTFrameProcessorFrame(buffer: currSlot.pixelBuffer, presentationTimeStamp: ptsCurr) else {
            finishMLJobAndDrainQueue(job: job, producedCount: 0, error: nil)
            return
        }

        let phases: [Float]
        let destFrames: [VTFrameProcessorFrame]

        if job.mode == .displayRate {
            let pts1 = CMTime(value: ptsIndex * 1000 + 333, timescale: 24000)
            let pts2 = CMTime(value: ptsIndex * 1000 + 667, timescale: 24000)
            guard let d1 = VTFrameProcessorFrame(buffer: destOutputs[0].pixelBuffer, presentationTimeStamp: pts1),
                  let d2 = VTFrameProcessorFrame(buffer: destOutputs[1].pixelBuffer, presentationTimeStamp: pts2) else {
                finishMLJobAndDrainQueue(job: job, producedCount: 0, error: nil)
                return
            }
            phases = [0.333, 0.667]
            destFrames = [d1, d2]
        } else {
            let ptsMid = CMTime(value: ptsIndex * 1000 + 500, timescale: 24000)
            guard let d1 = VTFrameProcessorFrame(buffer: destOutputs[0].pixelBuffer, presentationTimeStamp: ptsMid) else {
                finishMLJobAndDrainQueue(job: job, producedCount: 0, error: nil)
                return
            }
            phases = [0.5]
            destFrames = [d1]
        }

        guard let params = VTFrameRateConversionParameters(
            sourceFrame: sourceFrame,
            nextFrame: nextFrame,
            opticalFlow: nil,
            interpolationPhase: phases,
            submissionMode: submissionMode,
            destinationFrames: destFrames
        ) else {
            finishMLJobAndDrainQueue(job: job, producedCount: 0, error: nil)
            return
        }

        // Удерживаем сильные ссылки на процессор и все CVPixelBuffer до завершения Process Frame Dispatch Queue
        let retainedBuffers: [CVPixelBuffer] = [
            prevSlot.pixelBuffer,
            currSlot.pixelBuffer
        ] + destOutputs.map(\.pixelBuffer)

        let producedCount = destFrames.count
        retainedProcessor.process(parameters: params) { [weak self] _, error in
            _ = retainedBuffers
            guard let self else {
                // ВАЖНО: completionHandler вызывается на внутренней очереди `vtframeprocessor-queue`.
                // Вызов `endSession()` синхронно внутри этой очереди вызывает dispatch_sync deadlock (SIGTRAP),
                // поэтому закрываем сессию асинхронно на отдельной очереди строго после выхода из колбэка!
                DispatchQueue.global(qos: .utility).async {
                    retainedProcessor.endSession()
                }
                return
            }
            _ = retainedProcessor
            self.finishMLJobAndDrainQueue(job: job, producedCount: producedCount, error: error)
        }
    }

    private func finishMLJobAndDrainQueue(job: QueuedMLJob, producedCount: Int, error: Error?) {
        var nextToRun: (QueuedMLJob, VTFrameRateConversionParameters.SubmissionMode, Int64)?
        var retiredToEnd: [VTFrameProcessor] = []

        stateLock.lock()
        if let error {
            consecutiveErrors += 1
            needsRandomSubmission = true
            print("[RezkaGlass/NeuralFG] VTFrameProcessor process error (\(consecutiveErrors)): \(error.localizedDescription)")
        } else if job.pairSlotIndex < pairSlots.count && pairSlots[job.pairSlotIndex].generation == job.generation {
            consecutiveErrors = 0
            pairSlots[job.pairSlotIndex].readyMLCount = producedCount
        }

        if let nextJob = queuedJob {
            queuedJob = nil
            let subMode: VTFrameRateConversionParameters.SubmissionMode = needsRandomSubmission ? .random : .sequential
            needsRandomSubmission = false
            frameCounter += 1
            nextToRun = (nextJob, subMode, frameCounter)
        } else {
            isProcessingML = false
            if !retiredProcessorsAwaitingFinish.isEmpty {
                retiredToEnd = retiredProcessorsAwaitingFinish
                retiredProcessorsAwaitingFinish.removeAll()
            }
        }
        stateLock.unlock()

        if !retiredToEnd.isEmpty {
            sessionQueue.async {
                for p in retiredToEnd {
                    p.endSession()
                }
            }
        }

        if let (nextJob, subMode, ptsIdx) = nextToRun {
            dispatchMLJob(nextJob, submissionMode: subMode, ptsIndex: ptsIdx)
        }
    }

    /// Рисует текущую фазу из **уже готового** `displayPair` (на 1 кадр позади декодера),
    /// используя только чистые кадры Apple Neural Engine (`VTFrameProcessor`) без примешивания
    /// грубого GLSL optical-flow — это полностью исключает артефакты искажения контуров.
    @discardableResult
    func drawCurrentPhase(
        to targetFBO: GLint,
        width: Int32,
        height: Int32,
        mode: OpticalFlowOutputMode,
        now: CFTimeInterval
    ) -> (drawn: Bool, isNewBucket: Bool) {
        guard isSessionActive, capturedCount >= 1, inputSlots.count == Self.inputRingCount, pairSlots.count == 2, blitProgram != 0 else {
            return (false, false)
        }

        stateLock.lock()
        let activeDisplay = pairSlots[displayPairIndex]
        let currentPairGeneration = pairGenerationCounter
        stateLock.unlock()

        let interval = effectiveFrameInterval()
        // ML-выходы валидны, только если принадлежат текущей display-паре (`generation == counter - 1`).
        // После сброса таймлайна/перемотки или отложенной задачи в соседний слот устаревшие выходы
        // нельзя показывать: они могли быть записаны ANE параллельно с blit-ем — отсюда «мусорные» кадры.
        let isDisplayPairFresh = activeDisplay.generation &+ 1 == currentPairGeneration
        let hasReadyDisplayPair = activeDisplay.isPopulated && lastFrameTimestamp > 0 && isDisplayPairFresh
        let raw = hasReadyDisplayPair
            ? Float((now - lastFrameTimestamp) / max(0.008, interval))
            : 0.0
        let clamped = min(max(raw, 0.0), 1.0)

        var bucket: Int
        if !hasReadyDisplayPair {
            bucket = 0
        } else if mode == .displayRate {
            if clamped < 0.333 {
                bucket = 0
            } else if clamped < 0.667 {
                bucket = 1
            } else {
                bucket = 2
            }
        } else {
            bucket = clamped < 0.5 ? 0 : 1
        }

        if lastRenderedBucket >= 0 && bucket < lastRenderedBucket {
            bucket = lastRenderedBucket
        }
        let isNewBucket = (bucket != lastRenderedBucket)
        lastRenderedBucket = bucket

        let sourceTex = inputSlots[activeDisplay.sourceInputIdx].tex
        let nextTex = inputSlots[activeDisplay.nextInputIdx].tex

        let texToDraw: GLuint
        var isNeuralInterpolatedFrame = false

        if !hasReadyDisplayPair {
            // До готовности первой пары держим предыдущий исходный кадр (A), а не свежий B:
            // тогда переход к паре (A,B) начнётся с того же A без обратного скачка B→A.
            let holdIdx = capturedCount >= 2 ? prevInputIndex : writeInputIndex
            texToDraw = inputSlots[holdIdx].tex
        } else if mode == .displayRate {
            switch bucket {
            case 0:
                texToDraw = sourceTex
            case 1:
                if activeDisplay.readyMLCount >= 1 && !skippedMLForDisplayPair {
                    texToDraw = activeDisplay.mlOutputs[0].tex
                    isNeuralInterpolatedFrame = true
                } else {
                    texToDraw = sourceTex
                }
            default:
                if activeDisplay.readyMLCount >= 2 && !skippedMLForDisplayPair {
                    texToDraw = activeDisplay.mlOutputs[1].tex
                    isNeuralInterpolatedFrame = true
                } else if activeDisplay.readyMLCount >= 1 && !skippedMLForDisplayPair {
                    texToDraw = activeDisplay.mlOutputs[0].tex
                    isNeuralInterpolatedFrame = true
                } else if clamped >= 0.85 {
                    skippedMLForDisplayPair = true
                    texToDraw = nextTex
                } else {
                    texToDraw = sourceTex
                }
            }
        } else {
            if bucket == 0 {
                texToDraw = sourceTex
            } else if activeDisplay.readyMLCount >= 1 && !skippedMLForDisplayPair {
                texToDraw = activeDisplay.mlOutputs[0].tex
                isNeuralInterpolatedFrame = true
            } else if clamped >= 0.85 {
                skippedMLForDisplayPair = true
                texToDraw = nextTex
            } else {
                texToDraw = sourceTex
            }
        }

        // Точный letterbox/pillarbox viewport для сохранения пропорций 16:9 на экранах 16:10 и любых окнах
        let srcAspect = Double(procWidth) / max(1.0, Double(procHeight))
        let dstAspect = Double(width) / max(1.0, Double(height))
        let vpX: GLint
        let vpY: GLint
        let vpW: GLsizei
        let vpH: GLsizei
        if abs(dstAspect - srcAspect) < 0.002 {
            vpX = 0; vpY = 0; vpW = width; vpH = height
        } else if dstAspect < srcAspect {
            let fitH = max(1, Int32((Double(width) / srcAspect).rounded()))
            vpX = 0
            vpY = (height - fitH) / 2
            vpW = width
            vpH = fitH
        } else {
            let fitW = max(1, Int32((Double(height) * srcAspect).rounded()))
            vpX = (width - fitW) / 2
            vpY = 0
            vpW = fitW
            vpH = height
        }

        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(targetFBO))
        glViewport(vpX, vpY, vpW, vpH)
        glColorMask(GLboolean(GL_TRUE), GLboolean(GL_TRUE), GLboolean(GL_TRUE), GLboolean(GL_TRUE))
        glDisable(GLenum(GL_SCISSOR_TEST))
        glDisable(GLenum(GL_BLEND))
        glDisable(GLenum(GL_DEPTH_TEST))

        glUseProgram(blitProgram)
        glActiveTexture(GLenum(GL_TEXTURE0))
        glBindTexture(GLenum(GL_TEXTURE_RECTANGLE), texToDraw)
        glUniform1i(glGetUniformLocation(blitProgram, "uTexRect"), 0)
        glUniform2f(glGetUniformLocation(blitProgram, "uTexSize"), Float(procWidth), Float(procHeight))
        let casStrength: Float = isNeuralInterpolatedFrame ? 0.54 : 0.40
        glUniform1f(glGetUniformLocation(blitProgram, "uSharpness"), casStrength)

        glBindVertexArray(vao)
        glDrawArrays(GLenum(GL_TRIANGLES), 0, 3)
        glBindVertexArray(0)
        glUseProgram(0)

        return (true, isNewBucket)
    }

    /// Копирует пару `(A, B)` из ring-буфера нейросети в GPU-генератор один раз на пару.
    private func prepareFallbackPairIfNeeded(
        _ fallback: OpticalFlowFrameGen,
        activeDisplay: PairSlot,
        sourceTex: GLuint,
        nextTex: GLuint,
        width: Int32,
        height: Int32
    ) -> Bool {
        if lastPreparedFallbackGeneration == activeDisplay.generation {
            return true
        }
        guard fallback.preparePair(
            prevTexture: sourceTex,
            nextTexture: nextTex,
            sourceWidth: procWidth,
            sourceHeight: procHeight,
            targetWidth: width,
            targetHeight: height
        ) else {
            return false
        }
        lastPreparedFallbackGeneration = activeDisplay.generation
        return true
    }

    /// Синхронный хелпер для юнит-теста: ждёт завершения фонового прогрева `VTFrameProcessor`.
    internal func waitForSessionWarmup(timeoutSeconds: Double = 5.0) -> Bool {
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSeconds
        while CFAbsoluteTimeGetCurrent() < deadline {
            stateLock.lock()
            let ready = (pendingPreparedSession != nil) || isSessionActive
            let failed = consecutiveErrors >= 3
            stateLock.unlock()
            if ready { return true }
            if failed { return false }
            usleep(5_000)
        }
        return false
    }

    /// Синхронный хелпер для юнит-теста (ждёт завершения ML-вывода на Apple Neural Engine).
    internal func waitForPendingML(timeoutSeconds: Double = 2.0) -> Int {
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSeconds
        while CFAbsoluteTimeGetCurrent() < deadline {
            stateLock.lock()
            let busy = isProcessingML
            let ready = pairSlots.map(\.readyMLCount).max() ?? 0
            stateLock.unlock()
            if !busy {
                return ready
            }
            usleep(2_000)
        }
        return 0
    }

    // MARK: - Non-blocking Background Warmup & IOSurface Zero-Copy Binding

    private func requestBackgroundWarmupIfNeeded(width: Int32, height: Int32) {
        stateLock.lock()
        if isSessionActive && procWidth == width && procHeight == height {
            stateLock.unlock()
            return
        }
        if let pending = pendingPreparedSession, pending.width == width && pending.height == height {
            stateLock.unlock()
            return
        }
        if let warming = warmingTargetSize, warming.0 == width && warming.1 == height {
            stateLock.unlock()
            return
        }
        warmingTargetSize = (width, height)
        sessionWarmupGeneration &+= 1
        let expectedGen = sessionWarmupGeneration
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let config = VTFrameRateConversionConfiguration(
                frameWidth: Int(width),
                frameHeight: Int(height),
                usePrecomputedFlow: false,
                qualityPrioritization: .normal,
                revision: .revision1
            ) else {
                self.stateLock.lock()
                if self.sessionWarmupGeneration == expectedGen {
                    self.warmingTargetSize = nil
                    self.consecutiveErrors += 1
                }
                self.stateLock.unlock()
                return
            }

            let proc = VTFrameProcessor()
            do {
                try proc.startSession(configuration: config)
            } catch {
                print("[RezkaGlass/NeuralFG] startSession failed (\(width)x\(height)): \(error.localizedDescription)")
                self.stateLock.lock()
                if self.sessionWarmupGeneration == expectedGen {
                    self.warmingTargetSize = nil
                    self.consecutiveErrors += 1
                }
                self.stateLock.unlock()
                return
            }

            let prepared = PreparedSession(
                processor: proc,
                width: width,
                height: height,
                sourceAttrs: config.sourcePixelBufferAttributes,
                destAttrs: config.destinationPixelBufferAttributes
            )

            var staleProcToEnd: VTFrameProcessor?
            self.stateLock.lock()
            if self.sessionWarmupGeneration == expectedGen {
                staleProcToEnd = self.pendingPreparedSession?.processor
                self.pendingPreparedSession = prepared
                self.warmingTargetSize = nil
            } else {
                staleProcToEnd = proc
            }
            self.stateLock.unlock()

            staleProcToEnd?.endSession()
        }
    }

    private func ensureResourcesNonBlocking(in ctx: CGLContextObj, width: Int32, height: Int32) -> Bool {
        if blitProgram == 0 {
            glGenVertexArrays(1, &vao)
            blitProgram = compileProgram(vertex: Self.blitVS, fragment: Self.blitFS)
            guard blitProgram != 0 else { return false }
        }

        if isSessionActive && procWidth == width && procHeight == height && inputSlots.count == Self.inputRingCount && pairSlots.count == 2 {
            return true
        }

        stateLock.lock()
        let stillProcessing = isProcessingML
        let prepared = stillProcessing ? nil : pendingPreparedSession
        if !stillProcessing, prepared?.width == width && prepared?.height == height {
            pendingPreparedSession = nil
        }
        stateLock.unlock()

        if stillProcessing {
            return false
        }

        guard let ready = prepared, ready.width == width, ready.height == height else {
            requestBackgroundWarmupIfNeeded(width: width, height: height)
            return false
        }

        teardownSlotsAndRetireOldProcessor()

        var inAttrs = ready.sourceAttrs
        inAttrs[kCVPixelBufferPixelFormatTypeKey as String] = Int(kCVPixelFormatType_32BGRA)
        inAttrs[kCVPixelBufferWidthKey as String] = Int(width)
        inAttrs[kCVPixelBufferHeightKey as String] = Int(height)
        inAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
        inAttrs[kCVPixelBufferOpenGLCompatibilityKey as String] = true
        inAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true

        var outAttrs = ready.destAttrs
        outAttrs[kCVPixelBufferPixelFormatTypeKey as String] = Int(kCVPixelFormatType_32BGRA)
        outAttrs[kCVPixelBufferWidthKey as String] = Int(width)
        outAttrs[kCVPixelBufferHeightKey as String] = Int(height)
        outAttrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
        outAttrs[kCVPixelBufferOpenGLCompatibilityKey as String] = true
        outAttrs[kCVPixelBufferMetalCompatibilityKey as String] = true

        var inSlots: [IOSurfaceSlot] = []
        var builtPairs: [PairSlot] = []

        for _ in 0..<Self.inputRingCount {
            guard let s = createIOSurfaceSlot(in: ctx, width: width, height: height, attributes: inAttrs) else {
                teardownSlotsAndRetireOldProcessor()
                sessionQueue.async { ready.processor.endSession() }
                return false
            }
            inSlots.append(s)
        }
        for _ in 0..<2 {
            var outs: [IOSurfaceSlot] = []
            for _ in 0..<2 {
                guard let s = createIOSurfaceSlot(in: ctx, width: width, height: height, attributes: outAttrs) else {
                    teardownSlotsAndRetireOldProcessor()
                    sessionQueue.async { ready.processor.endSession() }
                    return false
                }
                outs.append(s)
            }
            builtPairs.append(PairSlot(mlOutputs: outs))
        }

        self.processor = ready.processor
        self.procWidth = width
        self.procHeight = height
        self.inputSlots = inSlots
        self.pairSlots = builtPairs
        self.displayPairIndex = 0
        self.computePairIndex = 1
        self.writeInputIndex = 0
        self.prevInputIndex = 0
        self.capturedCount = 0
        self.isSessionActive = true
        self.lastFrameTimestamp = 0
        self.skippedMLForDisplayPair = false

        stateLock.lock()
        self.pairGenerationCounter &+= 1
        self.queuedJob = nil
        self.needsRandomSubmission = true
        self.consecutiveErrors = 0
        stateLock.unlock()

        return true
    }

    private func createIOSurfaceSlot(
        in ctx: CGLContextObj,
        width: Int32,
        height: Int32,
        attributes: [String: Any]
    ) -> IOSurfaceSlot? {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(width),
            Int(height),
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pb,
              let ioSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return nil
        }

        var tex: GLuint = 0
        glGenTextures(1, &tex)
        glBindTexture(GLenum(GL_TEXTURE_RECTANGLE), tex)
        glTexParameteri(GLenum(GL_TEXTURE_RECTANGLE), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_RECTANGLE), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_RECTANGLE), GLenum(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
        glTexParameteri(GLenum(GL_TEXTURE_RECTANGLE), GLenum(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)

        let cglErr = CGLTexImageIOSurface2D(
            ctx,
            GLenum(GL_TEXTURE_RECTANGLE),
            GLenum(GL_RGBA),
            GLsizei(width),
            GLsizei(height),
            GLenum(GL_BGRA),
            GLenum(GL_UNSIGNED_INT_8_8_8_8_REV),
            ioSurface,
            0
        )
        guard cglErr == kCGLNoError else {
            glDeleteTextures(1, &tex)
            return nil
        }

        var prevFBO: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &prevFBO)
        var prevViewport: [GLint] = [0, 0, 0, 0]
        glGetIntegerv(GLenum(GL_VIEWPORT), &prevViewport)

        var fbo: GLuint = 0
        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_RECTANGLE), tex, 0)
        let fbStatus = glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER))
        if fbStatus == GLenum(GL_FRAMEBUFFER_COMPLETE) {
            // Очищаем IOSurface-слот в GPU-домене (без CPU lock после CGLTexImageIOSurface2D):
            // обнуляет неинициализированную VRAM до первого кадра mpv/ANE.
            glViewport(0, 0, width, height)
            glClearColor(0, 0, 0, 1)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(prevFBO))
        glViewport(prevViewport[0], prevViewport[1], prevViewport[2], prevViewport[3])

        guard fbStatus == GLenum(GL_FRAMEBUFFER_COMPLETE) else {
            glDeleteFramebuffers(1, &fbo)
            glDeleteTextures(1, &tex)
            return nil
        }

        return IOSurfaceSlot(pixelBuffer: pixelBuffer, surface: ioSurface, tex: tex, fbo: fbo)
    }

    /// Полностью освобождает все привязанные `IOSurface`-текстуры, FBO, VAO, GLSL-шейдеры в текущем `CGLContextObj`
    /// и закрывает сессию `VTFrameProcessor`, исключая утечки видеопамяти при переключении/закрытии вкладок.
    func teardownGLResources() {
        var pendingProc: VTFrameProcessor?
        stateLock.lock()
        sessionWarmupGeneration &+= 1
        warmingTargetSize = nil
        pendingProc = pendingPreparedSession?.processor
        pendingPreparedSession = nil
        queuedJob = nil
        pairGenerationCounter &+= 1
        stateLock.unlock()

        if let pendingProc {
            sessionQueue.async {
                pendingProc.endSession()
            }
        }

        teardownSlotsAndRetireOldProcessor()
        if blitProgram != 0 {
            glDeleteProgram(blitProgram)
            blitProgram = 0
        }
        if vao != 0 {
            glDeleteVertexArrays(1, &vao)
            vao = 0
        }
        procWidth = 0
        procHeight = 0
        capturedCount = 0
        lastFrameTimestamp = 0
        lastRenderedBucket = -1
    }

    private func teardownSlotsAndRetireOldProcessor() {
        let oldProc = processor
        processor = nil
        isSessionActive = false
        if let oldProc {
            stateLock.lock()
            let busy = isProcessingML
            if busy {
                retiredProcessorsAwaitingFinish.append(oldProc)
            }
            stateLock.unlock()
            if !busy {
                sessionQueue.async {
                    oldProc.endSession()
                }
            }
        }
        for s in inputSlots {
            var f = s.fbo; var t = s.tex
            if f != 0 { glDeleteFramebuffers(1, &f) }
            if t != 0 { glDeleteTextures(1, &t) }
        }
        for pair in pairSlots {
            for s in pair.mlOutputs {
                var f = s.fbo; var t = s.tex
                if f != 0 { glDeleteFramebuffers(1, &f) }
                if t != 0 { glDeleteTextures(1, &t) }
            }
        }
        inputSlots.removeAll()
        pairSlots.removeAll()
    }

    private func compileProgram(vertex: String, fragment: String) -> GLuint {
        let vs = compileShader(type: GLenum(GL_VERTEX_SHADER), source: vertex)
        let fs = compileShader(type: GLenum(GL_FRAGMENT_SHADER), source: fragment)
        guard vs != 0, fs != 0 else {
            if vs != 0 { glDeleteShader(vs) }
            if fs != 0 { glDeleteShader(fs) }
            return 0
        }
        let prog = glCreateProgram()
        glAttachShader(prog, vs)
        glAttachShader(prog, fs)
        glLinkProgram(prog)
        glDeleteShader(vs)
        glDeleteShader(fs)

        var status: GLint = 0
        glGetProgramiv(prog, GLenum(GL_LINK_STATUS), &status)
        if status == 0 {
            glDeleteProgram(prog)
            return 0
        }
        return prog
    }

    private func compileShader(type: GLenum, source: String) -> GLuint {
        let shader = glCreateShader(type)
        source.withCString { cStr in
            var ptr: UnsafePointer<GLchar>? = cStr
            glShaderSource(shader, 1, &ptr, nil)
        }
        glCompileShader(shader)
        var status: GLint = 0
        glGetShaderiv(shader, GLenum(GL_COMPILE_STATUS), &status)
        if status == 0 {
            glDeleteShader(shader)
            return 0
        }
        return shader
    }

    private static let blitVS = """
    #version 330 core
    out vec2 vUV;
    void main() {
        vec2 pos = vec2((gl_VertexID == 1) ? 3.0 : -1.0, (gl_VertexID == 2) ? 3.0 : -1.0);
        vUV = pos * 0.5 + 0.5;
        gl_Position = vec4(pos, 0.0, 1.0);
    }
    """

    private static let blitFS = """
    #version 330 core
    in vec2 vUV;
    out vec4 FragColor;

    uniform sampler2DRect uTexRect;
    uniform vec2 uTexSize;
    uniform float uSharpness;

    void main() {
        vec2 tc = vUV * uTexSize;
        vec3 c = texture(uTexRect, tc).rgb;
        vec3 n = texture(uTexRect, tc + vec2( 0.0,  1.0)).rgb;
        vec3 s = texture(uTexRect, tc + vec2( 0.0, -1.0)).rgb;
        vec3 e = texture(uTexRect, tc + vec2( 1.0,  0.0)).rgb;
        vec3 w = texture(uTexRect, tc + vec2(-1.0,  0.0)).rgb;

        // AMD FidelityFX CAS (Contrast-Adaptive Sharpening):
        // адаптивный вес по локальному контрасту — чёткие линии без ореолов и усиления шума.
        vec3 mn = min(min(min(n, s), min(e, w)), c);
        vec3 mx = max(max(max(n, s), max(e, w)), c);

        vec3 rcpM = 1.0 / max(mx, vec3(1e-4));
        vec3 amp = clamp(min(mn, 1.0 - mx) * rcpM, 0.0, 1.0);
        amp = sqrt(amp);

        float peak = -1.0 / mix(8.0, 5.0, clamp(uSharpness, 0.0, 1.0));
        vec3 weight = amp * peak;
        vec3 outRGB = (c + (n + s + e + w) * weight) / (1.0 + 4.0 * weight);
        FragColor = vec4(clamp(outRGB, 0.0, 1.0), 1.0);
    }
    """
}
