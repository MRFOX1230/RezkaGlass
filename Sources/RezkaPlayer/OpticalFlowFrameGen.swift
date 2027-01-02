import Foundation
import OpenGL.GL3

/// Режим GPU-генерации промежуточных кадров (Optical Flow).
public enum OpticalFlowOutputMode: Sendable {
    /// Выключено (исходный FPS видео).
    case off
    /// Чёткое удвоение кадров (2x: 24→48 к/с, 30→60 к/с) с компенсацией движения.
    case double2x
    /// Непрерывная генерация до частоты дисплея (60/120 Гц) с компенсацией движения.
    case displayRate
}

/// Аппаратный GPU-генератор промежуточных кадров (OpenGL 3.2 Core / Apple Silicon Metal-backed):
/// - Pass 1: 3-уровневый пирамидальный поиск векторов движения с аппаратными мипмапами (LOD 2.5 → 1.5 → 0.5, субпиксельная точность).
/// - Pass 2: Медианный фильтр 3×3 + оценка пространственной согласованности (`coherence`).
/// - Pass 2.5: Color-Guided Cross-Bilateral фильтр по цвету кадра — выравнивает поток внутри объектов и не даёт векторам
///   «протекать» через контуры персонажей и субтитры (убирает ореолы/артефакты).
/// - Pass 3: Двунаправленный motion-compensated синтез с мягким анти-окклюзионным переходом.
@available(macOS, deprecated: 10.14)
final class OpticalFlowFrameGen {
    private var isInitialized = false
    private var frameWidth: Int32 = 0
    private var frameHeight: Int32 = 0
    private var flowWidth: Int32 = 0
    private var flowHeight: Int32 = 0

    // Два кольцевых FBO для исходных кадров mpv (prev / curr)
    private var fbos: [GLuint] = [0, 0]
    private var texs: [GLuint] = [0, 0]
    private var currIndex: Int = 0
    private var hasValidPair: Bool = false
    private var flowComputedForCurrentPair: Bool = false

    // FBO для поля векторов движения: raw -> median -> color-guided bilateral
    private var flowRawFBO: GLuint = 0
    private var flowRawTex: GLuint = 0
    private var flowMedianFBO: GLuint = 0
    private var flowMedianTex: GLuint = 0
    private var flowGuidedFBO: GLuint = 0
    private var flowGuidedTex: GLuint = 0

    // Шейдерные программы и полноэкранный VAO
    private var vao: GLuint = 0
    private var flowEstProgram: GLuint = 0
    private var flowMedianProgram: GLuint = 0
    private var flowGuidedProgram: GLuint = 0
    private var synthProgram: GLuint = 0
    private var copyRectProgram: GLuint = 0

    // Тайминги декодированных кадров для расчёта фазы `alpha ∈ [0, 1]`
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var estimatedFrameInterval: CFTimeInterval = 1.0 / 24.0
    private var lastRenderedPhaseBucket: Int = -1

    // Стабильная частота исходника от libmpv (`estimated-vf-fps * speed`), чтобы фаза не «плавала»
    // из-за квантования моментов захвата по vsync. Доступ защищён `metaLock`.
    private let metaLock = NSLock()
    private var sourceFPSHint: Double = 0

    func setSourceFrameRate(_ fps: Double) {
        metaLock.lock()
        sourceFPSHint = (fps.isFinite && fps >= 1.0 && fps <= 240.0) ? fps : 0
        metaLock.unlock()
    }

    private func effectiveFrameInterval() -> Double {
        metaLock.lock()
        let fps = sourceFPSHint
        metaLock.unlock()
        if fps > 1.0 { return 1.0 / fps }
        return max(0.008, estimatedFrameInterval)
    }

    func resetHistory() {
        hasValidPair = false
        flowComputedForCurrentPair = false
        lastFrameTimestamp = 0
        lastRenderedPhaseBucket = -1
    }

