import CoreGraphics
import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 天气背景效果（FR-WX-09）：效果选择纯函数、粒子预算、各主题下色调的对比度把关、开关默认关与持久化、截图钩子。
@MainActor
struct WeatherBackgroundEffectTests {
    private typealias Effect = WeatherBackgroundEffect

    private func select(
        _ category: WeatherCategory?,
        daylight: Bool? = true,
        reduceMotion: Bool = false,
        lowPower: Bool = false,
        enabled: Bool = true
    ) -> Effect? {
        Effect.select(enabled: enabled, category: category, isDaylight: daylight, reduceMotion: reduceMotion, lowPowerMode: lowPower)
    }

    // MARK: 选择

    @Test func offOrNoWeatherAddsNothing() {
        for category in WeatherCategory.allCases {
            #expect(select(category, enabled: false) == nil, "\(category)")
            #expect(select(category, daylight: false, enabled: false) == nil, "\(category)")
        }
        #expect(select(nil) == nil)
        #expect(select(nil, daylight: false) == nil)
        // 白天大风没有对应效果。
        #expect(select(.windy) == nil)
    }

    @Test func daytimeCategoriesMapToEffects() throws {
        let expected: [(WeatherCategory, Effect.Kind, Bool)] = [
            (.lightRain, .lightRain, true),
            (.heavyRain, .heavyRain, true),
            (.thunderstorm, .heavyRain, true),
            (.snow, .snow, true),
            (.sleet, .snow, true),
            (.fog, .fog, true),
            (.cloudy, .overcast, false),
            (.clear, .sunGlow, false),
            (.partlyCloudy, .sunGlow, false),
        ]
        for (category, kind, particles) in expected {
            let effect = try #require(select(category), "\(category)")
            #expect(effect.kind == kind, "\(category)")
            #expect(effect.drawsParticles == particles, "\(category)")
            #expect(!effect.isNight, "\(category)")
            #expect(effect.tint.maxOpacity > 0 && effect.tint.maxOpacity <= 0.25, "\(category)")
        }
        let clear = try #require(select(.clear))
        let partlyCloudy = try #require(select(.partlyCloudy))
        #expect(clear.tint.shape == .cornerGlow)
        #expect(partlyCloudy.tint.maxOpacity < clear.tint.maxOpacity)
        let lightRain = try #require(select(.lightRain))
        let heavyRain = try #require(select(.heavyRain))
        #expect(lightRain.tint.shape == .wash)
        #expect(lightRain.tint.maxOpacity < heavyRain.tint.maxOpacity)
        #expect(select(.cloudy)?.tint.shape == .wash)
        // 昼夜未知按白天。
        #expect(select(.clear, daylight: nil)?.kind == .sunGlow)
    }

    @Test func nightDimsEveryCategory() {
        for category in WeatherCategory.allCases {
            let effect = select(category, daylight: false)
            #expect(effect?.isNight == true, "\(category)")
            #expect(effect?.tint == Effect.Palette.night, "\(category)")
        }
        #expect(select(.clear, daylight: false)?.kind == .nightDim)
        #expect(select(.partlyCloudy, daylight: false)?.kind == .nightDim)
        #expect(select(.cloudy, daylight: false)?.kind == .nightDim)
        #expect(select(.windy, daylight: false)?.kind == .nightDim)
        #expect(select(.clear, daylight: false)?.drawsParticles == false)
        // 雨、雪、雾夜里照样有粒子。
        #expect(select(.heavyRain, daylight: false)?.kind == .heavyRain)
        #expect(select(.heavyRain, daylight: false)?.drawsParticles == true)
        #expect(select(.snow, daylight: false)?.drawsParticles == true)
        #expect(select(.fog, daylight: false)?.drawsParticles == true)
    }

    @Test func reduceMotionKeepsOnlyStaticTint() {
        for category in WeatherCategory.allCases {
            for daylight in [true, false] {
                let moving = select(category, daylight: daylight)
                let still = select(category, daylight: daylight, reduceMotion: true)
                #expect(still?.drawsParticles != true, "\(category) \(daylight)")
                #expect(still?.kind == moving?.kind, "\(category) \(daylight)")
                #expect(still?.tint == moving?.tint, "\(category) \(daylight)")
            }
        }
    }

    @Test func lowPowerModePausesParticles() {
        for category in WeatherCategory.allCases {
            for daylight in [true, false] {
                let moving = select(category, daylight: daylight)
                let paused = select(category, daylight: daylight, lowPower: true)
                #expect(paused?.drawsParticles != true, "\(category) \(daylight)")
                #expect(paused?.kind == moving?.kind, "\(category) \(daylight)")
                #expect(paused?.tint == moving?.tint, "\(category) \(daylight)")
            }
        }
        #expect(select(.heavyRain, reduceMotion: true, lowPower: true)?.drawsParticles == false)
    }

