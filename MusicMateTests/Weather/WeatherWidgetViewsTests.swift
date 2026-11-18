import Foundation
import MusicMateCore
import SwiftUI
import Testing
import UIKit
@testable import MusicMate

/// 小组件界面（`MusicMateShared/WeatherWidgetViews.swift`，FR-WX-13）：四种尺寸、各种状态、有图没图都画得出来；
/// 图从 App Group 容器读（临时目录）。
@MainActor
struct WeatherWidgetViewsTests {
    private let entry = WeatherWidgetSnapshot.Entry(
        date: Date(timeIntervalSinceReferenceDate: 800_000_000), category: .lightRain, isDaylight: true, temperature: 18,
        scene: .rainy, artworkName: "weather-light-rain-day"
    )

    private static func solidImage(size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    @Test(arguments: WeatherWidgetContent.Family.allCases)
    func rendersEveryStateWithAndWithoutImages(family: WeatherWidgetContent.Family) {
        let size = family.referenceSize
        let artwork = Self.solidImage(size: CGSize(width: 100, height: 50))
        let mark = Self.solidImage(size: CGSize(width: 40, height: 10))
        let states: [WeatherWidgetContent.State] = [.weather(entry), .noLocation, .unavailable]
        for state in states {
            for withImages in [true, false] {
                let display = WeatherWidgetDisplay(
                    state: state, artwork: withImages ? artwork : nil, attributionMarkLight: withImages ? mark : nil,
                    attributionMarkDark: withImages ? mark : nil
                )
                let renderer = ImageRenderer(
                    content: WeatherWidgetView(display: display, family: family).frame(width: size.width, height: size.height)
                )
                renderer.scale = 2
                let image = renderer.uiImage
                #expect(image != nil, "\(family) \(state) images: \(withImages)")
                #expect(image?.size == size)
            }
        }
    }

    @Test func loadsImagesFromContainerOncePerName() throws {
        let container = FileManager.default.temporaryDirectory
            .appending(path: "widget-views-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(
            at: WeatherWidgetSnapshot.artworkDirectoryURL(in: container), withIntermediateDirectories: true
        )
        let png = try #require(Self.solidImage(size: CGSize(width: 4, height: 2)).pngData())
        try png.write(to: WeatherWidgetSnapshot.artworkFileURL(named: WeatherArtwork.unavailableImageName, in: container))
        try png.write(to: WeatherWidgetSnapshot.attributionMarkFileURL(darkAppearance: true, in: container))

        let displays = WeatherWidgetDisplay.load([.weather(entry), .noLocation, .unavailable], containerURL: container)
        #expect(displays.map(\.state) == [.weather(entry), .noLocation, .unavailable])
        #expect(displays[0].artwork == nil) // 小雨的插图不在容器里
        #expect(displays[1].artwork != nil)
        #expect(displays[1].artwork === displays[2].artwork) // 同名只读一次
        #expect(displays[0].attributionMarkDark != nil)
        #expect(displays[0].attributionMarkLight == nil)

        let withoutContainer = WeatherWidgetDisplay.load([.noLocation], containerURL: nil)
        #expect(withoutContainer.count == 1 && withoutContainer[0].artwork == nil)
    }
}
