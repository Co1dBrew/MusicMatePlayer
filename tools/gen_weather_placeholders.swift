#!/usr/bin/env swift
//
// gen_weather_placeholders.swift — 生成 1.4 天气联动用的占位天气插图（PRD FR-WX-03、9A.2）
//
// 用途
//   首页天气卡片、“天气与音乐”页顶部和主屏幕小组件都按名字取天气插图（如 weather-clear-day）。
//   设计稿到之前先用本脚本生成的占位图：渐变天空 + SF Symbol 主体 + 少量情境点缀，全部由代码画出，
//   不含文字、数字或照片；随机点缀用固定种子，可重复生成。
//
// 用法
//   swift tools/gen_weather_placeholders.swift [--out <Assets.xcassets 路径>] [--contact-sheet <png>] [--force]
//     --out            asset catalog 路径，默认是本仓库的 MusicMate/Resources/Assets.xcassets，图写到它下面的 Weather/
//     --contact-sheet  另存一张审稿总览图（缩略图 + 文件名 + 大小；粉色虚线是左下叠字区和小组件的居中 1:1 裁切）
//     --force          连不是本脚本生成的图（设计稿）也覆盖
//
// 设计稿到了以后
//   把同名图片放进 Weather/<名字>.imageset/ 替换占位图（或整个 imageset 同名替换）即可，不用改代码 ——
//   代码只按名字取图，Weather 文件夹不带 namespace。
//   本脚本写出的 PNG 带 Software 标记；再次运行时，imageset 里只要有不带标记的图（即设计稿）就整组跳过，
//   设计稿不会被占位图盖掉。
//   这里故意只生成 9A.2 的最低 13 张：10 个情境的白天版 + 晴 / 少云的夜间版 + weather-unavailable。
//   其余 8 个夜间版（weather-<情境>-night）不生成：App 缺夜间版时用白天版（验收 E2E-25 靠这一点），
//   设计稿可以直接补进来。
//
// 画面规格（9A.2）
//   2400×1200（2:1）、sRGB、不透明 PNG、每张 ≤400 KB、图里没有文字和数字。
//   主体放右上方：避开左下 45% 宽 × 50% 高的叠字区（那里只有平滑渐变），落在左右各 12%、上下各 17% 的
//   安全区内，也落在小组件的居中 1:1 裁切里。13 张同一画法、同一光源 —— 左上来光：天空左上亮、左上角有柔光，
//   主体左上提亮、右下压暗，投影落向右下。
//   为了压到 400 KB 以内：先画在 16 位画布上再取整到 8 位（避开 Core Graphics 的渐变抖动噪点），
//   PNG 由脚本自己编码（逐行自适应滤波 + zlib 9 级；ImageIO 写同一张图要大一倍）。整套大约跑 1 分多钟。
//

import Accelerate
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

// MARK: - 规格

let canvasWidth = 2400
let canvasHeight = 1200
let W = CGFloat(canvasWidth)
let H = CGFloat(canvasHeight)
let sizeBudget = 400_000  // 字节；9A.2：每张不超过 400 KB
let generatorMark = "MusicMate tools/gen_weather_placeholders.swift"
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

// Core Graphics 坐标：原点在左下，y 向上。
let overlayZone = CGRect(x: 0, y: 0, width: W * 0.45, height: H * 0.5)  // 左下叠字区，只放平滑渐变
let subjectCenter = CGPoint(x: 1440, y: 690)
// 主体最大外框：x 1090…1790（在居中 1:1 裁切 600…1800 内、叠字区右边），自上而下 230…790（3:1 裁切后仍完整）。
let subjectBox = CGSize(width: 700, height: 560)

enum Accent { case sunRings, smallClouds, overcast, fog, drizzle, rain, storm, snow, sleet, wind, stars, nightClouds }

struct Scene {
    let name: String
    let symbol: String
    let palette: [UInt32]  // SF Symbol 各层颜色（palette 渲染：主层、次层、第三层）
    let skyLight: UInt32   // 天空左上（亮）
    let skyDark: UInt32    // 天空右下（暗）
    let halo: UInt32       // 主体背后的光晕
    let haloAlpha: CGFloat
    let night: Bool
    let accents: [Accent]
    var weight: NSFont.Weight = .regular
}