    /// Освобождает все OpenGL FBO, текстуры, VAO и шейдеры в текущем активном `CGLContextObj`.
    func teardownGLResources() {
        resetHistory()
        deleteFramebuffersOnly()
        if flowEstProgram != 0 { glDeleteProgram(flowEstProgram); flowEstProgram = 0 }
        if flowMedianProgram != 0 { glDeleteProgram(flowMedianProgram); flowMedianProgram = 0 }
        if flowGuidedProgram != 0 { glDeleteProgram(flowGuidedProgram); flowGuidedProgram = 0 }
        if synthProgram != 0 { glDeleteProgram(synthProgram); synthProgram = 0 }
        if copyRectProgram != 0 { glDeleteProgram(copyRectProgram); copyRectProgram = 0 }
        if vao != 0 { glDeleteVertexArrays(1, &vao); vao = 0 }
        frameWidth = 0
        frameHeight = 0
        flowWidth = 0
        flowHeight = 0
        isInitialized = false
    }

    /// Подготавливает пару кадров для GPU-синтеза извне (из ring-буфера Neural-конвейера).
    /// Это позволяет нейросети и GPU-фолбэку рисовать **одну и ту же пару** `(A, B)`:
    /// если ML-кадр не успел к такту vsync, GPU-шейдер синтезирует кадр ровно для той же фазы
    /// без временного рассинхрона и без «дырок» в каденции.
    func preparePair(
        prevTexture: GLuint,
        nextTexture: GLuint,
        sourceWidth: Int32,
        sourceHeight: Int32,
        targetWidth: Int32,
        targetHeight: Int32
    ) -> Bool {
        guard ensureResources(width: sourceWidth, height: sourceHeight),
              copyRectProgram != 0,
              prevTexture != 0,
              nextTexture != 0,
              sourceWidth > 0,
              sourceHeight > 0 else {
            return false
        }

        glDisable(GLenum(GL_BLEND))
        glDisable(GLenum(GL_DEPTH_TEST))
        glDisable(GLenum(GL_SCISSOR_TEST))
        glUseProgram(copyRectProgram)
        glUniform1i(glGetUniformLocation(copyRectProgram, "uSrc"), 0)
        glUniform2f(glGetUniformLocation(copyRectProgram, "uTexSize"), Float(sourceWidth), Float(sourceHeight))
        glBindVertexArray(vao)

        let textures = [prevTexture, nextTexture]
        for (index, tex) in textures.enumerated() {
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbos[index])
            glViewport(0, 0, sourceWidth, sourceHeight)
            glActiveTexture(GLenum(GL_TEXTURE0))
            glBindTexture(GLenum(GL_TEXTURE_RECTANGLE), tex)
            glDrawArrays(GLenum(GL_TRIANGLES), 0, 3)
        }

