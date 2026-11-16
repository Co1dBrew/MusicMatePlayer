import Testing
@testable import MusicMateCore

struct ReasonTextTests {
    @Test func spacesOnlyBetweenChineseAndLatinOrDigits() {
        #expect(ReasonText.join("你常听", "Mira Solano") == "你常听 Mira Solano")
        #expect(ReasonText.join("Mira Solano", "的热门歌") == "Mira Solano 的热门歌")
        #expect(ReasonText.join("你常听", "苏晚晴") == "你常听苏晚晴")
        #expect(ReasonText.join("苏晚晴", "的热门歌") == "苏晚晴的热门歌")
        #expect(ReasonText.join("你常听", "5566") == "你常听 5566")
        #expect(ReasonText.join("你常听", "宇多田ヒカル") == "你常听宇多田ヒカル")
        // 名字首尾分别判断。
        #expect(ReasonText.join("你收藏过", "周杰伦 Jay", "的歌") == "你收藏过周杰伦 Jay 的歌")
        #expect(ReasonText.join("你收藏过", "M.I.A.", "的歌") == "你收藏过 M.I.A. 的歌")
        // 中文标点、全角字符、空白两侧不加；空串跳过。
        #expect(ReasonText.join("和", "Mira", "风格相近：", "Loop") == "和 Mira 风格相近：Loop")
        #expect(ReasonText.join("你识别过", "Cora", "的《New Song》") == "你识别过 Cora 的《New Song》")
        #expect(ReasonText.join("你常听", "") == "你常听")
        #expect(ReasonText.join("你常听 ", "Mira") == "你常听 Mira")
    }

    @Test func recommendationReasonMessagesUseTheRule() {
        let latin: [RecommendationReason] = [
            .listening(artistName: "Mira Solano", isFresh: false),
            .favorite(artistName: "Mira Solano", isFresh: false),
            .playlist(artistName: "Mira Solano", isFresh: true),
            .recognition(artistName: "Mira Solano", title: "晚风", isFresh: false),
            .libraryStats(artistName: "Mira Solano", isFresh: false),
        ]
        #expect(latin.map(\.message) == [
            "你常听 Mira Solano", "你收藏过 Mira Solano 的歌", "你的歌单里有 Mira Solano 的歌（还没怎么听过）",
            "你识别过 Mira Solano 的《晚风》", "你在资料库里常听 Mira Solano",
        ])
        let chinese: [RecommendationReason] = [
            .listening(artistName: "苏晚晴", isFresh: false),
            .favorite(artistName: "苏晚晴", isFresh: false),
            .playlist(artistName: "苏晚晴", isFresh: true),
            .recognition(artistName: "苏晚晴", title: "Night Drive", isFresh: false),
            .libraryStats(artistName: "苏晚晴", isFresh: false),
            .search(query: "lofi", isFresh: false),
            .genre(name: "Jazz", isFresh: false),
        ]
        #expect(chinese.map(\.message) == [
            "你常听苏晚晴", "你收藏过苏晚晴的歌", "你的歌单里有苏晚晴的歌（还没怎么听过）",
            "你识别过苏晚晴的《Night Drive》", "你在资料库里常听苏晚晴", "你搜索过「lofi」", "你常听的流派：Jazz",
        ])
    }

    @Test func dailyMixSourceMessagesUseTheRule() {
        let sources: [DailyMixSource] = [
            .artistTopSongs(artistName: "Mira Solano"), .artistTopSongs(artistName: "苏晚晴"),
            .similarArtist(artistName: "苏晚晴", seedArtistName: "Mira Solano"),
            .similarArtist(artistName: "Mira Solano", seedArtistName: "苏晚晴"),
            .recognizedArtist(artistName: "Mira Solano"), .recognizedArtist(artistName: "苏晚晴"),
        ]
        #expect(sources.map(\.message) == [
            "Mira Solano 的热门歌", "苏晚晴的热门歌",
            "和 Mira Solano 风格相近：苏晚晴", "和苏晚晴风格相近：Mira Solano",
            "你识别过 Mira Solano", "你识别过苏晚晴",
        ])
    }
}
