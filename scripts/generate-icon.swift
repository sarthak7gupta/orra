#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a crisp 1024x1024 Apple-native macOS squircle icon for Orra:
// Deep obsidian satin-glass squircle, subtle inner rim highlight, luminous coral-pink -> warm amber
// acoustic aura ring, and 5 symmetrically balanced vertical waveform bars.

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Packaging/AppIcon-1024.png"

let canvasSize = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

guard let ctx = CGContext(
    data: nil,
    width: canvasSize,
    height: canvasSize,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

let size = CGFloat(canvasSize)
// Standard macOS Big Sur / Sonoma / Sequoia icon grid: 824x824 centered squircle inside 1024x1024 canvas
let inset: CGFloat = 100
let iconRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let cornerRadius: CGFloat = iconRect.width * 0.2237

func makeSquirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).cgPath
}

let squircle = makeSquirclePath(in: iconRect, radius: cornerRadius)

// 1. Soft drop shadow underneath the squircle (standard macOS icon elevation)
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -18),
    blur: 36,
    color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.42])!
)
ctx.addPath(squircle)
ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.06, 0.065, 0.085, 1.0])!)
ctx.fillPath()
ctx.restoreGState()

// 2. Clip to squircle for all interior layers
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()

// 2a. Deep obsidian-to-midnight satin gradient background
let bgColors = [
    CGColor(colorSpace: colorSpace, components: [0.115, 0.120, 0.155, 1.0])!, // top subtle slate sheen
    CGColor(colorSpace: colorSpace, components: [0.062, 0.066, 0.088, 1.0])!, // mid obsidian
    CGColor(colorSpace: colorSpace, components: [0.042, 0.044, 0.060, 1.0])!  // bottom deep charcoal
] as CFArray
if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: size / 2, y: iconRect.maxY),
        end: CGPoint(x: size / 2, y: iconRect.minY),
        options: []
    )
}

// 2b. Subtle ambient warm coral-amber radial bloom behind the waveform
let center = CGPoint(x: size / 2, y: size / 2)
let bloomColors = [
    CGColor(colorSpace: colorSpace, components: [1.0, 0.30, 0.48, 0.30])!,
    CGColor(colorSpace: colorSpace, components: [1.0, 0.58, 0.34, 0.12])!,
    CGColor(colorSpace: colorSpace, components: [1.0, 0.30, 0.48, 0.0])!
] as CFArray
if let bloomGradient = CGGradient(colorsSpace: colorSpace, colors: bloomColors, locations: [0.0, 0.48, 1.0]) {
    ctx.drawRadialGradient(
        bloomGradient,
        startCenter: center,
        startRadius: 20,
        endCenter: center,
        endRadius: 340,
        options: []
    )
}

// 2c. Delicate concentric acoustic halo rings (the "Orra" aura)
let outerHaloRect = CGRect(x: center.x - 268, y: center.y - 268, width: 536, height: 536)
ctx.saveGState()
ctx.addEllipse(in: outerHaloRect)
ctx.setLineWidth(5.5)
ctx.replacePathWithStrokedPath()
ctx.clip()
let haloColors = [
    CGColor(colorSpace: colorSpace, components: [1.0, 0.32, 0.50, 0.55])!,
    CGColor(colorSpace: colorSpace, components: [1.0, 0.62, 0.36, 0.45])!,
    CGColor(colorSpace: colorSpace, components: [1.0, 0.36, 0.54, 0.18])!
] as CFArray
if let haloGrad = CGGradient(colorsSpace: colorSpace, colors: haloColors, locations: [0.0, 0.5, 1.0]) {
    ctx.drawLinearGradient(
        haloGrad,
        start: CGPoint(x: outerHaloRect.minX, y: outerHaloRect.maxY),
        end: CGPoint(x: outerHaloRect.maxX, y: outerHaloRect.minY),
        options: []
    )
}
ctx.restoreGState()

// Subtle secondary inner ring
let innerHaloRect = CGRect(x: center.x - 224, y: center.y - 224, width: 448, height: 448)
ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.72, 0.62, 0.14])!)
ctx.setLineWidth(2.5)
ctx.strokeEllipse(in: innerHaloRect)

// 2d. 5 symmetrical acoustic waveform pill bars with luminous coral-pink -> warm amber gradient
let barWidth: CGFloat = 46
let barGap: CGFloat = 34
let barHeights: [CGFloat] = [132, 248, 344, 248, 132]
let totalWidth = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * barGap
let startX = center.x - totalWidth / 2

// Soft glow behind bars
ctx.saveGState()
ctx.setShadow(
    offset: .zero,
    blur: 28,
    color: CGColor(colorSpace: colorSpace, components: [1.0, 0.33, 0.49, 0.65])!
)
for (idx, h) in barHeights.enumerated() {
    let x = startX + CGFloat(idx) * (barWidth + barGap)
    let rect = CGRect(x: x, y: center.y - h / 2, width: barWidth, height: h)
    let pillPath = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).cgPath
    ctx.addPath(pillPath)
}
ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 0.35, 0.50, 0.9])!)
ctx.fillPath()
ctx.restoreGState()

// Crisp gradient fill on bars
ctx.saveGState()
for (idx, h) in barHeights.enumerated() {
    let x = startX + CGFloat(idx) * (barWidth + barGap)
    let rect = CGRect(x: x, y: center.y - h / 2, width: barWidth, height: h)
    let pillPath = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).cgPath
    ctx.addPath(pillPath)
}
ctx.clip()

let barColors = [
    CGColor(colorSpace: colorSpace, components: [1.0, 0.70, 0.46, 1.0])!, // warm luminous amber-peach top
    CGColor(colorSpace: colorSpace, components: [1.0, 0.34, 0.50, 1.0])!, // vibrant coral-pink mid
    CGColor(colorSpace: colorSpace, components: [0.92, 0.22, 0.48, 1.0])! // rich rose-magenta bottom
] as CFArray
if let barGrad = CGGradient(colorsSpace: colorSpace, colors: barColors, locations: [0.0, 0.52, 1.0]) {
    ctx.drawLinearGradient(
        barGrad,
        start: CGPoint(x: center.x - 160, y: center.y + 180),
        end: CGPoint(x: center.x + 160, y: center.y - 180),
        options: []
    )
}
ctx.restoreGState()

// 2e. Subtle top glass specular rim highlight inside the squircle
ctx.saveGState()
let rimRect = iconRect.insetBy(dx: 1.5, dy: 1.5)
let rimPath = makeSquirclePath(in: rimRect, radius: cornerRadius - 1.5)
ctx.addPath(rimPath)
ctx.setLineWidth(3.0)
ctx.replacePathWithStrokedPath()
ctx.clip()
let rimColors = [
    CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.24])!,
    CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.05])!,
    CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.10])!
] as CFArray
if let rimGrad = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: [0.0, 0.5, 1.0]) {
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: size / 2, y: iconRect.maxY),
        end: CGPoint(x: size / 2, y: iconRect.minY),
        options: []
    )
}
ctx.restoreGState()

ctx.restoreGState() // end squircle clip

guard let cgImage = ctx.makeImage() else {
    fputs("Failed to render CGImage\n", stderr)
    exit(1)
}

let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

let outURL = URL(fileURLWithPath: outputPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try pngData.write(to: outURL)
print("Generated \(outURL.path)")