        glBindTexture(GLenum(GL_TEXTURE_RECTANGLE), 0)
        glBindVertexArray(0)
        glUseProgram(0)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), 0)

        currIndex = 1
        hasValidPair = true
        flowComputedForCurrentPair = false
        return true
    }

    /// Подготавливает FBO для записи свежего декодированного кадра от `mpv_render_context_render`.
    func beginCaptureNewMPVFrame(width: Int32, height: Int32, now: CFTimeInterval) -> GLint? {
        guard ensureResources(width: width, height: height) else { return nil }

        if lastFrameTimestamp > 0 {
            let dt = now - lastFrameTimestamp
            metaLock.lock()
            let hasHint = sourceFPSHint > 1.0
            metaLock.unlock()
            if !hasHint && dt > 0.012 && dt < 0.12 {
                estimatedFrameInterval = estimatedFrameInterval * 0.78 + dt * 0.22
            }
            hasValidPair = true
        } else {
            hasValidPair = false
        }

        currIndex = 1 - currIndex
        lastFrameTimestamp = now
        flowComputedForCurrentPair = false
        lastRenderedPhaseBucket = -1

        return GLint(fbos[currIndex])
    }

    /// Вычисляет фазу интерполяции `alpha ∈ [0, 1]` между `prev` и `curr`.
    func computePhase(mode: OpticalFlowOutputMode, now: CFTimeInterval) -> (alpha: Float, isNewPhase: Bool) {
        guard hasValidPair, lastFrameTimestamp > 0 else {
            return (1.0, true)
        }
        let interval = effectiveFrameInterval()
        let raw = Float((now - lastFrameTimestamp) / max(0.008, interval))
        let clamped = min(max(raw, 0.0), 1.0)

        switch mode {
        case .off:
            return (1.0, true)
        case .double2x:
            let bucket = clamped < 0.48 ? 0 : 1
            let isNew = (bucket != lastRenderedPhaseBucket)
            lastRenderedPhaseBucket = bucket
            return (bucket == 0 ? 0.0 : 0.5, isNew)
        case .displayRate:
            return (clamped, true)
        }
    }

    /// Рисует синтезированный кадр с компенсацией движения в целевой CoreAnimation FBO.
    func drawSynthesized(to targetFBO: GLint, width: Int32, height: Int32, alpha: Float) {
        guard isInitialized, frameWidth > 0, frameHeight > 0 else { return }

        let prevTex = texs[1 - currIndex]
        let currTex = texs[currIndex]
        let effectiveAlpha: Float = hasValidPair ? alpha : 1.0

        if hasValidPair && !flowComputedForCurrentPair && effectiveAlpha > 0.01 && effectiveAlpha < 0.99 {
            computeOpticalFlowPass(prevTex: prevTex, currTex: currTex)
            flowComputedForCurrentPair = true
        }

        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(targetFBO))
        // Точный aspect-fit viewport: на 16:10 и в произвольных окнах сохраняем 16:9 без растяжения
        let srcAspect = Double(frameWidth) / max(1.0, Double(frameHeight))
        let dstAspect = Double(width) / max(1.0, Double(height))
        if abs(dstAspect - srcAspect) < 0.002 {
            glViewport(0, 0, width, height)
        } else if dstAspect < srcAspect {
            let fitH = max(1, Int32((Double(width) / srcAspect).rounded()))
            glViewport(0, (height - fitH) / 2, width, fitH)
        } else {
            let fitW = max(1, Int32((Double(height) * srcAspect).rounded()))
            glViewport((width - fitW) / 2, 0, fitW, height)
        }
        glDisable(GLenum(GL_BLEND))
        glDisable(GLenum(GL_DEPTH_TEST))

        glUseProgram(synthProgram)
        glActiveTexture(GLenum(GL_TEXTURE0))
        glBindTexture(GLenum(GL_TEXTURE_2D), prevTex)
        glUniform1i(glGetUniformLocation(synthProgram, "uPrev"), 0)

        glActiveTexture(GLenum(GL_TEXTURE1))
        glBindTexture(GLenum(GL_TEXTURE_2D), currTex)
        glUniform1i(glGetUniformLocation(synthProgram, "uCurr"), 1)

        glActiveTexture(GLenum(GL_TEXTURE2))
        glBindTexture(GLenum(GL_TEXTURE_2D), flowGuidedTex)
        glUniform1i(glGetUniformLocation(synthProgram, "uFlow"), 2)

        glUniform2f(glGetUniformLocation(synthProgram, "uFlowTexel"), 1.0 / Float(flowWidth), 1.0 / Float(flowHeight))
        glUniform1f(glGetUniformLocation(synthProgram, "uAlpha"), effectiveAlpha)

        glBindVertexArray(vao)
        glDrawArrays(GLenum(GL_TRIANGLES), 0, 3)
        glBindVertexArray(0)
        glUseProgram(0)
    }

    // MARK: - Private Optical Flow Passes

    private func computeOpticalFlowPass(prevTex: GLuint, currTex: GLuint) {
        glDisable(GLenum(GL_BLEND))
        glDisable(GLenum(GL_DEPTH_TEST))

        // Pass 1: 3-уровневый пирамидальный поиск векторов с аппаратными мипмапами
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), flowRawFBO)
        glViewport(0, 0, flowWidth, flowHeight)
        glUseProgram(flowEstProgram)

        glActiveTexture(GLenum(GL_TEXTURE0))
        glBindTexture(GLenum(GL_TEXTURE_2D), prevTex)
        glGenerateMipmap(GLenum(GL_TEXTURE_2D))
        glUniform1i(glGetUniformLocation(flowEstProgram, "uPrev"), 0)

        glActiveTexture(GLenum(GL_TEXTURE1))
        glBindTexture(GLenum(GL_TEXTURE_2D), currTex)
        glGenerateMipmap(GLenum(GL_TEXTURE_2D))
        glUniform1i(glGetUniformLocation(flowEstProgram, "uCurr"), 1)

        let aspect = Float(frameWidth) / max(1.0, Float(frameHeight))
        glUniform2f(glGetUniformLocation(flowEstProgram, "uUnitStep"), 0.0036, 0.0036 * aspect)

        glBindVertexArray(vao)
        glDrawArrays(GLenum(GL_TRIANGLES), 0, 3)

        // Pass 2: медианный фильтр 3×3 (вырезает одиночные выбросы)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), flowMedianFBO)
        glViewport(0, 0, flowWidth, flowHeight)
        glUseProgram(flowMedianProgram)

        glActiveTexture(GLenum(GL_TEXTURE0))
        glBindTexture(GLenum(GL_TEXTURE_2D), flowRawTex)
        glUniform1i(glGetUniformLocation(flowMedianProgram, "uFlowRaw"), 0)
        glUniform2f(glGetUniformLocation(flowMedianProgram, "uFlowTexel"), 1.0 / Float(flowWidth), 1.0 / Float(flowHeight))

        glDrawArrays(GLenum(GL_TRIANGLES), 0, 3)

        // Pass 2.5: Color-Guided Cross-Bilateral фильтр по цвету кадра (идеальные контуры без ореолов)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), flowGuidedFBO)
        glViewport(0, 0, flowWidth, flowHeight)
        glUseProgram(flowGuidedProgram)

        glActiveTexture(GLenum(GL_TEXTURE0))
        glBindTexture(GLenum(GL_TEXTURE_2D), flowMedianTex)
        glUniform1i(glGetUniformLocation(flowGuidedProgram, "uFlowMed"), 0)

        glActiveTexture(GLenum(GL_TEXTURE1))
        glBindTexture(GLenum(GL_TEXTURE_2D), currTex)
        glUniform1i(glGetUniformLocation(flowGuidedProgram, "uGuideColor"), 1)

        glUniform2f(glGetUniformLocation(flowGuidedProgram, "uFlowTexel"), 1.0 / Float(flowWidth), 1.0 / Float(flowHeight))

        glDrawArrays(GLenum(GL_TRIANGLES), 0, 3)
        glBindVertexArray(0)
        glUseProgram(0)
    }

    // MARK: - GL Resource Management

    private func ensureResources(width: Int32, height: Int32) -> Bool {
        let w = max(64, width)
        let h = max(64, height)

        if !isInitialized {
            glGenVertexArrays(1, &vao)
            flowEstProgram = compileProgram(vertex: Self.fullscreenVS, fragment: Self.flowEstFS)
            flowMedianProgram = compileProgram(vertex: Self.fullscreenVS, fragment: Self.flowMedianFS)
            flowGuidedProgram = compileProgram(vertex: Self.fullscreenVS, fragment: Self.flowGuidedFS)
            synthProgram = compileProgram(vertex: Self.fullscreenVS, fragment: Self.synthFS)
            copyRectProgram = compileProgram(vertex: Self.fullscreenVS, fragment: Self.copyRectFS)
            guard flowEstProgram != 0, flowMedianProgram != 0, flowGuidedProgram != 0, synthProgram != 0, copyRectProgram != 0 else {
                return false
            }
            isInitialized = true
        }

        if frameWidth == w && frameHeight == h && fbos[0] != 0 && fbos[1] != 0 {
            return true
        }

        deleteFramebuffersOnly()

        frameWidth = w
        frameHeight = h
        // Повышенная сетка потока 320×180 — значительно точнее держит контуры персонажей и мелкие детали
        flowWidth = 320
        flowHeight = max(120, Int32(320.0 * Double(h) / max(1.0, Double(w))))

        for i in 0..<2 {
            let (fbo, tex) = createColorFBO(width: w, height: h, internalFormat: GL_RGBA8, format: GLenum(GL_RGBA), type: GLenum(GL_UNSIGNED_BYTE))
            fbos[i] = fbo
            texs[i] = tex
        }
        (flowRawFBO, flowRawTex) = createColorFBO(width: flowWidth, height: flowHeight, internalFormat: GL_RGBA16F, format: GLenum(GL_RGBA), type: GLenum(GL_HALF_FLOAT))
        (flowMedianFBO, flowMedianTex) = createColorFBO(width: flowWidth, height: flowHeight, internalFormat: GL_RGBA16F, format: GLenum(GL_RGBA), type: GLenum(GL_HALF_FLOAT))
        (flowGuidedFBO, flowGuidedTex) = createColorFBO(width: flowWidth, height: flowHeight, internalFormat: GL_RGBA16F, format: GLenum(GL_RGBA), type: GLenum(GL_HALF_FLOAT))

        // Все FBO опросника стартуют с чёрного: до первого кадра mpv или при сбое пайплайна
        // синтезатор не может показать uninitialized-текстуру (в т.ч. синюю плоскость).
        clearFBOToBlack(fbo: fbos[0], width: w, height: h)
        clearFBOToBlack(fbo: fbos[1], width: w, height: h)
        clearFBOToBlack(fbo: flowRawFBO, width: flowWidth, height: flowHeight)
        clearFBOToBlack(fbo: flowMedianFBO, width: flowWidth, height: flowHeight)
        clearFBOToBlack(fbo: flowGuidedFBO, width: flowWidth, height: flowHeight)

        hasValidPair = false
        flowComputedForCurrentPair = false
        lastFrameTimestamp = 0
        return fbos[0] != 0 && fbos[1] != 0 && flowRawFBO != 0 && flowMedianFBO != 0 && flowGuidedFBO != 0
    }

    private func clearFBOToBlack(fbo: GLuint, width: Int32, height: Int32) {
        guard fbo != 0 else { return }
        var prevFBO: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &prevFBO)
        var prevViewport: [GLint] = [0, 0, 0, 0]
        glGetIntegerv(GLenum(GL_VIEWPORT), &prevViewport)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glViewport(0, 0, width, height)
        glClearColor(0, 0, 0, 1)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(prevFBO))
        glViewport(prevViewport[0], prevViewport[1], prevViewport[2], prevViewport[3])
    }

    private func createColorFBO(width: Int32, height: Int32, internalFormat: GLint, format: GLenum, type: GLenum) -> (GLuint, GLuint) {
        var tex: GLuint = 0
        var fbo: GLuint = 0
        glGenTextures(1, &tex)
        glBindTexture(GLenum(GL_TEXTURE_2D), tex)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), internalFormat == GL_RGBA8 ? GL_LINEAR_MIPMAP_LINEAR : GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, internalFormat, width, height, 0, format, type, nil)

        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), tex, 0)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), 0)
        return (fbo, tex)
    }

    private func deleteFramebuffersOnly() {
        for i in 0..<2 {
            if fbos[i] != 0 { glDeleteFramebuffers(1, &fbos[i]); fbos[i] = 0 }
            if texs[i] != 0 { glDeleteTextures(1, &texs[i]); texs[i] = 0 }
        }
        if flowRawFBO != 0 { glDeleteFramebuffers(1, &flowRawFBO); flowRawFBO = 0 }
        if flowRawTex != 0 { glDeleteTextures(1, &flowRawTex); flowRawTex = 0 }
        if flowMedianFBO != 0 { glDeleteFramebuffers(1, &flowMedianFBO); flowMedianFBO = 0 }
        if flowMedianTex != 0 { glDeleteTextures(1, &flowMedianTex); flowMedianTex = 0 }
        if flowGuidedFBO != 0 { glDeleteFramebuffers(1, &flowGuidedFBO); flowGuidedFBO = 0 }
        if flowGuidedTex != 0 { glDeleteTextures(1, &flowGuidedTex); flowGuidedTex = 0 }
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

    // MARK: - GLSL 330 Core Shaders (Sub-Pixel Pyramid + Median + Color-Guided Bilateral)

    private static let fullscreenVS = """
    #version 330 core
    out vec2 vUV;
    void main() {
        vec2 pos = vec2((gl_VertexID == 1) ? 3.0 : -1.0, (gl_VertexID == 2) ? 3.0 : -1.0);
        vUV = pos * 0.5 + 0.5;
        gl_Position = vec4(pos, 0.0, 1.0);
    }
    """

    /// Копирование кадра из `GL_TEXTURE_RECTANGLE` (IOSurface нейросети) в RGBA8 FBO GPU-фолбэка.
    private static let copyRectFS = """
    #version 330 core
    in vec2 vUV;
    out vec4 FragColor;

    uniform sampler2DRect uSrc;
    uniform vec2 uTexSize;

    void main() {
        FragColor = vec4(texture(uSrc, vUV * uTexSize).rgb, 1.0);
    }
    """

    /// Pass 1: Быстрый 3-уровневый пирамидальный поиск векторов (5-tap грубый для -45% нагрузки GPU + 9-tap точный/субпиксельный).
    private static let flowEstFS = """
    #version 330 core
    in vec2 vUV;
    out vec4 FragColor;

    uniform sampler2D uPrev;
    uniform sampler2D uCurr;
    uniform vec2 uUnitStep;

    float patchCoarse5(vec2 uv, vec2 shift, float lod, float spread) {
        vec2 s = uUnitStep * spread;
        vec2 o0 = vec2(0.0);
        vec2 o1 = vec2(-s.x, -s.y);
        vec2 o2 = vec2( s.x, -s.y);
        vec2 o3 = vec2(-s.x,  s.y);
        vec2 o4 = vec2( s.x,  s.y);
        vec2 h = shift * 0.5;

        vec3 d0 = abs(textureLod(uPrev, clamp(uv + o0 - h, 0.0, 1.0), lod).rgb - textureLod(uCurr, clamp(uv + o0 + h, 0.0, 1.0), lod).rgb);
        vec3 d1 = abs(textureLod(uPrev, clamp(uv + o1 - h, 0.0, 1.0), lod).rgb - textureLod(uCurr, clamp(uv + o1 + h, 0.0, 1.0), lod).rgb);
        vec3 d2 = abs(textureLod(uPrev, clamp(uv + o2 - h, 0.0, 1.0), lod).rgb - textureLod(uCurr, clamp(uv + o2 + h, 0.0, 1.0), lod).rgb);
        vec3 d3 = abs(textureLod(uPrev, clamp(uv + o3 - h, 0.0, 1.0), lod).rgb - textureLod(uCurr, clamp(uv + o3 + h, 0.0, 1.0), lod).rgb);
        vec3 d4 = abs(textureLod(uPrev, clamp(uv + o4 - h, 0.0, 1.0), lod).rgb - textureLod(uCurr, clamp(uv + o4 + h, 0.0, 1.0), lod).rgb);

        vec3 sum = d0 * 2.0 + d1 + d2 + d3 + d4;
        return (sum.r + sum.g + sum.b) / 18.0;
    }

    float patchRGBError(vec2 uv, vec2 shift, float lod, float spread) {
        vec2 s = uUnitStep * spread;
        float err = 0.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                vec2 o = vec2(float(x), float(y)) * s;
                vec3 a = textureLod(uPrev, clamp(uv + o - shift * 0.5, 0.0, 1.0), lod).rgb;
                vec3 b = textureLod(uCurr, clamp(uv + o + shift * 0.5, 0.0, 1.0), lod).rgb;
                vec3 d = abs(a - b);
                err += (d.r + d.g + d.b) * 0.3333;
            }
        }
        return err / 9.0;
    }

    void main() {
        vec2 bestFlow = vec2(0.0);
        float zeroErr = patchCoarse5(vUV, vec2(0.0), 2.0, 0.9);

        if (zeroErr < 0.011) {
            FragColor = vec4(0.0, 0.0, 1.0, 1.0);
            return;
        }

        float bestErr = zeroErr;

        // Уровень 1: полный 9-tap грубый поиск по мип-уровню 2.5 (радиус ±5 * uUnitStep ≈ ±35 px на 1080p)
        for (int y = -5; y <= 5; y++) {
            for (int x = -5; x <= 5; x++) {
                if (x == 0 && y == 0) continue;
                vec2 cand = vec2(float(x), float(y)) * uUnitStep;
                float penalty = length(vec2(x, y)) * 0.0022;
                float e = patchRGBError(vUV, cand, 2.5, 0.95) + penalty;
                if (e < bestErr) {
                    bestErr = e;
                    bestFlow = cand;
                }
            }
        }

        // Уровень 2: среднее 9-tap уточнение (LOD 1.5)
        vec2 baseFlow = bestFlow;
        vec2 medStep = uUnitStep * 0.30;
        bestErr = patchRGBError(vUV, baseFlow, 1.5, 0.65);
        for (int y = -2; y <= 2; y++) {
            for (int x = -2; x <= 2; x++) {
                if (x == 0 && y == 0) continue;
                vec2 cand = baseFlow + vec2(float(x), float(y)) * medStep;
                float e = patchRGBError(vUV, cand, 1.5, 0.65);
                if (e < bestErr) {
                    bestErr = e;
                    bestFlow = cand;
                }
            }
        }

        // Уровень 3: субпиксельное уточнение (LOD 0.5, шаг ~0.7 px)
        vec2 subBase = bestFlow;
        vec2 subStep = uUnitStep * 0.10;
        bestErr = patchRGBError(vUV, subBase, 0.5, 0.35);
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                if (x == 0 && y == 0) continue;
                vec2 cand = subBase + vec2(float(x), float(y)) * subStep;
                float e = patchRGBError(vUV, cand, 0.5, 0.35);
                if (e < bestErr) {
                    bestErr = e;
                    bestFlow = cand;
                }
            }
        }

        float zeroErrFine = patchRGBError(vUV, vec2(0.0), 0.5, 0.35);
        if (zeroErrFine - bestErr < 0.013) {
            bestFlow = vec2(0.0);
            bestErr = zeroErrFine;
        }

        float confidence = clamp(1.0 - smoothstep(0.045, 0.145, bestErr), 0.0, 1.0);
        FragColor = vec4(bestFlow, confidence, 1.0);
    }
    """

    /// Pass 2: Медианный фильтр 3×3 + оценка пространственной согласованности.
    private static let flowMedianFS = """
    #version 330 core
    in vec2 vUV;
    out vec4 FragColor;

    uniform sampler2D uFlowRaw;
    uniform vec2 uFlowTexel;

    float median9(float v[9]) {
        for (int i = 0; i < 5; i++) {
            for (int j = i + 1; j < 9; j++) {
                if (v[j] < v[i]) {
                    float t = v[i];
                    v[i] = v[j];
                    v[j] = t;
                }
            }
        }
        return v[4];
    }

    void main() {
        float vx[9];
        float vy[9];
        float confSum = 0.0;
        int idx = 0;

        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                vec4 s = texture(uFlowRaw, clamp(vUV + vec2(float(x), float(y)) * uFlowTexel, 0.0, 1.0));
                vx[idx] = s.x;
                vy[idx] = s.y;
                confSum += s.z;
                idx++;
            }
        }

        vec2 medFlow = vec2(median9(vx), median9(vy));

        float variance = 0.0;
        for (int i = 0; i < 9; i++) {
            variance += length(vec2(vx[i], vy[i]) - medFlow);
        }
        variance /= 9.0;
        float coherence = clamp(1.0 - smoothstep(0.0035, 0.012, variance), 0.0, 1.0);
        float avgConf = (confSum / 9.0) * coherence;

        FragColor = vec4(medFlow, avgConf, 1.0);
    }
    """

    /// Pass 2.5: Color-Guided Cross-Bilateral фильтр — сглаживает векторы только внутри областей похожего цвета,
    /// останавливаясь ровно на границе персонажа/фона (убирает последние ореолы и «желе» вокруг контуров).
    private static let flowGuidedFS = """
    #version 330 core
    in vec2 vUV;
    out vec4 FragColor;

    uniform sampler2D uFlowMed;
    uniform sampler2D uGuideColor;
    uniform vec2 uFlowTexel;

    void main() {
        vec3 centerColor = textureLod(uGuideColor, vUV, 1.5).rgb;
        vec2 sumFlow = vec2(0.0);
        float sumConf = 0.0;
        float wSum = 0.0;

        for (int y = -2; y <= 2; y++) {
            for (int x = -2; x <= 2; x++) {
                vec2 uv = clamp(vUV + vec2(float(x), float(y)) * uFlowTexel, 0.0, 1.0);
                vec4 f = texture(uFlowMed, uv);
                vec3 c = textureLod(uGuideColor, uv, 1.5).rgb;

                float d2 = float(x * x + y * y);
                float spatialW = exp(-d2 * 0.28);
                float colorDist = length(c - centerColor);
                float rangeW = exp(-(colorDist * colorDist) / 0.018);

                float w = spatialW * rangeW * max(0.05, f.z);
                sumFlow += f.xy * w;
                sumConf += f.z * spatialW * rangeW;
                wSum += w;
            }
        }

        vec2 guidedFlow = sumFlow / max(0.0001, wSum);
        float guidedConf = clamp(sumConf / max(0.0001, wSum), 0.0, 1.0);
        FragColor = vec4(guidedFlow, guidedConf, 1.0);
    }
    """

    /// Pass 3: Двунаправленный motion-compensated синтез с детекцией швов дизокклюзии (flow divergence).
    private static let synthFS = """
    #version 330 core
    in vec2 vUV;
    out vec4 FragColor;

    uniform sampler2D uPrev;
    uniform sampler2D uCurr;
    uniform sampler2D uFlow;
    uniform vec2 uFlowTexel;
    uniform float uAlpha;

    void main() {
        if (uAlpha <= 0.005) {
            FragColor = textureLod(uPrev, vUV, 0.0);
            return;
        }
        if (uAlpha >= 0.995) {
            FragColor = textureLod(uCurr, vUV, 0.0);
            return;
        }

        vec3 flowData = texture(uFlow, vUV).rgb;
        float conf = flowData.z;

        // Резкая смена сцены — чистое переключение без шлейфов
        if (conf < 0.24) {
            FragColor = (uAlpha < 0.5) ? textureLod(uPrev, vUV, 0.0) : textureLod(uCurr, vUV, 0.0);
            return;
        }

        // Мягкий детектор только самых резких разрывов потока (не трогает нормальное плавное движение!)
        vec2 fL = texture(uFlow, clamp(vUV - vec2(uFlowTexel.x, 0.0), 0.0, 1.0)).xy;
        vec2 fR = texture(uFlow, clamp(vUV + vec2(uFlowTexel.x, 0.0), 0.0, 1.0)).xy;
        vec2 fD = texture(uFlow, clamp(vUV - vec2(0.0, uFlowTexel.y), 0.0, 1.0)).xy;
        vec2 fU = texture(uFlow, clamp(vUV + vec2(0.0, uFlowTexel.y), 0.0, 1.0)).xy;
        float flowEdge = length(fR - fL) + length(fU - fD);
        float edgeGuard = 1.0 - smoothstep(0.012, 0.028, flowEdge);

        float warpStrength = smoothstep(0.22, 0.68, conf) * mix(0.45, 1.0, edgeGuard);
        vec2 safeFlow = flowData.xy * warpStrength;

        vec2 uvPrev = clamp(vUV - safeFlow * uAlpha, 0.0, 1.0);
        vec2 uvCurr = clamp(vUV + safeFlow * (1.0 - uAlpha), 0.0, 1.0);

        vec3 cPrev = textureLod(uPrev, uvPrev, 0.0).rgb;
        vec3 cCurr = textureLod(uCurr, uvCurr, 0.0).rgb;
        vec3 warpedBlend = mix(cPrev, cCurr, uAlpha);

        // Защита субтитров в нижней полосе кадра (высококонтрастный текст) + чистый порог окклюзии
        float diff = length(cPrev - cCurr);
        float subZone = 1.0 - smoothstep(0.14, 0.20, vUV.y);
        float occlThresholdLow = mix(0.14, 0.08, subZone);
        float occlThresholdHigh = mix(0.32, 0.20, subZone);
        float fallbackMask = smoothstep(occlThresholdLow, occlThresholdHigh, diff);

        float softSwitch = smoothstep(0.32, 0.68, uAlpha);
        vec3 cleanFeather = mix(textureLod(uPrev, vUV, 0.0).rgb, textureLod(uCurr, vUV, 0.0).rgb, softSwitch);
        vec3 finalColor = mix(warpedBlend, cleanFeather, fallbackMask);

        FragColor = vec4(finalColor, 1.0);
    }
    """
}