    @Test func particleCountScalesWithSizeAndIsCapped() {
        let phone = CGSize(width: 402, height: 874)
        let pad = CGSize(width: 1032, height: 1376)
        let light = Effect.particleCount(for: .lightRain, in: phone)
        let heavy = Effect.particleCount(for: .heavyRain, in: phone)
        #expect(light > 20 && light < 60)
        #expect(heavy > light)
        #expect(Effect.particleCount(for: .lightRain, in: pad) == 60)
        #expect(Effect.particleCount(for: .heavyRain, in: pad) == 140)
        #expect(Effect.particleCount(for: .snow, in: CGSize(width: 4000, height: 4000)) == 80)
        #expect(Effect.particleCount(for: .snow, in: CGSize(width: 160, height: 100)) < 5)
        #expect(Effect.particleCount(for: .heavyRain, in: .zero) == 0)
        #expect(Effect.particleCount(for: .heavyRain, in: CGSize(width: -10, height: 500)) == 0)
        #expect(Effect.particleCount(for: .fog, in: phone) == 4)
        for kind in [Effect.Kind.overcast, .sunGlow, .nightDim] {
            #expect(Effect.particleCount(for: kind, in: pad) == 0)
        }
        #expect(select(.fog)?.particleFrameInterval == 1.0 / 15)
        #expect(select(.heavyRain)?.particleFrameInterval == 1.0 / 30)
    }

    // MARK: 对比度

    /// 每套内置主题、两种模式、每种效果：色调按 `safeOpacity` 叠上之后，ThemeValidator 对 background 的要求全部仍达标。
    @Test func tintsStayReadableOnEveryBuiltInTheme() {
        var effects: [Effect] = []
        for category in WeatherCategory.allCases {
            for daylight in [true, false] {
                if let effect = select(category, daylight: daylight) { effects.append(effect) }
            }
        }
        for definition in BuiltInThemes.all {
            for mode in [ThemeColorMode.light, .dark] {
                let colors = ThemeStore.resolve(definition, policy: mode == .dark ? .dark : .light, systemIsDark: mode == .dark).colors
                for effect in effects {
                    let opacity = WeatherBackgroundTint.safeOpacity(
                        for: colors, tint: effect.tint.color, maxOpacity: effect.tint.maxOpacity
                    )
                    #expect(opacity >= 0 && opacity <= effect.tint.maxOpacity)
                    let tinted = WeatherBackgroundTint.tinted(colors.background, with: effect.tint.color, opacity: opacity)
                    for role in ThemeValidator.fallbackOrder {
                        for requirement in ThemeValidator.requirements(for: role) where requirement.backdrop == .background {
                            let ratio = RGBAColor.contrastRatio(foreground: colors[role], over: tinted)
                            #expect(ratio >= requirement.minimum, "\(definition.id) \(mode) \(effect.kind) \(role)")
                        }
                    }
                }
            }
        }
    }

    // MARK: 开关

    @Test func toggleDefaultsOffAndPersists() {
        let store = JSONFileStore(
            directory: URL.temporaryDirectory.appending(path: "WeatherBackgroundEffectTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        )
        let log = AppLog()
        let themes = ThemeStore(store: store, log: log)
        #expect(!themes.weatherBackgroundEffectsEnabled)
        themes.weatherBackgroundEffectsEnabled = true
        #expect(store.load(ActiveAppearance.self, forKey: .activeAppearance)?.weatherBackgroundEffectsEnabled == true)
        let relaunched = ThemeStore(store: store, log: log)
        #expect(relaunched.weatherBackgroundEffectsEnabled)
        #expect(relaunched.activeThemeID == themes.activeThemeID)
        relaunched.weatherBackgroundEffectsEnabled = false
        #expect(!ThemeStore(store: store, log: log).weatherBackgroundEffectsEnabled)
    }

    // MARK: 截图钩子

    #if DEBUG_PANEL
    @Test func demoScreenParsesWeatherEffect() {
        typealias Condition = AppDemoScreen.WeatherDemoCondition
        #expect(AppDemoScreen.parse("weatherEffect:heavy-rain") == .weatherEffect(Condition(category: .heavyRain, isNight: false)))
        #expect(AppDemoScreen.parse("weatherEffect:clear:night") == .weatherEffect(Condition(category: .clear, isNight: true)))
        #expect(AppDemoScreen.parse("weatherEffect:snow:invite") == nil)
        #expect(AppDemoScreen.parse("weatherEffect:tornado") == nil)
        #expect(AppDemoScreen.parse("weatherEffect:") == nil)
    }
    #endif
}
