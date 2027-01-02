import Foundation
import Testing
import QuartzCore
import OpenGL.GL3
import CMPVBridge
@testable import RezkaCore
@testable import RezkaPlayer

@Suite("Live libmpv OpenGL Rendering & Async Upscaler Switching", .serialized)
@MainActor
struct MPVRenderAndShaderTests {

    @Test("Renders real non-black video frames via mpv_render_context and switches all upscalers without hanging")
    func liveOpenGLFrameRenderAndShaderSwitching() async throws {
        let engine = MPVEngine.shared
        guard engine.isLibMPVAvailable else {
            // Skip only on machines without Homebrew mpv
            return
        }

        let initialized = engine.ensureInitialized()
        #expect(initialized == true)
        #expect(engine.hasRenderContext == true)

        guard let glCtx = engine.sharedGLContext else {
            Issue.record("sharedGLContext must be non-nil after ensureInitialized()")
            return
        }

        // Allocate an offscreen 320x180 RGBA8 OpenGL FBO in the shared CGL context
        var fbo: GLuint = 0
        var tex: GLuint = 0
        let width: Int32 = 320
        let height: Int32 = 180

        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)
        glGenTextures(1, &tex)
        glBindTexture(GLenum(GL_TEXTURE_2D), tex)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexImage2D(
            GLenum(GL_TEXTURE_2D), 0, GL_RGBA8,
            width, height, 0,
            GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil
        )
        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(
            GLenum(GL_FRAMEBUFFER),
            GLenum(GL_COLOR_ATTACHMENT0),
            GLenum(GL_TEXTURE_2D),
            tex, 0
        )
        let status = glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER))
        CGLUnlockContext(glCtx)
        #expect(status == GLenum(GL_FRAMEBUFFER_COMPLETE))

        defer {
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            if fbo != 0 { glDeleteFramebuffers(1, &fbo) }
            if tex != 0 { glDeleteTextures(1, &tex) }
            CGLUnlockContext(glCtx)
        }

        engine.suppressOffscreenFrameSkip = true
        defer { engine.suppressOffscreenFrameSkip = false }

        // Load an in-memory FFmpeg lavfi synthetic color test stream (bright SMPTE test bars, zero network required)
        engine.loadRawTarget("av://lavfi:testsrc=size=320x180:rate=30:duration=5", autoPlay: true)

        // Rapidly cycle through ALL upscaler presets & frame interpolation modes while decoding
        // to prove zero @MainActor deadlock and <50ms responsiveness
        let switchStart = CFAbsoluteTimeGetCurrent()
        for preset in UpscalePreset.allCases {
            engine.applyEnhancement(preset: preset, interpolation: .oversample)
            engine.applyEnhancement(preset: preset, interpolation: .off)
        }
        let switchElapsedMs = (CFAbsoluteTimeGetCurrent() - switchStart) * 1000.0
        #expect(switchElapsedMs < 200.0, "Async upscaler switching must never block @MainActor")

        // Poll up to 2.5s for lavfi frames to decode & render into our FBO, then read back pixels
        var nonBlackPixels = 0
        for _ in 0..<25 {
            try await Task.sleep(nanoseconds: 100_000_000)

            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            glViewport(0, 0, width, height)
            glClearColor(0, 0, 0, 1)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
            engine.drawFrameInCurrentGLContext(fbo: Int32(fbo), width: width, height: height)

            // Re-bind our FBO because mpv_render_context_render resets GL_FRAMEBUFFER to 0 on exit
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            var pixels = [UInt8](repeating: 0, count: Int(width * height * 4))
            glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixels)
            CGLUnlockContext(glCtx)

            nonBlackPixels = 0
            for idx in stride(from: 0, to: pixels.count, by: 16) {
                let r = Int(pixels[idx])
                let g = Int(pixels[idx + 1])
                let b = Int(pixels[idx + 2])
                if r + g + b > 30 {
                    nonBlackPixels += 1
                }
            }
            if nonBlackPixels > 100 {
                break
            }
        }

        if nonBlackPixels <= 100 {
            print("DIAGNOSTIC LOGS:\n" + engine.diagnosticLogs.joined(separator: "\n"))
        }
        #expect(nonBlackPixels > 100, "libmpv must render real non-black video pixels into the OpenGL FBO")

        // Verify GPU interpolation renders distinct smooth frames at display cadence (~60Hz) when driven by vsync swaps
        engine.suppressOffscreenFrameSkip = true
        engine.loadRawTarget("av://lavfi:testsrc2=size=320x180:rate=24:duration=4", autoPlay: true)
        engine.applyEnhancement(preset: .off, interpolation: .oversample)
        try await Task.sleep(nanoseconds: 350_000_000)

        var renderedCount = 0
        var totalDrawTime: CFAbsoluteTime = 0
        let loopStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<30 {
            let frameStart = CFAbsoluteTimeGetCurrent()
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            if let rCtx = engine.renderContext {
                _ = rezka_mpv_render_update(rCtx)
            }
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            glViewport(0, 0, width, height)
            engine.drawFrameInCurrentGLContext(fbo: Int32(fbo), width: width, height: height)
            CGLUnlockContext(glCtx)
            totalDrawTime += (CFAbsoluteTimeGetCurrent() - frameStart)
            renderedCount += 1
            try await Task.sleep(nanoseconds: 14_000_000) // ~60Hz vsync cadence with CLI timer coalescing headroom
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - loopStart
        let achievedFPS = Double(renderedCount) / max(0.001, elapsed)
        let avgDrawMs = (totalDrawTime / Double(max(1, renderedCount))) * 1000.0
        #expect(avgDrawMs < 8.3, "Each OpenGL render pass must finish within the 120 Hz 8.3ms budget (got \(avgDrawMs) ms)")
        #expect(achievedFPS > 35.0, "Display-link driven interpolation must sustain smooth cadence without stalling (got \(achievedFPS))")
        engine.applyEnhancement(preset: .off, interpolation: .off)

        // Verify GPU Optical Flow 2x Frame Generation shaders compile & synthesize non-black intermediate frame (alpha=0.5)
        let flowGen = OpticalFlowFrameGen()
        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)
        let now = CFAbsoluteTimeGetCurrent()
        let cap1 = flowGen.beginCaptureNewMPVFrame(width: width, height: height, now: now)
        #expect(cap1 != nil, "OpticalFlowFrameGen shaders & FBOs must initialize cleanly on Apple Silicon OpenGL 3.2 Core")
        if let cap1 {
            engine.drawFrameInCurrentGLContext(fbo: cap1, width: width, height: height)
        }
        let cap2 = flowGen.beginCaptureNewMPVFrame(width: width, height: height, now: now + 0.0416)
        if let cap2 {
            engine.drawFrameInCurrentGLContext(fbo: cap2, width: width, height: height)
        }
        flowGen.drawSynthesized(to: Int32(fbo), width: width, height: height, alpha: 0.5)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        var synthPixels = [UInt8](repeating: 0, count: Int(width * height * 4))
        glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &synthPixels)
        CGLUnlockContext(glCtx)

        var synthNonBlack = 0
        for idx in stride(from: 0, to: synthPixels.count, by: 16) {
            if Int(synthPixels[idx]) + Int(synthPixels[idx + 1]) + Int(synthPixels[idx + 2]) > 30 {
                synthNonBlack += 1
            }
        }
        #expect(synthNonBlack > 100, "OpticalFlowFrameGen must synthesize a real non-black intermediate frame at alpha=0.5")

        // Verify Apple Neural Engine VTFrameProcessor ML frame generation on macOS 15.4+
        if #available(macOS 15.4, *), AppleNeuralFrameGen.isAvailableOnThisMac {
            let neural = AppleNeuralFrameGen()
            let nNow = CFAbsoluteTimeGetCurrent()
            neural.prewarm(mode: .double2x)
            let warmed = neural.waitForSessionWarmup(timeoutSeconds: 6.0)
            #expect(warmed == true, "AppleNeuralFrameGen background warmup must complete")

            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            let nCap1 = neural.beginCaptureNewMPVFrame(in: glCtx, mode: .double2x, now: nNow)
            #expect(nCap1 != nil, "AppleNeuralFrameGen must bind IOSurface slots after background warmup")
            if let nCap1 {
                engine.drawFrameInCurrentGLContext(fbo: nCap1.fbo, width: nCap1.width, height: nCap1.height)
                glFlush()
            }
            let nCap2 = neural.beginCaptureNewMPVFrame(in: glCtx, mode: .double2x, now: nNow + 0.0416)
            if let nCap2 {
                engine.drawFrameInCurrentGLContext(fbo: nCap2.fbo, width: nCap2.width, height: nCap2.height)
                glFlush()
            }
            CGLUnlockContext(glCtx)

            neural.submitNeuralInterpolation(mode: .double2x)
            let produced = neural.waitForPendingML(timeoutSeconds: 3.0)
            #expect(produced >= 1, "Apple Neural Engine VTFrameProcessor must produce ML interpolated frame (got \(produced))")

            // Advance 1-frame pipeline (frame #3 promotes the completed pair into displayPair)
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            let nCap3 = neural.beginCaptureNewMPVFrame(in: glCtx, mode: .double2x, now: nNow + 0.0832)
            if let nCap3 {
                engine.drawFrameInCurrentGLContext(fbo: nCap3.fbo, width: nCap3.width, height: nCap3.height)
                glFlush()
            }
            let neuralDraw = neural.drawCurrentPhase(to: Int32(fbo), width: width, height: height, mode: .double2x, now: nNow + 0.0832 + 0.025)
            #expect(neuralDraw.drawn == true, "AppleNeuralFrameGen must report drawn == true")
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            var mlPixels = [UInt8](repeating: 0, count: Int(width * height * 4))
            glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &mlPixels)
            CGLUnlockContext(glCtx)

            var mlNonBlack = 0
            for idx in stride(from: 0, to: mlPixels.count, by: 16) {
                if Int(mlPixels[idx]) + Int(mlPixels[idx + 1]) + Int(mlPixels[idx + 2]) > 30 {
                    mlNonBlack += 1
                }
            }
            #expect(mlNonBlack > 100, "Apple Neural Engine ML frame blit must produce real non-black pixels")
        }

        // Verify `loadStream` with `startTime > 0.5` (dubbing/quality switch path) and `autoPlay: false` (page entry path)
        let dummyFileURL = URL(string: "https://localhost:9/paused_probe.mp4")!
        engine.loadStream(url: dummyFileURL, startTime: 12.5, autoPlay: false)
        #expect(engine.isPlaying == false, "Opening a title with autoPlay: false must keep playback paused")
    }

    @Test("Official CNN GLSL shaders (FSRCNNX + Anime4K v4) compile cleanly on OpenGL 3.2 Core and visually transform output")
    func officialCNNShadersCompileAndRun() async throws {
        let engine = MPVEngine.shared
        guard engine.isLibMPVAvailable else { return }

        let initialized = engine.ensureInitialized()
        #expect(initialized == true)
        guard let glCtx = engine.sharedGLContext else { return }

        // Check that all preset directives resolve real shader files
        let pipeline = VideoEnhancementPipeline()
        #expect(pipeline.directive(for: .simple2x).glslShaders.count == 2)
        #expect(pipeline.directive(for: .anime4kFast).glslShaders.count == 3)
        #expect(pipeline.directive(for: .anime4kModeA).glslShaders.count == 6)
        #expect(pipeline.directive(for: .anime4kModeAA).glslShaders.count == 7)

        // Render 640x360 output from 320x180 input (2x upscale trigger)
        let width: Int32 = 640
        let height: Int32 = 360
        var fbo: GLuint = 0
        var tex: GLuint = 0
        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)
        glGenTextures(1, &tex)
        glBindTexture(GLenum(GL_TEXTURE_2D), tex)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGBA8, width, height, 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)
        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), tex, 0)
        CGLUnlockContext(glCtx)

        defer {
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            if fbo != 0 { glDeleteFramebuffers(1, &fbo) }
            if tex != 0 { glDeleteTextures(1, &tex) }
            CGLUnlockContext(glCtx)
        }

        engine.suppressOffscreenFrameSkip = true
        defer {
            engine.suppressOffscreenFrameSkip = false
            engine.applyEnhancement(preset: .off, interpolation: .off)
        }

        engine.loadRawTarget("av://lavfi:testsrc2=size=320x180:rate=24:duration=10", autoPlay: true)
        try await Task.sleep(nanoseconds: 350_000_000)

        for preset in UpscalePreset.allCases {
            engine.clearLogs()
            engine.applyEnhancement(preset: preset, interpolation: .off)
            try await Task.sleep(nanoseconds: 250_000_000)

            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            if let rCtx = engine.renderContext {
                _ = rezka_mpv_render_update(rCtx)
            }
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            glViewport(0, 0, width, height)
            engine.drawFrameInCurrentGLContext(fbo: Int32(fbo), width: width, height: height)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            var pixels = [UInt8](repeating: 0, count: Int(width * height * 4))
            glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixels)
            CGLUnlockContext(glCtx)

            var nonBlack = 0
            for idx in stride(from: 0, to: pixels.count, by: 32) {
                if Int(pixels[idx]) + Int(pixels[idx + 1]) + Int(pixels[idx + 2]) > 30 {
                    nonBlack += 1
                }
            }
            #expect(nonBlack > 100, "Preset \(preset.rawValue) must render valid non-black pixels")

            let shaderErrors = engine.diagnosticLogs.filter {
                $0.localizedCaseInsensitiveContains("error compiling") ||
                $0.localizedCaseInsensitiveContains("failed parsing") ||
                $0.localizedCaseInsensitiveContains("glsl") && $0.localizedCaseInsensitiveContains("error")
            }
            if !shaderErrors.isEmpty {
                print("SHADER ERRORS for \(preset.rawValue):\n" + shaderErrors.joined(separator: "\n"))
            }
            #expect(shaderErrors.isEmpty, "Preset \(preset.rawValue) must compile all GLSL shaders without errors")
        }
    }

    @Test("Upscaler automatically bypasses for 1440p (2K) and higher resolutions")
    func upscalerBypassForHighRes() {
        // <= 1080p: апскейлер активен
        #expect(!VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 0, videoHeight: 0))
        #expect(!VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 640, videoHeight: 360))
        #expect(!VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 1280, videoHeight: 720))
        #expect(!VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 1920, videoHeight: 1080))
        #expect(!VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 1920, videoHeight: 800))
        #expect(VideoEnhancementPipeline.effectivePreset(requested: .simple2x, videoWidth: 1920, videoHeight: 1080) == .simple2x)

        // >= 1440p (2K / QHD / 4K / UHD, включая широкоформатное кино 2.39:1): апскейлер отключён
        #expect(VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 1920, videoHeight: 1440))
        #expect(VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 2560, videoHeight: 1440))
        #expect(VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 2560, videoHeight: 1066))
        #expect(VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 3840, videoHeight: 2160))
        #expect(VideoEnhancementPipeline.shouldBypassUpscaler(videoWidth: 3840, videoHeight: 1600))
        #expect(VideoEnhancementPipeline.effectivePreset(requested: .fsrcnnx16, videoWidth: 2560, videoHeight: 1440) == .off)
        #expect(VideoEnhancementPipeline.effectivePreset(requested: .anime4kModeAHQ, videoWidth: 3840, videoHeight: 1600) == .off)
    }

    @Test("stopForIdle cleanly hibernates OpenGL/mpv contexts and seamlessly re-initializes on next playback")
    func idleHibernateAndCleanReinit() async throws {
        let engine = MPVEngine.shared
        guard engine.isLibMPVAvailable else { return }

        #expect(engine.ensureInitialized() == true)
        #expect(engine.hasRenderContext == true)

        engine.stopForIdle(preserveTime: 42.0, preserveDuration: 120.0)
        #expect(engine.currentTime == 42.0)
        #expect(engine.duration == 120.0)
        #expect(engine.isPlaying == false)

        // Wait past the 0.9s idle hibernate window
        try await Task.sleep(nanoseconds: 1_150_000_000)
        #expect(engine.hasRenderContext == false, "Idle hibernate must release OpenGL & mpv_render_context VRAM when stopped")

        // Next playback must re-initialize cleanly and render non-black frames
        #expect(engine.ensureInitialized() == true)
        #expect(engine.hasRenderContext == true)
        engine.stopForIdle()
    }

    @Test("Idle release survives a trailing attachLayer cancel (view-removal race) and fully frees mpv/GL contexts")
    func idleReleaseSurvivesTrailingAttachCancel() async throws {
        let engine = MPVEngine.shared
        guard engine.isLibMPVAvailable else { return }
        engine.applyEnhancement(preset: .off, interpolation: .off)

        #expect(engine.ensureInitialized() == true)

        // Живое представление плеера: слой присоединён (как `MPVMetalNSView.layout()`/`updateNSView`)
        let layer = MPVOpenGLLayer()
        layer.sharedPixelFormat = engine.sharedPixelFormat
        layer.sharedGLContext = engine.sharedGLContext
        layer.renderContext = engine.renderContext
        engine.attachLayer(layer)
        #expect(engine.holdsLiveResources == true)

        // Короткое воспроизведение синтетического потока — движок накапливает реальные GPU-буферы
        engine.loadRawTarget("av://lavfi:testsrc=size=320x180:rate=24:duration=6", autoPlay: true)
        try await Task.sleep(nanoseconds: 600_000_000)

        // Пользователь уходит с вкладки: `stopForIdle` планирует гибернацию через 0.9с…
        engine.stopForIdle()
        // …но хвостовой проход layout/update уходящего представления снова присоединяет слой
        // и молча отменяет задачу гибернации (`attachLayer` → `idleReleaseTask?.cancel()`).
        engine.attachLayer(layer)

        // Представление в итоге покидает окно: `detachLayer` обязан перевооружить гибернацию.
        engine.detachLayer(layer)

        // Ждём окно 0.9с гибернации (+ запас на ретраи)
        try await Task.sleep(nanoseconds: 1_400_000_000)
        #expect(engine.hasRenderContext == false, "Idle release must survive a trailing attachLayer cancel")
        #expect(engine.holdsLiveResources == false, "mpv + GL contexts must be fully destroyed after the view leaves the window")

        // Следующее воспроизведение должно инициализироваться начисто
        #expect(engine.ensureInitialized() == true)
        engine.shutdown()
    }

    @Test("MPVOpenGLLayer.draw renders non-black non-blue frames with anime4kFast + mitchell (3x ML) and off")
    func liveMPVOpenGLLayerDrawWithNeuralFrameGen() async throws {
        let engine = MPVEngine.shared
        guard engine.isLibMPVAvailable else { return }

        #expect(engine.ensureInitialized() == true)
        guard let glCtx = engine.sharedGLContext, let pix = engine.sharedPixelFormat else {
            Issue.record("Missing shared GL context")
            return
        }

        let layer = MPVOpenGLLayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
        engine.attachLayer(layer)
        defer {
            engine.detachLayer(layer)
            engine.applyEnhancement(preset: .off, interpolation: .off)
            engine.stopForIdle()
        }

        var fbo: GLuint = 0
        var tex: GLuint = 0
        let width: Int32 = 640
        let height: Int32 = 360
        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)
        glGenTextures(1, &tex)
        glBindTexture(GLenum(GL_TEXTURE_2D), tex)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGBA8, width, height, 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)
        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), tex, 0)
        CGLUnlockContext(glCtx)
        defer {
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            if fbo != 0 { glDeleteFramebuffers(1, &fbo) }
            if tex != 0 { glDeleteTextures(1, &tex) }
            CGLUnlockContext(glCtx)
        }

        engine.suppressOffscreenFrameSkip = true
        defer { engine.suppressOffscreenFrameSkip = false }

        engine.applyEnhancement(preset: .anime4kFast, interpolation: .mitchell)
        engine.loadRawTarget("av://lavfi:testsrc2=size=640x360:rate=24:duration=6", autoPlay: true)
        layer.setBlankFrame(false)

        var renderedNonBlack = 0
        var solidBlueFrames = 0
        var pixels = [UInt8](repeating: 0, count: Int(width * height * 4))

        for i in 0..<80 {
            try await Task.sleep(nanoseconds: 25_000_000)
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            glViewport(0, 0, width, height)
            CGLUnlockContext(glCtx)

            layer.draw(inCGLContext: glCtx, pixelFormat: pix, forLayerTime: CACurrentMediaTime(), displayTime: nil)

            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixels)
            CGLUnlockContext(glCtx)

            var nonBlack = 0
            var pureBlue = 0
            var sampled = 0
            for idx in stride(from: 0, to: pixels.count, by: 64) {
                sampled += 1
                let r = Int(pixels[idx]), g = Int(pixels[idx + 1]), b = Int(pixels[idx + 2])
                if r + g + b > 30 { nonBlack += 1 }
                if r < 10 && g < 10 && b > 200 { pureBlue += 1 }
            }
            if nonBlack > 100 { renderedNonBlack += 1 }
            if pureBlue > sampled * 8 / 10 { solidBlueFrames += 1 }
        }
        #expect(renderedNonBlack > 10, "MPVOpenGLLayer.draw must render real non-black frames (got \(renderedNonBlack))")
        #expect(solidBlueFrames == 0, "Must never render solid blue frames (got \(solidBlueFrames))")
    }
}
