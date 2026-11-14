import MusicKit
import MusicMateCore
import SwiftUI

/// 封面（`ArtworkSource` 渲染）：MusicKit 封面用 `ArtworkImage`，远程地址用 `AsyncImage`，`.placeholder(seed:)`
/// 用由 seed 决定的渐变 + 音符（不用真实封面），nil 显示主题色占位。
/// 圆角取 `artworkRadius`，阴影取主题（小尺寸按比例减弱，160 pt 起为完整阴影）。
/// 没给 `accessibilityLabel` 时视为装饰图（所在行通常已有标题）；给了则作为一张带标签的图片。
struct ArtworkView: View {
    let source: ArtworkSource?
    let size: CGFloat
    var accessibilityLabel: Text?

    @Environment(\.theme) private var theme

    init(source: ArtworkSource?, size: CGFloat, accessibilityLabel: Text? = nil) {
        self.source = source
        self.size = size
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(theme.shape.artworkRadius, size / 2), style: .continuous)
        let shadowRadius = theme.shape.shadowRadius * min(1, size / 160)
        artwork
            .frame(width: size, height: size)
            .clipShape(shape)
            .background {
                shape
                    .fill(theme.colors.surfaceSecondary)
                    .shadow(color: theme.shadowColor, radius: shadowRadius, y: shadowRadius / 3)
            }
            .modifier(ArtworkAccessibility(label: accessibilityLabel))
    }

    @ViewBuilder
    private var artwork: some View {
        switch source {
        case .musicKit(let artwork):
            ArtworkImage(artwork, width: size, height: size)
        case .url(let url):
            AsyncImage(url: url, transaction: Transaction(animation: theme.motion.animation)) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    themedPlaceholder
                }
            }
        case .placeholder(let seed):
            ArtworkPlaceholderView(seed: seed, size: size)
        case nil:
            themedPlaceholder
        }
    }

    /// 没有封面（或远程图片加载中、失败）时的主题色占位。
    private var themedPlaceholder: some View {
        theme.colors.surfaceSecondary
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.36, weight: .medium))
                    .foregroundStyle(theme.colors.textSecondary)
            }
    }
}

/// 占位封面的配色：完全由 seed 决定。用 FNV-1a 稳定哈希（`hashValue` 每次启动都会变）。
nonisolated struct ArtworkPlaceholderPalette: Hashable, Sendable {
    nonisolated struct HSB: Hashable, Sendable {
        var hue: Double
        var saturation: Double
        var brightness: Double
    }

    let start: HSB
    let end: HSB
    /// 渐变方向：0 左上→右下，1 上→下，2 右上→左下，3 左→右。
    let direction: Int

    init(seed: String) {
        let hash = Self.stableHash(seed)
        /// 取哈希里的一段位，映射到 [0, 1)。
        func unit(_ shift: UInt64, bits: UInt64 = 16) -> Double {
            let count: UInt64 = 1 << bits
            return Double((hash >> shift) & (count - 1)) / Double(count)
        }
        let hue = unit(0)
        start = HSB(hue: hue, saturation: 0.45 + 0.25 * unit(16), brightness: 0.78 + 0.14 * unit(32))
        let hueShift = 0.06 + 0.16 * unit(48, bits: 8)
        end = HSB(
            hue: (hue + hueShift).truncatingRemainder(dividingBy: 1),
            saturation: min(1, start.saturation + 0.15),
            brightness: start.brightness - 0.28
        )
        direction = Int((hash >> 56) & 0x3)
    }

    var colors: [Color] {
        [start, end].map { Color(hue: $0.hue, saturation: $0.saturation, brightness: $0.brightness) }
    }

    var startPoint: UnitPoint {
        switch direction {
        case 0: .topLeading
        case 1: .top
        case 2: .topTrailing
        default: .leading
        }
    }

    var endPoint: UnitPoint {
        switch direction {
        case 0: .bottomTrailing
        case 1: .bottom
        case 2: .bottomLeading
        default: .trailing
        }
    }

    /// FNV-1a 64 位（UTF-8 字节），跨进程、跨启动稳定。
    static func stableHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

/// `.placeholder(seed:)` 的渲染：渐变 + 音符。
private struct ArtworkPlaceholderView: View {
    let seed: String
    let size: CGFloat

    var body: some View {
        let palette = ArtworkPlaceholderPalette(seed: seed)
        LinearGradient(colors: palette.colors, startPoint: palette.startPoint, endPoint: palette.endPoint)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
    }
}

private struct ArtworkAccessibility: ViewModifier {
    let label: Text?

    func body(content: Content) -> some View {
        if let label {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isImage)
        } else {
            content.accessibilityHidden(true)
        }
    }
}

#Preview("封面") {
    VStack(spacing: 24) {
        HStack(spacing: 16) {
            ArtworkView(source: .placeholder(seed: "album-1"), size: 120, accessibilityLabel: Text("示例专辑封面"))
            ArtworkView(source: .placeholder(seed: "album-2"), size: 120)
            ArtworkView(source: nil, size: 120)
        }
        HStack(spacing: 12) {
            ForEach(0..<5) { index in
                ArtworkView(source: .placeholder(seed: "track-\(index)"), size: 44)
            }
        }
    }
    .padding()
    .themedBackground()
    .environment(\.theme, .preview(BuiltInThemes.vinyl, mode: .light))
}