let scenes: [Scene] = [
    Scene(name: "weather-clear-day", symbol: "sun.max.fill", palette: [0xFFFCEE],
          skyLight: 0xFFE9A8, skyDark: 0xF5A03E, halo: 0xFFF4D2, haloAlpha: 0.5, night: false, accents: [.sunRings]),
    Scene(name: "weather-partly-cloudy-day", symbol: "cloud.sun.fill", palette: [0xFFFFFF, 0xFFC83D],
          skyLight: 0xBDE4FF, skyDark: 0x4B95E0, halo: 0xFFE9A8, haloAlpha: 0.45, night: false, accents: [.smallClouds]),
    Scene(name: "weather-cloudy-day", symbol: "cloud.fill", palette: [0xF7F9FB],
          skyLight: 0xDDE3EA, skyDark: 0x8794A5, halo: 0xFFFFFF, haloAlpha: 0.35, night: false, accents: [.overcast]),
    Scene(name: "weather-fog-day", symbol: "cloud.fog.fill", palette: [0xFFFFFF, 0xFFFFFF],
          skyLight: 0xF0F1F3, skyDark: 0xA9B1BB, halo: 0xFFFFFF, haloAlpha: 0.4, night: false, accents: [.fog]),
    Scene(name: "weather-light-rain-day", symbol: "cloud.drizzle.fill", palette: [0xFFFFFF, 0xD6E9FB],
          skyLight: 0xB6CDE6, skyDark: 0x5A7DAA, halo: 0xFFFFFF, haloAlpha: 0.28, night: false, accents: [.drizzle]),
    Scene(name: "weather-heavy-rain-day", symbol: "cloud.heavyrain.fill", palette: [0xE9EFF8, 0x9CC2F0],
          skyLight: 0x7896C2, skyDark: 0x1E3156, halo: 0xCADCF5, haloAlpha: 0.2, night: false, accents: [.rain]),
    // cloud.bolt.rain.fill 的雨滴和闪电在 palette 里是同一层级（雨会被涂成黄色），所以用 cloud.bolt.fill，雨靠背景雨丝。
    Scene(name: "weather-thunderstorm-day", symbol: "cloud.bolt.fill", palette: [0xE6E0F4, 0xFFD54A],
          skyLight: 0x8565BC, skyDark: 0x1F163C, halo: 0xD9CCFF, haloAlpha: 0.2, night: false, accents: [.storm]),
    Scene(name: "weather-snow-day", symbol: "cloud.snow.fill", palette: [0xFFFFFF, 0xFFFFFF],
          skyLight: 0xE8F3FE, skyDark: 0x8AACD8, halo: 0xFFFFFF, haloAlpha: 0.45, night: false, accents: [.snow]),
    Scene(name: "weather-sleet-day", symbol: "cloud.sleet.fill", palette: [0xF4F7FA, 0xCFE3F5],
          skyLight: 0xC6D3DF, skyDark: 0x5A768E, halo: 0xFFFFFF, haloAlpha: 0.28, night: false, accents: [.sleet]),
    Scene(name: "weather-windy-day", symbol: "wind", palette: [0xFFFFFF],
          skyLight: 0xBFF0E3, skyDark: 0x2E9487, halo: 0xFFFFFF, haloAlpha: 0.3, night: false, accents: [.wind],
          weight: .semibold),
    Scene(name: "weather-clear-night", symbol: "moon.stars.fill", palette: [0xFFE6A0, 0xFFF3CC],
          skyLight: 0x2F3E7A, skyDark: 0x0A0F2B, halo: 0xFFE6A0, haloAlpha: 0.16, night: true, accents: [.stars]),
    Scene(name: "weather-partly-cloudy-night", symbol: "cloud.moon.fill", palette: [0xC9D1EA, 0xFFE29A],
          skyLight: 0x384479, skyDark: 0x10142E, halo: 0xFFE29A, haloAlpha: 0.12, night: true,
          accents: [.stars, .nightClouds]),
    Scene(name: "weather-unavailable", symbol: "cloud", palette: [0xFFFFFF],
          skyLight: 0xDEDFE2, skyDark: 0x989CA3, halo: 0xFFFFFF, haloAlpha: 0.3, night: false, accents: [],
          weight: .light),
]

// MARK: - 小工具

struct ToolError: Error, CustomStringConvertible { let description: String }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("错误：" + message + "\n").utf8))
    exit(1)
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func nsColor(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// 每个通道乘以 k（压暗用）。
func scaled(_ hex: UInt32, _ k: CGFloat) -> UInt32 {
    func channel(_ shift: UInt32) -> UInt32 { UInt32(min(255, (CGFloat((hex >> shift) & 0xFF) * k).rounded())) }
    return (channel(16) << 16) | (channel(8) << 8) | channel(0)
}

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func seed(for name: String) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
    return hash
}

func fileSize(_ url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.size] as? NSNumber)?.intValue ?? 0
}

func kilobytes(_ bytes: Int) -> Int { Int((Double(bytes) / 1024).rounded()) }

// MARK: - 画法

