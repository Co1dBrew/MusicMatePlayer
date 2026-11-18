import Foundation
import Testing
@testable import MusicMateCore

struct MusicMateDeepLinkTests {
    @Test func urls() {
        #expect(MusicMateDeepLink.scheme == "musicmate")
        #expect(MusicMateDeepLink.playScene(.rainy).url.absoluteString == "musicmate://weather/play?scene=rainy")
        #expect(
            MusicMateDeepLink.playScene(.muggyNight).url.absoluteString == "musicmate://weather/play?scene=muggyNight"
        )
        #expect(MusicMateDeepLink.playScene(nil).url.absoluteString == "musicmate://weather/play")
        #expect(MusicMateDeepLink.weatherLegal.url.absoluteString == "musicmate://weather/legal")
        #expect(MusicMateDeepLink.weatherHome.url.absoluteString == "musicmate://weather")
    }

    @Test func roundTrip() {
        let links: [MusicMateDeepLink] = [.playScene(nil), .weatherLegal, .weatherHome]
            + WeatherScene.allCases.map { MusicMateDeepLink.playScene($0) }
        for link in links {
            #expect(MusicMateDeepLink(url: link.url) == link)
        }
    }

    @Test func toleratesCaseTrailingSlashAndExtraQueryItems() throws {
        let cases: [(String, MusicMateDeepLink)] = [
            ("MUSICMATE://Weather/play/?scene=sunny&source=widget", .playScene(.sunny)),
            ("musicmate://weather/play?scene=", .playScene(nil)),
            ("musicmate://weather/play?scene", .playScene(nil)),
            ("musicmate://weather/play?source=control-center", .playScene(nil)),
            ("musicmate://weather/play?scene=night&scene=rainy", .playScene(.night)),
            ("musicmate://weather/", .weatherHome),
            ("musicmate://weather/legal?source=widget", .weatherLegal),
        ]
        for (string, expected) in cases {
            let url = try #require(URL(string: string))
            #expect(MusicMateDeepLink(url: url) == expected, "\(string)")
        }
    }

    @Test func rejectsUnknownLinks() throws {
        let strings = [
            "https://weather/play?scene=rainy",
            "musicmates://weather/play",
            "musicmate://player/play",
            "musicmate://weather/stop",
            "musicmate://weather/play/now",
            "musicmate://weather/legal/more",
            "musicmate://weather/play?scene=aurora",  // 不认识的情境：不猜着开播
            "musicmate://weather/play?scene=Rainy",
            "musicmate:weather/play",
            "musicmate:///play",
        ]
        for string in strings {
            let url = try #require(URL(string: string))
            #expect(MusicMateDeepLink(url: url) == nil, "\(string)")
        }
    }
}
