import SwiftUI

// MARK: - 悬浮按钮

/// “听歌识曲”按钮叠在哪一层。
nonisolated enum MusicRecognitionButtonScope: Sendable {
    /// 整个窗口：系统把标签栏摆成竖向栏（iPhone Duo 内屏横持等）时用，按钮放进屏幕一侧的那条竖条里、标签栏上方。
    case window
    /// 标签内容区：没有竖向栏时用，贴在内容区左 / 右缘的侧边气泡（可拖动换边，见 `MusicRecognitionEdgeBubbleLayer`）。
    case content
}

extension View {
    /// 叠一个“听歌识曲”按钮（独立于标签栏）：`.window` 层是竖条里约三分之一高度处的圆按钮，`.content` 层是贴边的侧边气泡。
    /// 有竖向栏时只有 `.window` 那一层显示（在竖条里），没有时只有 `.content` 那一层显示（内容区边缘），两层都要挂。
    func musicRecognitionButton(scope: MusicRecognitionButtonScope, isShown: Bool = true) -> some View {
        modifier(MusicRecognitionButtonPlacement(scope: scope, isShown: isShown))
    }

    /// 全屏播放页：有竖向栏时把“收藏 / 添加到歌单”组合放进竖条，位置与主界面相同（听歌识曲按钮所在位置的下方）。
    /// 全屏播放页的竖条里那个位置上方是收起按钮，这里不再放听歌识曲按钮。
    func nowPlayingSideBarSaveGroup(isEnabled: Bool = true) -> some View {
        modifier(MusicRecognitionButtonPlacement(scope: .window, isShown: isEnabled, showsRecognition: false))
    }
}

private struct MusicRecognitionButtonPlacement: ViewModifier {
    let scope: MusicRecognitionButtonScope
    let isShown: Bool
    var showsRecognition = true

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(EdgeAware(scope: scope, isShown: isShown, showsRecognition: showsRecognition))
        } else {
            content.overlay {
                MusicRecognitionButtonLayer(scope: scope, verticalEdge: nil, isShown: isShown, showsRecognition: showsRecognition)
            }
        }
    }

    @available(iOS 27.1, *)
    private struct EdgeAware: ViewModifier {
        let scope: MusicRecognitionButtonScope
        let isShown: Bool
        let showsRecognition: Bool
        @Environment(\.toolbarVerticalEdge) private var verticalEdge

        @ViewBuilder
        func body(content: Content) -> some View {
            let layer = MusicRecognitionButtonLayer(
                scope: scope, verticalEdge: verticalEdge, isShown: isShown, showsRecognition: showsRecognition
            )
            if scope == .window {
                // 有竖向栏时收藏按钮在竖条里，告诉里面的曲目信息不用再放。
                content
                    .environment(\.nowPlayingSaveButtonsInSideBar, isShown && verticalEdge != nil)
                    .overlay { layer }
            } else {
                content.overlay { layer }
            }
        }
    }
}

private struct MusicRecognitionButtonLayer: View {
    let scope: MusicRecognitionButtonScope
    /// 竖向栏所在的边；没有竖向栏为 nil。
    let verticalEdge: HorizontalEdge?
    let isShown: Bool
    /// 是否放听歌识曲按钮；否则只留出它的位置（全屏播放页）。
    let showsRecognition: Bool

    var body: some View {
        if isShown, scope == .content, verticalEdge == nil {
            // 没有竖向栏：贴边半藏的侧边气泡，不压住页面里的按钮。
            MusicRecognitionEdgeBubbleLayer()
        } else if isShown, scope == .window, verticalEdge != nil {
            GeometryReader { safe in
                let insets = safe.safeAreaInsets
                GeometryReader { full in
                    let center = Self.center(container: full.size, insets: insets, verticalEdge: verticalEdge)
                    let side = MusicRecognitionButton.side
                    VStack(spacing: 10) {
                        if showsRecognition {
                            MusicRecognitionButton()
                        } else {
                            Color.clear.frame(width: side, height: side).allowsHitTesting(false)
                        }
                        // 有竖向栏时，“收藏 / 添加到歌单”组合紧跟在下面（没有竖向栏时这两个按钮在播放器的曲目信息里）。
                        if scope == .window {
                            NowPlayingSaveGroup()
                        }
                    }
                    .frame(width: side)
                    .offset(x: center.x - side / 2, y: center.y - side / 2)
                }
                .ignoresSafeArea()
            }
        }
    }

    /// 按钮中心（铺满窗口 / 内容区的容器本地坐标）。有竖向栏且那条竖条够宽时在竖条正中，否则贴着安全区的后缘。
    /// 高度取容器的三分之一，且不高于顶部 100 pt（竖条顶部是时钟与状态图标）。
    static func center(container: CGSize, insets: EdgeInsets, verticalEdge: HorizontalEdge?) -> CGPoint {
        let side = MusicRecognitionButton.side
        let y = max(container.height / 3, 100 + side / 2)
        if let verticalEdge {
            let inset = verticalEdge == .leading ? insets.leading : insets.trailing
            if inset >= side {
                return CGPoint(x: verticalEdge == .leading ? inset / 2 : container.width - inset / 2, y: y)
            }
        }
        return CGPoint(x: container.width - insets.trailing - side / 2 - 12, y: y)
    }
}

/// 圆形的“听歌识曲”按钮：点一下开始识别周围正在播放的音乐，并弹出识别面板。
struct MusicRecognitionButton: View {
    static let side: CGFloat = 52

    @Environment(MusicRecognitionService.self) private var recognition: MusicRecognitionService?
    @Environment(\.theme) private var theme
    @State private var isShowingSheet = false