func fillGradient(_ ctx: CGContext, _ colors: [CGColor], _ locations: [CGFloat], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: locations)!
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// 柔光：径向渐变，stretchX > 1 时是横向拉长的椭圆（雾带）。flat 让中心更平、边缘更快消失。
func glow(_ ctx: CGContext, at center: CGPoint, radius: CGFloat, _ hex: UInt32, _ alpha: CGFloat,
          stretchX: CGFloat = 1, flat: Bool = false) {
    let colors = [color(hex, alpha), color(hex, alpha * (flat ? 0.75 : 0.4)), color(hex, 0)]
    let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: [0, flat ? 0.55 : 0.4, 1])!
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: stretchX, y: 1)
    ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
    ctx.restoreGState()
}

func disc(_ ctx: CGContext, at c: CGPoint, radius r: CGFloat, _ hex: UInt32, _ alpha: CGFloat) {
    ctx.setFillColor(color(hex, alpha))
    ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
}

func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, palette: [UInt32]) -> NSImage {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
        fail("系统里找不到 SF Symbol “\(name)”")
    }
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        .applying(NSImage.SymbolConfiguration(paletteColors: palette.map(nsColor)))
    guard let image = base.withSymbolConfiguration(config) else { fail("SF Symbol “\(name)” 无法套用配置") }
    return image
}

func fitted(_ size: CGSize, center: CGPoint, box: CGSize) -> CGRect {
    let k = min(box.width / size.width, box.height / size.height)
    return CGRect(x: center.x - size.width * k / 2, y: center.y - size.height * k / 2,
                  width: size.width * k, height: size.height * k)
}

/// 画一个符号：左上提亮、右下压暗（同一光源），投影落向右下。
func drawSymbol(_ ctx: CGContext, _ image: NSImage, in rect: CGRect, shadow: CGColor?,
                shadowScale: CGFloat = 1, alpha: CGFloat = 1) {
    ctx.saveGState()
    ctx.setAlpha(alpha)
    if let shadow {
        ctx.setShadow(offset: CGSize(width: 22 * shadowScale, height: -30 * shadowScale), blur: 64 * shadowScale,
                      color: shadow)
    }
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)  // 整个符号只投一次影
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    ctx.saveGState()
    ctx.setBlendMode(.sourceAtop)
    fillGradient(ctx, [color(0xFFFFFF, 0.3), color(0xFFFFFF, 0), color(0x000000, 0.14)], [0, 0.45, 1],
                 from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.maxX, y: rect.minY))
    ctx.restoreGState()
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

/// 地面两道很淡的缓坡，让画面有个落脚处。
func drawGround(_ ctx: CGContext, night: Bool) {
    let shade: CGFloat = night ? 0.18 : 0.06
    let back = CGMutablePath()
    back.move(to: .zero)
    back.addLine(to: CGPoint(x: 0, y: 230))
    back.addCurve(to: CGPoint(x: W, y: 300), control1: CGPoint(x: 760, y: 330), control2: CGPoint(x: 1500, y: 120))
    back.addLine(to: CGPoint(x: W, y: 0))
    back.closeSubpath()
    let front = CGMutablePath()
    front.move(to: .zero)
    front.addLine(to: CGPoint(x: 0, y: 110))
    front.addCurve(to: CGPoint(x: W, y: 150), control1: CGPoint(x: 900, y: 40), control2: CGPoint(x: 1700, y: 260))
    front.addLine(to: CGPoint(x: W, y: 0))
    front.closeSubpath()
    for path in [back, front] {
        ctx.addPath(path)
        ctx.setFillColor(color(0x000000, shade))
        ctx.fillPath()
    }
}

/// 随机点：避开叠字区（外扩 70 px）和 avoiding。
func randomPoint(_ rng: inout SplitMix64, y range: ClosedRange<CGFloat>, avoiding extra: CGRect = .null) -> CGPoint {
    let keepOut = overlayZone.insetBy(dx: -70, dy: -70)
    for _ in 0..<1000 {
        let p = CGPoint(x: CGFloat.random(in: 30...(W - 30), using: &rng), y: CGFloat.random(in: range, using: &rng))
        if !keepOut.contains(p) && !extra.contains(p) { return p }
    }
    return CGPoint(x: W - 120, y: H - 120)
}

/// 雨丝：斜着往左下落。
func drawStreaks(_ ctx: CGContext, _ rng: inout SplitMix64, count: Int, length: ClosedRange<CGFloat>,
                 width: CGFloat, alpha: ClosedRange<CGFloat>, _ hex: UInt32) {
    let dx: CGFloat = 0.27, dy: CGFloat = 1, norm = (dx * dx + dy * dy).squareRoot()
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineWidth(width)
    for _ in 0..<count {
        let p = randomPoint(&rng, y: 160...1150)
        let l = CGFloat.random(in: length, using: &rng)
        ctx.setStrokeColor(color(hex, CGFloat.random(in: alpha, using: &rng)))
        ctx.move(to: p)
        ctx.addLine(to: CGPoint(x: p.x - dx / norm * l, y: p.y - dy / norm * l))
        ctx.strokePath()
    }
    ctx.restoreGState()
}

