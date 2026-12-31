#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Usage: swift generate_dmg_bg.swift <output_png_path> [version]
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_dmg_bg.swift <output_png_path> [version]\n", stderr)
    exit(1)
}

let outputPath = args[1]
let version = args.count >= 3 ? args[2] : "1.0.0"

let ptWidth: CGFloat = 660
let ptHeight: CGFloat = 420
let scale: CGFloat = 2
let pxWidth = Int(ptWidth * scale)
let pxHeight = Int(ptHeight * scale)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pxWidth,
    pixelsHigh: pxHeight,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}

// 144 DPI (660×420 pt backed by 1320×840 px) so Finder renders crisp @2x Retina
rep.size = NSSize(width: ptWidth, height: ptHeight)

NSGraphicsContext.saveGraphicsState()
guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("Failed to create graphics context\n", stderr)
    exit(1)
}
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.setShouldSmoothFonts(true)

// Note: NSGraphicsContext uses bottom-left origin (y = 0 at bottom, y = ptHeight at top).
func yFromTop(_ topY: CGFloat, height: CGFloat = 0) -> CGFloat {
    ptHeight - topY - height
}

let colorSpace = CGColorSpaceCreateDeviceRGB()

// 1. Clean bright Liquid Glass background gradient (looks native & crisp in macOS Finder)
let bgColors = [
    CGColor(colorSpace: colorSpace, components: [0.975, 0.980, 0.992, 1.0])!,
    CGColor(colorSpace: colorSpace, components: [0.935, 0.946, 0.972, 1.0])!
] as CFArray
if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 0, y: ptHeight),
        end: CGPoint(x: ptWidth, y: 0),
        options: []
    )
}

// 2. Subtle ambient color glows (warm amber left, cool sky-blue right)
func drawRadialGlow(center: CGPoint, radius: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat, alpha: CGFloat) {
    let colors = [
        CGColor(colorSpace: colorSpace, components: [r, g, b, alpha])!,
        CGColor(colorSpace: colorSpace, components: [r, g, b, 0.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            grad,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: [.drawsAfterEndLocation]
        )
    }
}

drawRadialGlow(center: CGPoint(x: 185, y: yFromTop(215)), radius: 220, r: 1.00, g: 0.48, b: 0.12, alpha: 0.14)
drawRadialGlow(center: CGPoint(x: 475, y: yFromTop(215)), radius: 220, r: 0.22, g: 0.56, b: 1.00, alpha: 0.12)
drawRadialGlow(center: CGPoint(x: 330, y: yFromTop(70)), radius: 190, r: 1.00, g: 0.65, b: 0.20, alpha: 0.08)

// 3. Frosted glass drop cards behind left (RezkaGlass.app) and right (Applications) icons
func drawGlassCard(centerX: CGFloat, topY: CGFloat, width: CGFloat, height: CGFloat, dashed: Bool) {
    let rect = CGRect(x: centerX - width / 2, y: yFromTop(topY, height: height), width: width, height: height)
    let path = CGPath(roundedRect: rect, cornerWidth: 28, cornerHeight: 28, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 20, color: CGColor(colorSpace: colorSpace, components: [0.10, 0.14, 0.25, 0.08])!)
    ctx.addPath(path)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, dashed ? 0.58 : 0.78])!)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    if dashed {
        ctx.setLineDash(phase: 0, lengths: [7, 5])
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.22, 0.52, 0.96, 0.42])!)
        ctx.setLineWidth(1.6)
    } else {
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.95])!)
        ctx.setLineWidth(1.2)
    }
    ctx.strokePath()
    ctx.restoreGState()
}

// Cards centered at x=185 and x=475, enclosing both the 128pt icon and its label cleanly
drawGlassCard(centerX: 185, topY: 132, width: 176, height: 196, dashed: false)
drawGlassCard(centerX: 475, topY: 132, width: 176, height: 196, dashed: true)

