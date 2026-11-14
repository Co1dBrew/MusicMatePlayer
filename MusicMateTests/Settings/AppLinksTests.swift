import Foundation
import Testing
@testable import MusicMate

/// 隐私政策与支持网址（Shared.xcconfig → Info.plist → AppLinks）。
@Suite("隐私政策与支持网址")
struct AppLinksTests {
    @Test func emptyOrInvalidValuesStayNil() {
        let empty = AppLinks(privacyPolicy: nil, support: nil)
        #expect(AppLinks.from(infoDictionary: nil) == empty)
        #expect(AppLinks.from(infoDictionary: ["MMPrivacyPolicyURL": "", "MMSupportURL": "  "]) == empty)
        #expect(AppLinks.url(from: "$(PRIVACY_POLICY_URL)") == nil)
        #expect(AppLinks.url(from: "https:") == nil)  // xcconfig 里没把 // 写成 /$()/ 时被截成这样
        #expect(AppLinks.url(from: "example.com/privacy") == nil)  // 没有协议
        #expect(AppLinks.url(from: "mailto:help@example.com") == nil)  // 只认 http(s)
        #expect(AppLinks.url(from: 42) == nil)
    }

    @Test func httpsValuesAreRead() {
        let links = AppLinks.from(infoDictionary: [
            "MMPrivacyPolicyURL": "https://example.com/privacy",
            "MMSupportURL": " https://example.com/support\n",
        ])
        #expect(links.privacyPolicy == URL(string: "https://example.com/privacy"))
        #expect(links.support == URL(string: "https://example.com/support"))
    }
}