func drawFlakes(_ ctx: CGContext, _ rng: inout SplitMix64, count: Int, radius: ClosedRange<CGFloat>,
                alpha: ClosedRange<CGFloat>, _ hex: UInt32) {
    for _ in 0..<count {
        let p = randomPoint(&rng, y: 160...1160)
        disc(ctx, at: p, radius: CGFloat.random(in: radius, using: &rng), hex, CGFloat.random(in: alpha, using: &rng))
    }
}

func sparklePath(center c: CGPoint, radius r: CGFloat) -> CGPath {
    let k = r * 0.16
    let path = CGMutablePath()
    path.move(to: CGPoint(x: c.x, y: c.y + r))
    path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + k, y: c.y + k))
    path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + k, y: c.y - k))
    path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - k, y: c.y - k))
    path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - k, y: c.y + k))
    path.closeSubpath()
    return path
}

func drawStars(_ ctx: CGContext, _ rng: inout SplitMix64, count: Int, sparkles: Int, avoiding subject: CGRect) {
    for _ in 0..<count {
        let p = randomPoint(&rng, y: 380...1170)
        disc(ctx, at: p, radius: CGFloat.random(in: 2.5...5.5, using: &rng), 0xFFF5D6,
             CGFloat.random(in: 0.3...0.9, using: &rng))
    }
    for _ in 0..<sparkles {
        let p = randomPoint(&rng, y: 720...1110, avoiding: subject.insetBy(dx: -60, dy: -60))
        let r = CGFloat.random(in: 16...28, using: &rng)
        glow(ctx, at: p, radius: r * 2.8, 0xFFF0C2, 0.22)
        ctx.addPath(sparklePath(center: p, radius: r))
        ctx.setFillColor(color(0xFFF7DE, 0.92))
        ctx.fillPath()
    }
}

func drawSmallClouds(_ ctx: CGContext, _ hex: UInt32, alpha: CGFloat, _ items: [(CGPoint, CGFloat)], shadow: CGColor?) {
    let cloud = symbolImage("cloud.fill", pointSize: 160, palette: [hex])
    for (center, width) in items {
        drawSymbol(ctx, cloud, in: fitted(cloud.size, center: center, box: CGSize(width: width, height: width)),
                   shadow: shadow, shadowScale: 0.4, alpha: alpha)
    }
}

func drawFogBands(_ ctx: CGContext, front: Bool) {
    // (中心, 半宽, 半高, 不透明度)
    let bands: [(CGPoint, CGFloat, CGFloat, CGFloat)] = front
        ? [(CGPoint(x: 1480, y: 520), 900, 46, 0.42)]
        : [(CGPoint(x: 1560, y: 1020), 1150, 64, 0.5), (CGPoint(x: 820, y: 800), 1000, 54, 0.34),
           (CGPoint(x: 1900, y: 640), 800, 56, 0.4), (CGPoint(x: 1250, y: 420), 1350, 60, 0.2)]
    for (center, halfWidth, halfHeight, alpha) in bands {
        glow(ctx, at: center, radius: halfHeight, 0xFFFFFF, alpha, stretchX: halfWidth / halfHeight, flat: true)
    }
}

func drawWind(_ ctx: CGContext, shadow: CGColor) {
    // (线宽, 不透明度, 三次贝塞尔 起点 / 控制点 1 / 控制点 2 / 终点)
    let strokes: [(CGFloat, CGFloat, [CGPoint])] = [
        (12, 0.3, [CGPoint(x: 1180, y: 1065), CGPoint(x: 1480, y: 1135), CGPoint(x: 1800, y: 995), CGPoint(x: 2250, y: 1055)]),
        (9, 0.24, [CGPoint(x: 1840, y: 820), CGPoint(x: 1990, y: 875), CGPoint(x: 2150, y: 760), CGPoint(x: 2320, y: 800)]),
        (11, 0.24, [CGPoint(x: 1230, y: 400), CGPoint(x: 1560, y: 320), CGPoint(x: 1900, y: 470), CGPoint(x: 2290, y: 380)]),
        (9, 0.18, [CGPoint(x: 230, y: 960), CGPoint(x: 480, y: 1030), CGPoint(x: 760, y: 900), CGPoint(x: 1020, y: 950)]),
    ]
    ctx.saveGState()
    ctx.setLineCap(.round)
    for (width, alpha, p) in strokes {
        ctx.setLineWidth(width)
        ctx.setStrokeColor(color(0xFFFFFF, alpha))
        ctx.move(to: p[0])
        ctx.addCurve(to: p[3], control1: p[1], control2: p[2])
        ctx.strokePath()
    }
    ctx.restoreGState()
    let leaf = symbolImage("leaf.fill", pointSize: 120, palette: [0xEFFFF8])
    let leaves: [(CGPoint, CGFloat, CGFloat)] = [
        (CGPoint(x: 2090, y: 610), 96, 0.6), (CGPoint(x: 1960, y: 1060), 72, -0.35), (CGPoint(x: 860, y: 1050), 62, 1.1),
    ]
    for (center, size, angle) in leaves {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)
        drawSymbol(ctx, leaf, in: fitted(leaf.size, center: .zero, box: CGSize(width: size, height: size)),
                   shadow: shadow, shadowScale: 0.35, alpha: 0.85)
        ctx.restoreGState()
    }
}