    var body: some View {
        if let recognition {
            Button {
                recognition.start()
                isShowingSheet = true
            } label: {
                Image(systemName: "shazam.logo.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(theme.colors.accent)
                    .frame(width: Self.side, height: Self.side)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(Text("听歌识曲"))
            .accessibilityHint(Text("用麦克风识别周围正在播放的音乐"))
            .sheet(isPresented: $isShowingSheet, onDismiss: { recognition.reset() }) {
                MusicRecognitionSheet()
            }
        }
    }
}

// MARK: - 识别面板

/// 识别面板：正在听 → 结果（播放、收藏、添加到歌单、在 Apple Music 中搜索）/ 没有匹配 / 麦克风未授权 / 失败。
struct MusicRecognitionSheet: View {
    @Environment(MusicRecognitionService.self) private var recognition
    @Environment(PlayerCoordinator.self) private var player
    @Environment(LocalPlaylistStore.self) private var localPlaylists
    @Environment(AppRouter.self) private var router
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var isPickingPlaylist = false
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                content
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .themedBackground()
            .navigationTitle(Text("听歌识曲"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private var content: some View {
        switch recognition.phase {
        case .idle, .listening:
            Image(systemName: "waveform")
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(theme.colors.accent)
                .symbolEffect(.variableColor.iterative, isActive: recognition.phase == .listening)
                .accessibilityHidden(true)
            Text("正在听…")
                .themedFont(.title2, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
            Text("把设备靠近正在播放的音乐。声音只用来识别，不会保存。")
                .themedFont(.subheadline)
                .foregroundStyle(theme.colors.textSecondary)
                .multilineTextAlignment(.center)
        case let .matched(song):
            matched(song)
        case .noMatch:
            status(
                systemImage: "questionmark.circle",
                title: String(localized: "没有识别出来"),
                message: String(localized: "换个更安静的位置，或等歌曲进入有人声、旋律的段落再试。")
            )
            retryButton
        case .microphoneDenied:
            status(
                systemImage: "mic.slash",
                title: String(localized: "需要麦克风权限"),
                message: String(localized: "听歌识曲要用麦克风听周围的音乐。请在系统设置里允许 MusicMate 使用麦克风。")
            )
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Label("打开系统设置", systemImage: "gear").frame(maxWidth: .infinity)
            }
            .buttonStyle(.themedPrimary)
        case .failed:
            status(
                systemImage: "exclamationmark.triangle",
                title: String(localized: "识别没有完成"),
                message: String(localized: "请检查网络连接后再试。")
            )
            retryButton
        }
    }

    @ViewBuilder
    private func matched(_ song: RecognizedSong) -> some View {
        ArtworkView(source: song.track?.artwork ?? song.artworkURL.map { .url($0) }, size: 140)
            .accessibilityHidden(true)
        VStack(spacing: 4) {
            Text(song.title)
                .themedFont(.title2, weight: .bold)
                .foregroundStyle(theme.colors.textPrimary)
                .multilineTextAlignment(.center)
            if !song.artistName.isEmpty {
                Text(song.artistName)
                    .themedFont(.body)
                    .foregroundStyle(theme.colors.textSecondary)
            }
        }
        if let feedback {
            Text(feedback)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
        }
        VStack(spacing: 10) {
            if let track = song.track {
                Button {
                    play(track)
                } label: {
                    Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.themedPrimary)
                HStack(spacing: 10) {
                    let isFavorite = localPlaylists.isFavorite(track)
                    Button {
                        toggleFavorite(track)
                    } label: {
                        Label(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "star.fill" : "star")
                            .frame(maxWidth: .infinity)
                    }
                    Button {
                        isPickingPlaylist = true
                    } label: {
                        Label("添加到…", systemImage: "text.badge.plus").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .tint(theme.colors.accent)
                .sheet(isPresented: $isPickingPlaylist) {
                    LocalPlaylistPickerSheet(track: track)
                }
            }
            Button {
                let term = [song.title, song.artistName].filter { !$0.isEmpty }.joined(separator: " ")
                dismiss()
                router.requestSearch(term)
            } label: {
                Label("在 Apple Music 中搜索", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(theme.colors.accent)
            Button {
                feedback = nil
                recognition.reset()
                recognition.start()
            } label: {
                Text("再识别一次").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
            .tint(theme.colors.accent)
        }
    }

    private var retryButton: some View {
        Button {
            recognition.reset()
            recognition.start()
        } label: {
            Label("再试一次", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
        }
        .buttonStyle(.themedPrimary)
    }

    @ViewBuilder
    private func status(systemImage: String, title: String, message: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 48, weight: .semibold))
            .foregroundStyle(theme.colors.textSecondary)
            .accessibilityHidden(true)
        Text(title)
            .themedFont(.title2, weight: .bold)
            .foregroundStyle(theme.colors.textPrimary)
        Text(message)
            .themedFont(.subheadline)
            .foregroundStyle(theme.colors.textSecondary)
            .multilineTextAlignment(.center)
    }

    private func play(_ track: TrackItem) {
        switch player.playability(of: track) {
        case .playable:
            dismiss()
            Task { await player.play([track]) }
        case .requiresSubscription:
            dismiss()
            router.presentSubscriptionOffer(itemID: track.ref.catalogId, message: .playMusic)
        case .unavailable:
            feedback = String(localized: "这首歌目前无法播放")
        }
    }

    private func toggleFavorite(_ track: TrackItem) {
        do {
            feedback = NowPlayingSaveButtons.message(for: try localPlaylists.toggleFavorite(track))
        } catch {
            feedback = error.localizedDescription
        }
    }
}