// 4. Sleek modern gradient arrow in the center (x: 292 -> 368, y: 215 from top)
do {
    let arrowCenterY = yFromTop(215)
    let arrowPillRect = CGRect(x: 290, y: arrowCenterY - 24, width: 80, height: 48)
    let pillPath = CGPath(roundedRect: arrowPillRect, cornerWidth: 24, cornerHeight: 24, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: CGColor(colorSpace: colorSpace, components: [1.0, 0.45, 0.10, 0.22])!)
    ctx.addPath(pillPath)
    ctx.clip()
    let pillGradColors = [
        CGColor(colorSpace: colorSpace, components: [1.00, 0.42, 0.12, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [1.00, 0.66, 0.16, 1.0])!
    ] as CFArray
    if let pillGrad = CGGradient(colorsSpace: colorSpace, colors: pillGradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            pillGrad,
            start: CGPoint(x: arrowPillRect.minX, y: arrowPillRect.midY),
            end: CGPoint(x: arrowPillRect.maxX, y: arrowPillRect.midY),
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp white arrow inside the orange pill
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.96])!)
    ctx.setLineWidth(3.2)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: 314, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: 344, y: arrowCenterY))
    ctx.move(to: CGPoint(x: 334, y: arrowCenterY + 10))
    ctx.addLine(to: CGPoint(x: 345, y: arrowCenterY))
    ctx.addLine(to: CGPoint(x: 334, y: arrowCenterY - 10))
    ctx.strokePath()
    ctx.restoreGState()
}

// 5. Typography: Title + Version badge + Russian drag instruction + Footer
let titleText = "RezkaGlass"
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 27, weight: .bold),
    .foregroundColor: NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.16, alpha: 1.0)
]
let titleStr = NSAttributedString(string: titleText, attributes: titleAttrs)
let titleSize = titleStr.size()

let badgeText = "v\(version)"
let badgeAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
    .foregroundColor: NSColor(calibratedRed: 0.86, green: 0.35, blue: 0.06, alpha: 1.0)
]
let badgeStr = NSAttributedString(string: badgeText, attributes: badgeAttrs)
let badgeTextSize = badgeStr.size()
let badgePadX: CGFloat = 9
let badgeWidth = badgeTextSize.width + badgePadX * 2
let badgeHeight: CGFloat = 22

let headerTotalWidth = titleSize.width + 10 + badgeWidth
let headerStartX = (ptWidth - headerTotalWidth) / 2
let titleY = yFromTop(40, height: titleSize.height)
titleStr.draw(at: NSPoint(x: headerStartX, y: titleY))

let badgeRect = CGRect(
    x: headerStartX + titleSize.width + 10,
    y: titleY + (titleSize.height - badgeHeight) / 2 - 1,
    width: badgeWidth,
    height: badgeHeight
)
let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeHeight / 2, cornerHeight: badgeHeight / 2, transform: nil)
ctx.saveGState()
ctx.addPath(badgePath)
ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.48, 0.12, 0.14])!)
ctx.fillPath()
ctx.addPath(badgePath)
ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.48, 0.12, 0.30])!)
ctx.setLineWidth(1)
ctx.strokePath()
ctx.restoreGState()
badgeStr.draw(at: NSPoint(x: badgeRect.minX + badgePadX, y: badgeRect.minY + (badgeHeight - badgeTextSize.height) / 2))

// Subtitle
let subtitleText = "Перетащите RezkaGlass в папку «Программы» для установки"
let subtitleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 14, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.28, green: 0.32, blue: 0.40, alpha: 1.0)
]
let subtitleStr = NSAttributedString(string: subtitleText, attributes: subtitleAttrs)
let subtitleSize = subtitleStr.size()
subtitleStr.draw(at: NSPoint(x: (ptWidth - subtitleSize.width) / 2, y: yFromTop(82, height: subtitleSize.height)))

// Footer
let footerText = "Нативный клиент HDRezka · Apple Silicon · libmpv + Neural Engine 2×"
let footerAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
    .foregroundColor: NSColor(calibratedRed: 0.44, green: 0.48, blue: 0.56, alpha: 0.85)
]
let footerStr = NSAttributedString(string: footerText, attributes: footerAttrs)
let footerSize = footerStr.size()
footerStr.draw(at: NSPoint(x: (ptWidth - footerSize.width) / 2, y: yFromTop(374, height: footerSize.height)))

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

do {
    try pngData.write(to: URL(fileURLWithPath: outputPath))
    print("✔ Generated DMG background: \(outputPath) (\(pxWidth)x\(pxHeight) @2x)")
} catch {
    fputs("Failed to write PNG: \(error)\n", stderr)
    exit(1)
}