func drawAccents(_ ctx: CGContext, _ scene: Scene, _ rng: inout SplitMix64, subjectRect: CGRect) {
    let softShadow = color(scaled(scene.skyDark, 0.45), 0.25)
    for accent in scene.accents {
        switch accent {
        case .sunRings:
            for (radius, alpha) in [(CGFloat(530), CGFloat(0.06)), (410, 0.09), (300, 0.14)] {
                disc(ctx, at: subjectCenter, radius: radius, 0xFFFFFF, alpha)
            }
        case .smallClouds:
            drawSmallClouds(ctx, 0xFFFFFF, alpha: 0.6,
                            [(CGPoint(x: 2080, y: 1000), 300), (CGPoint(x: 2180, y: 480), 210), (CGPoint(x: 760, y: 1030), 230)],
                            shadow: softShadow)
        case .overcast:
            let cloud = symbolImage("cloud.fill", pointSize: 320, palette: [0xE9EDF1])
            let rect = fitted(cloud.size, center: CGPoint(x: subjectCenter.x + 310, y: subjectCenter.y + 120),
                              box: CGSize(width: 520, height: 380))
            drawSymbol(ctx, cloud, in: rect, shadow: softShadow, shadowScale: 0.6, alpha: 0.95)
            drawSmallClouds(ctx, 0xFFFFFF, alpha: 0.5, [(CGPoint(x: 2180, y: 470), 210), (CGPoint(x: 760, y: 1030), 230)],
                            shadow: softShadow)
        case .fog:
            drawFogBands(ctx, front: false)
        case .drizzle:
            drawStreaks(ctx, &rng, count: 40, length: 34...60, width: 6, alpha: 0.2...0.35, 0xFFFFFF)
        case .rain:
            drawStreaks(ctx, &rng, count: 90, length: 60...120, width: 6, alpha: 0.16...0.32, 0xDCEBFF)
        case .storm:
            glow(ctx, at: CGPoint(x: subjectCenter.x + 40, y: subjectCenter.y - 30), radius: 660, 0xFFE58A, 0.14)
            drawStreaks(ctx, &rng, count: 80, length: 60...120, width: 6, alpha: 0.14...0.28, 0xDCD0FF)
        case .snow:
            drawFlakes(ctx, &rng, count: 75, radius: 5...13, alpha: 0.5...0.9, 0xFFFFFF)
        case .sleet:
            drawFlakes(ctx, &rng, count: 36, radius: 5...10, alpha: 0.45...0.8, 0xFFFFFF)
            drawStreaks(ctx, &rng, count: 36, length: 40...70, width: 6, alpha: 0.2...0.32, 0xE6F1FB)
        case .wind:
            drawWind(ctx, shadow: softShadow)
        case .stars:
            let partly = scene.accents.contains(.nightClouds)
            drawStars(ctx, &rng, count: partly ? 55 : 90, sparkles: partly ? 3 : 5, avoiding: subjectRect)
        case .nightClouds:
            drawSmallClouds(ctx, 0x8E99C8, alpha: 0.4, [(CGPoint(x: 2090, y: 990), 300), (CGPoint(x: 780, y: 1040), 220)],
                            shadow: nil)
        }
    }
}

/// 8 位 RGBX 像素（每像素 4 字节，第 4 字节不用）。
struct Pixels {
    let width: Int
    let height: Int
    let rowBytes: Int
    let bytes: Data
}

/// 16 位画布 → 8 位像素：逐通道取整，不抖动。
func eightBitPixels(from ctx: CGContext) -> Pixels {
    guard let pixels = ctx.data else { fail("画布没有像素数据") }
    let width = ctx.width, height = ctx.height, rowBytes = width * 4
    var output = Data(count: rowBytes * height)
    let status: vImage_Error = output.withUnsafeMutableBytes { raw in
        // RGBX 每个通道都一样处理，所以把一行当成 width×4 个元素的单通道图来转。
        var source = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width * 4),
                                   rowBytes: ctx.bytesPerRow)
        var destination = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(height),
                                        width: vImagePixelCount(width * 4), rowBytes: rowBytes)
        return vImageConvert_16UToPlanar8(&source, &destination, vImage_Flags(kvImageNoFlags))
    }
    guard status == kvImageNoError else { fail("16 位转 8 位失败（\(status)）") }
    return Pixels(width: width, height: height, rowBytes: rowBytes, bytes: output)
}

