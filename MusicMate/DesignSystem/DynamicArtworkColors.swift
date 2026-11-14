import CoreGraphics
import MusicKit
import MusicMateCore
import SwiftUI
import UIKit

/// 动态封面配色的 App 侧（主题 `dynamicArtworkColors`）：取封面主色，交给 Core `DynamicArtworkPalette` 派生颜色。
/// 只在正在播放页注入（`NowPlayingView`），其他页面仍用主题原色。
extension Theme {
    /// 主题开了 `dynamicArtworkColors` 且取得到封面主色时，派生 accent / progress 与轻微的背景色调
    /// （满足 v1 对比度规则，文字、danger、onAccent 等语义色不变）；否则原样返回。
    nonisolated func applyingArtworkColors(from artwork: ArtworkSource?) -> Theme {
        guard tokens.dynamicArtworkColors, let color = artwork?.dominantColor else { return self }
        let colors = DynamicArtworkPalette.colors(base: tokens.colors, artworkColor: color)
        guard colors != tokens.colors else { return self }
        var derived = tokens
        derived.colors = colors
        // motion 已经算进了 Reduce Motion；按现值传回去，派生主题的动效与原主题一致。
        return Theme(tokens: derived, packageDirectory: packageDirectory, reduceMotion: !motion.isEnabled)
    }
}

extension ArtworkSource {
    /// 封面主色：MusicKit 封面取 `backgroundColor`；占位图取渐变起点色；远程图片不取（nil，配色不变）。
    nonisolated var dominantColor: RGBAColor? {
        switch self {
        case .musicKit(let artwork): artwork.backgroundColor.flatMap(RGBAColor.init(cgColor:))
        case .placeholder(let seed): ArtworkPlaceholderPalette(seed: seed).dominantColor
        case .url: nil
        }
    }
}

extension ArtworkPlaceholderPalette {
    /// 占位封面的主色：渐变起点色（sRGB）。
    nonisolated var dominantColor: RGBAColor {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        UIColor(hue: start.hue, saturation: start.saturation, brightness: start.brightness, alpha: 1)
            .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return RGBAColor(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
    }
}

extension RGBAColor {
    /// 任意色彩空间的 `CGColor` → sRGB；转换失败为 nil。
    nonisolated init?(cgColor: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = cgColor.converted(to: space, intent: .defaultIntent, options: nil),
              let components = converted.components, components.count >= 4
        else { return nil }
        self.init(
            red: Double(components[0]),
            green: Double(components[1]),
            blue: Double(components[2]),
            alpha: Double(components[3])
        )
    }
}
