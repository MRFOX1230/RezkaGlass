#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics
import SwiftUI

// Генерирует macOS App Icon (1024×1024 + полный .iconset → AppIcon.icns)
// по гайдлайнам Apple HIG / macOS Liquid Glass:
// - Холст 1024×1024, внутренний squircle 824×824 с непрерывной кривизной (Apple superellipse)
// - Мягкая внешняя тень Dock (blur 28, dy -14)
// - Деликатный верхний стеклянный блик, лёгкий диагональный перелив и тонкий стеклянный rim-highlight
// - Экспорт всех 10 размеров @1x/@2x в AppIcon.icns через iconutil

let args = CommandLine.arguments
guard args.count >= 4 else {
    fputs("Usage: generate_icon.swift <source_image> <output_icns> <output_preview_png>\n", stderr)
    exit(1)
}

let sourcePath = args[1]
let outputIcnsPath = args[2]
let outputPreviewPath = args[3]

guard let srcImage = NSImage(contentsOfFile: sourcePath),
      let srcCG = srcImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source image at \(sourcePath)\n", stderr)
    exit(1)
}

/// Строит 100% нативный Apple macOS continuous squircle (`RoundedRectangle(..., style: .continuous)` с r = 22.37%):
/// идеально плоские стороны + непрерывная G²-кривизна углов, как у системных иконок macOS.
func makeAppleSquirclePath(in rect: CGRect) -> CGPath {
    let radius = rect.width * 0.2237
    return RoundedRectangle(cornerRadius: radius, style: .continuous)
        .path(in: rect)
        .cgPath
}

func renderMasterIcon(size: Int = 1024) -> CGImage {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)

    // Apple HIG macOS Icon Grid: 824×824 внутри 1024×1024 (отступ 100px = 9.7656%)
    let inset = s * (100.0 / 1024.0)
    let iconRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
    let squircle = makeAppleSquirclePath(in: iconRect)

    // 1. Внешняя мягкая тень macOS Dock (визуально вниз на 14px при 1024)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * (14.0 / 1024.0)),
        blur: s * (28.0 / 1024.0),
        color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.44])!
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.09, 0.10, 0.12, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Вторичная контактная тень прямо под нижней кромкой для чёткой посадки
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * (3.0 / 1024.0)),
        blur: s * (8.0 / 1024.0),
        color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.35])!
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.09, 0.10, 0.12, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // 3. Основное содержимое, обрезанное по squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Рисуем исходную иконку с небольшим запасом по краям (1.03×), чтобы гарантировать отсутствие микро-рамок
    let bleed = iconRect.width * 0.015
    let drawRect = iconRect.insetBy(dx: -bleed, dy: -bleed)
    ctx.draw(srcCG, in: drawRect)

    // 4. Лёгкая глубина по вертикали (внизу чуть глубже, сверху чуть светлее — эффект физического корпуса)
    let depthColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.07])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.00])!,
        CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.00])!,
        CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.20])!
    ] as CFArray
    let depthLocs: [CGFloat] = [0.0, 0.32, 0.72, 1.0]
    if let depthGrad = CGGradient(colorsSpace: colorSpace, colors: depthColors, locations: depthLocs) {
        ctx.drawLinearGradient(
            depthGrad,
            start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
            end: CGPoint(x: iconRect.midX, y: iconRect.minY),
            options: []
        )
    }

    // 5. Верхний стеклянный блик Liquid Glass (мягкая дуга света в верхней части)
    ctx.saveGState()
    let sheenCenter = CGPoint(x: iconRect.midX - iconRect.width * 0.06, y: iconRect.maxY + iconRect.height * 0.14)
    let sheenColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.22])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.07])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.00])!
    ] as CFArray
    let sheenLocs: [CGFloat] = [0.0, 0.45, 1.0]
    if let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: sheenLocs) {
        ctx.drawRadialGradient(
            sheenGrad,
            startCenter: sheenCenter,
            startRadius: 0,
            endCenter: sheenCenter,
            endRadius: iconRect.width * 0.78,
            options: []
        )
    }
    ctx.restoreGState()

    // 6. Тонкий верхне-левый диагональный стеклянный отблеск (еле заметный, премиальный)
    ctx.saveGState()
    let diagColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.09])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.00])!
    ] as CFArray
    if let diagGrad = CGGradient(colorsSpace: colorSpace, colors: diagColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            diagGrad,
            start: CGPoint(x: iconRect.minX, y: iconRect.maxY),
            end: CGPoint(x: iconRect.minX + iconRect.width * 0.55, y: iconRect.maxY - iconRect.height * 0.55),
            options: []
        )
    }
    ctx.restoreGState()

    // 7. Внутренняя стеклянная окантовка (specular rim highlight по контуру squircle)
    ctx.saveGState()
    let rimInset = s * (1.8 / 1024.0)
    let rimPath = makeAppleSquirclePath(in: iconRect.insetBy(dx: rimInset, dy: rimInset))
    ctx.addPath(rimPath)
    ctx.setLineWidth(s * (3.6 / 1024.0))
    ctx.replacePathWithStrokedPath()
    ctx.clip()

    let rimColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.36])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.14])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.05])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.12])!
    ] as CFArray
    let rimLocs: [CGFloat] = [0.0, 0.28, 0.72, 1.0]
    if let rimGrad = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: rimLocs) {
        ctx.drawLinearGradient(
            rimGrad,
            start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
            end: CGPoint(x: iconRect.midX, y: iconRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.restoreGState() // конец clip по squircle

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, size: Int, to url: URL) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    guard let resized = ctx.makeImage() else {
        throw NSError(domain: "IconGen", code: 1)
    }
    let rep = NSBitmapImageRep(cgImage: resized)
    rep.size = NSSize(width: size, height: size)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2)
    }
    try data.write(to: url, options: .atomic)
}

let master = renderMasterIcon(size: 1024)
try savePNG(master, size: 1024, to: URL(fileURLWithPath: outputPreviewPath))

let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("RezkaGlassIcon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    try savePNG(master, size: px, to: iconsetURL.appendingPathComponent(name))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outputIcnsPath]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}
print("✔ Generated \(outputIcnsPath) and \(outputPreviewPath)")