func render(_ scene: Scene) -> Pixels {
    // 在 16 位画布上画：Core Graphics 画渐变会抖动，直接画在 8 位画布上是满屏噪点，PNG 有 2 MB 多；
    // 16 位画完再取整到 8 位，渐变干净，PNG 才压得到 400 KB 以内。
    guard let ctx = CGContext(data: nil, width: canvasWidth, height: canvasHeight, bitsPerComponent: 16, bytesPerRow: 0,
                              space: srgb,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) else {
        fail("无法创建画布")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    ctx.interpolationQuality = .high
    var rng = SplitMix64(state: seed(for: scene.name))

    // 1. 天空：左上亮 → 右下暗。2. 左上角光源的柔光。3. 地面缓坡。4. 主体背后的光晕。
    fillGradient(ctx, [color(scene.skyLight), color(scene.skyDark)], [0, 1], from: CGPoint(x: 0, y: H), to: CGPoint(x: W, y: 0))
    glow(ctx, at: CGPoint(x: -150, y: H + 150), radius: 1500, scene.night ? 0x9DB0FF : 0xFFFFFF, scene.night ? 0.16 : 0.4)
    drawGround(ctx, night: scene.night)
    glow(ctx, at: subjectCenter, radius: 640, scene.halo, scene.haloAlpha)

    // 5. 情境点缀（在主体后面），6. 主体
    let image = symbolImage(scene.symbol, pointSize: 420, weight: scene.weight, palette: scene.palette)
    let rect = fitted(image.size, center: subjectCenter, box: subjectBox)
    drawAccents(ctx, scene, &rng, subjectRect: rect)
    let shadow = scene.night ? color(0x000000, 0.45) : color(scaled(scene.skyDark, 0.45), 0.38)
    drawSymbol(ctx, image, in: rect, shadow: shadow)
    if scene.accents.contains(.fog) { drawFogBands(ctx, front: true) }

    return eightBitPixels(from: ctx)
}

// MARK: - PNG 编码
// ImageIO 写的 PNG 对平滑渐变压得不好（同一张图比“逐行自适应滤波 + zlib”大一倍，超出 400 KB），
// 所以占位图的 PNG 自己编码：8 位 RGB（无 alpha）、sRGB 块、tEXt Software 标记，
// 每行挑残差绝对值和最小的滤波器（libpng 的做法），再用 zlib 9 级压缩。

let crcTable: [UInt32] = (0..<256).map { (n: Int) -> UInt32 in
    var c = UInt32(n)
    for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    return c
}

func crc32(_ data: Data) -> UInt32 {
    data.withUnsafeBytes { buffer -> UInt32 in
        var c: UInt32 = 0xFFFF_FFFF
        for byte in buffer { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }
}

func pngChunk(_ type: String, _ payload: Data) -> Data {
    var body = Data(type.utf8)
    body.append(payload)
    var chunk = Data()
    chunk.appendBigEndian(UInt32(payload.count))
    chunk.append(body)
    chunk.appendBigEndian(crc32(body))
    return chunk
}

func encodePNG(_ pixels: Pixels, software: String) throws -> Data {
    let width = pixels.width, height = pixels.height, stride = width * 3
    let rawCount = (stride + 1) * height
    let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: rawCount)
    let previous = UnsafeMutablePointer<UInt8>.allocate(capacity: stride)
    let current = UnsafeMutablePointer<UInt8>.allocate(capacity: stride)
    let trials = UnsafeMutablePointer<UInt8>.allocate(capacity: stride * 5)
    defer { raw.deallocate(); previous.deallocate(); current.deallocate(); trials.deallocate() }
    previous.initialize(repeating: 0, count: stride)
    pixels.bytes.withUnsafeBytes { buffer in
        let base = buffer.bindMemory(to: UInt8.self).baseAddress!
        for y in 0..<height {
            let row = base + y * pixels.rowBytes
            for x in 0..<width {
                current[3 * x] = row[4 * x]
                current[3 * x + 1] = row[4 * x + 1]
                current[3 * x + 2] = row[4 * x + 2]
            }
            var bestFilter = 0, bestCost = Int.max
            for filter in 0..<5 {  // None、Sub、Up、Average、Paeth
                let out = trials + filter * stride
                var cost = 0
                for i in 0..<stride {
                    let a = i >= 3 ? Int(current[i - 3]) : 0
                    let b = Int(previous[i])
                    let c = i >= 3 ? Int(previous[i - 3]) : 0
                    let predicted: Int
                    switch filter {
                    case 1: predicted = a
                    case 2: predicted = b
                    case 3: predicted = (a + b) >> 1
                    case 4:
                        let p = a + b - c, pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                        predicted = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                    default: predicted = 0
                    }
                    let residual = UInt8(truncatingIfNeeded: Int(current[i]) - predicted)
                    out[i] = residual
                    cost += residual < 128 ? Int(residual) : 256 - Int(residual)
                }
                if cost < bestCost { bestCost = cost; bestFilter = filter }
            }
            let line = raw + y * (stride + 1)
            line[0] = UInt8(bestFilter)
            (line + 1).update(from: trials + bestFilter * stride, count: stride)
            previous.update(from: current, count: stride)
        }
    }
    // zlib 最高压缩级别（Compression 框架的 COMPRESSION_ZLIB 只相当于 5 级，这类图会大三成多）。
    var compressedLength = compressBound(uLong(rawCount))
    let compressed = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(compressedLength))
    defer { compressed.deallocate() }
    let status = compress2(compressed, &compressedLength, raw, uLong(rawCount), Z_BEST_COMPRESSION)
    guard status == Z_OK else { throw ToolError(description: "zlib 压缩失败（\(status)）") }
    let zlibStream = Data(bytes: compressed, count: Int(compressedLength))

    var header = Data()
    header.appendBigEndian(UInt32(width))
    header.appendBigEndian(UInt32(height))
    header.append(contentsOf: [8, 2, 0, 0, 0])  // 8 位、RGB（无 alpha）、deflate、标准滤波、不隔行
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    png.append(pngChunk("IHDR", header))
    png.append(pngChunk("sRGB", Data([0])))
    png.append(pngChunk("tEXt", Data("Software".utf8) + Data([0]) + Data(software.utf8)))
    png.append(pngChunk("IDAT", zlibStream))
    png.append(pngChunk("IEND", Data()))
    return png
}

/// PNG 里关键字为 keyword 的 tEXt 值。
func pngText(_ url: URL, keyword: String) -> String? {
    guard let data = try? Data(contentsOf: url), data.count > 8,
          data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
    var offset = 8
    while offset + 12 <= data.count {
        let length = data[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
        let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
        let start = offset + 8, end = start + length
        guard end + 4 <= data.count else { return nil }
        if type == "tEXt", let zero = data[start..<end].firstIndex(of: 0),
           String(decoding: data[start..<zero], as: UTF8.self) == keyword {
            return String(decoding: data[(zero + 1)..<end], as: UTF8.self)
        }
        offset = end + 4
    }
    return nil
}

// MARK: - 文件

let folderContents = """
    {
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """

func imagesetContents(_ filename: String) -> String {
    return """
        {
          "images" : [
            {
              "filename" : "\(filename)",
              "idiom" : "universal"
            }
          ],
          "info" : {
            "author" : "xcode",
            "version" : 1
          }
        }

        """
}

/// 审稿图用 ImageIO 写（不进 App，大小无所谓）。
func writePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw ToolError(description: "无法写入 \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw ToolError(description: "无法写入 \(url.path)") }
}

/// 是不是本脚本生成的占位图：PNG 的 tEXt Software 是生成标记。
/// 也认 XMP 里的 xmp:CreatorTool —— 图被 ImageIO 另存过时，Software 会被搬进 XMP。设计稿两处都没有这个标记。
func isPlaceholder(_ url: URL) -> Bool {
    guard url.pathExtension.lowercased() == "png" else { return false }
    if pngText(url, keyword: "Software") == generatorMark { return true }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
          let tool = CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:CreatorTool" as CFString) else { return false }
    return (tool as String) == generatorMark
}

func imageFiles(in folder: URL) -> [URL] {
    let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "pdf", "svg", "tif", "tiff", "webp"]
    let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    return items.filter { extensions.contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

/// 审稿图：每行 4 张缩略图，下面标文件名和大小；粉色虚线 = 左下叠字区、居中 1:1 裁切。
func makeContactSheet(_ items: [(name: String, file: URL, bytes: Int)], to url: URL) throws {
    let columns = 4, thumbW = 340, thumbH = 170, pad = 20, labelH = 30
    let rows = (items.count + columns - 1) / columns
    let width = pad + columns * (thumbW + pad)  // 1460
    let height = pad + rows * (thumbH + labelH + pad)
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw ToolError(description: "无法创建审稿图")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    defer { NSGraphicsContext.restoreGraphicsState() }
    ctx.setFillColor(color(0xF3F3F6))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.interpolationQuality = .high
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
    for (index, item) in items.enumerated() {
        let x = CGFloat(pad + (index % columns) * (thumbW + pad))
        let top = CGFloat(height - pad - (index / columns) * (thumbH + labelH + pad))
        let rect = CGRect(x: x, y: top - CGFloat(thumbH), width: CGFloat(thumbW), height: CGFloat(thumbH))
        if let source = CGImageSourceCreateWithURL(item.file as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            ctx.draw(image, in: rect)
        }
        ctx.saveGState()
        ctx.setStrokeColor(color(0xFF2D78, 0.8))
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(CGRect(x: rect.minX, y: rect.minY, width: rect.width * 0.45, height: rect.height * 0.5).insetBy(dx: 0.5, dy: 0.5))
        ctx.stroke(CGRect(x: rect.midX - rect.height / 2, y: rect.minY, width: rect.height, height: rect.height).insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()
        NSAttributedString(string: "\(item.name)  \(kilobytes(item.bytes)) KB",
                           attributes: [.font: font, .foregroundColor: NSColor(white: 0.18, alpha: 1)])
            .draw(at: CGPoint(x: rect.minX + 2, y: rect.minY - 21))
    }
    guard let image = ctx.makeImage() else { throw ToolError(description: "无法导出审稿图") }
    try writePNG(image, to: url)
}

// MARK: - 入口

let usage = "用法：swift tools/gen_weather_placeholders.swift [--out <Assets.xcassets 路径>] [--contact-sheet <png>] [--force]"
var outPath: String?
var sheetPath: String?
var force = false
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--out":
        guard !arguments.isEmpty else { fail("--out 后面要跟 Assets.xcassets 路径\n\(usage)") }
        outPath = arguments.removeFirst()
    case "--contact-sheet":
        guard !arguments.isEmpty else { fail("--contact-sheet 后面要跟 png 路径\n\(usage)") }
        sheetPath = arguments.removeFirst()
    case "--force":
        force = true
    case "-h", "--help":
        print(usage)
        exit(0)
    default:
        fail("不认识的参数 \(argument)\n\(usage)")
    }
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
func resolve(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: cwd).standardizedFileURL
}
let repoRoot = URL(fileURLWithPath: #filePath, relativeTo: cwd).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent()
let assetsURL = outPath.map(resolve) ?? repoRoot.appendingPathComponent("MusicMate/Resources/Assets.xcassets", isDirectory: true)
if outPath == nil && !FileManager.default.fileExists(atPath: assetsURL.path) {
    fail("找不到 \(assetsURL.path)，请用 --out 指定 Assets.xcassets 路径")
}

do {
    let fileManager = FileManager.default
    let weatherURL = assetsURL.appendingPathComponent("Weather", isDirectory: true)
    try fileManager.createDirectory(at: weatherURL, withIntermediateDirectories: true)
    let folderJSON = weatherURL.appendingPathComponent("Contents.json")
    if !fileManager.fileExists(atPath: folderJSON.path) {  // 文件夹不带 provides-namespace：代码直接按 weather-… 取图
        try folderContents.write(to: folderJSON, atomically: true, encoding: .utf8)
    }

    var results: [(name: String, file: URL, bytes: Int)] = []
    var overBudget: [String] = []
    print("写入 \(weatherURL.path)")
    for scene in scenes {
        let setURL = weatherURL.appendingPathComponent(scene.name + ".imageset", isDirectory: true)
        let existing = imageFiles(in: setURL)
        if !force, let designed = existing.first(where: { !isPlaceholder($0) }) {
            results.append((scene.name, designed, fileSize(designed)))
            print("  \(scene.name.padding(toLength: 30, withPad: " ", startingAt: 0)) 跳过：已有设计稿 \(designed.lastPathComponent)")
            continue
        }
        if fileManager.fileExists(atPath: setURL.path) { try fileManager.removeItem(at: setURL) }
        try fileManager.createDirectory(at: setURL, withIntermediateDirectories: true)
        let pngURL = setURL.appendingPathComponent(scene.name + ".png")
        try encodePNG(render(scene), software: generatorMark).write(to: pngURL)
        try imagesetContents(scene.name + ".png")
            .write(to: setURL.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        let bytes = fileSize(pngURL)
        if bytes > sizeBudget { overBudget.append(scene.name) }
        results.append((scene.name, pngURL, bytes))
        print("  \(scene.name.padding(toLength: 30, withPad: " ", startingAt: 0)) \(bytes) 字节（\(kilobytes(bytes)) KB）")
    }
    if let sheetPath {
        let sheetURL = resolve(sheetPath)
        try makeContactSheet(results, to: sheetURL)
        print("审稿图：\(sheetURL.path)")
    }
    if !overBudget.isEmpty { fail("超过 \(sizeBudget) 字节：\(overBudget.joined(separator: "、"))") }
} catch {
    fail("\(error)")
}
