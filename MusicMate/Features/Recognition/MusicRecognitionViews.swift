import SwiftUI

// MARK: - 悬浮按钮

/// “听歌识曲”按钮叠在哪一层。
nonisolated enum MusicRecognitionButtonScope: Sendable {
    /// 整个窗口：系统把标签栏摆成竖向栏（iPhone Duo 内屏横持等）时用，按钮放进屏幕一侧的那条竖条里、标签栏上方。
    case window
    /// 标签内容区：没有竖向栏时用，贴在内容区左 / 右缘的侧边气泡（可拖动换边，见 `MusicRecognitionEdgeBubbleLayer`）。
    case content
}

/// 听歌识曲入口放在哪：iOS 27+ 的 iPhone 式底部标签栏里是标签栏右侧单独的圆钮（`AppTab.recognize`，
/// `Tab(role: .prominent)`），此时不显示侧边气泡；其余情况（iOS 26、iPad 宽布局的顶部标签栏 / 侧边栏、竖向栏）照旧——
/// 有竖向栏时是竖条里的圆按钮，没有时是内容区边缘的侧边气泡。
nonisolated enum MusicRecognitionEntryPolicy {
    /// 是否显示标签栏里的识曲圆钮：iOS 27+（`TabRole.prominent`）、没有竖向标签栏（iOS 27.1+ `toolbarVerticalEdge == nil`；
    /// 更早的系统没有竖向栏，传 false），并且是 iPhone 式底部标签栏：iPhone 类设备（`isPhoneIdiom`，含 Duo 内外屏）不看尺寸类别——
    /// Duo 内屏竖持（约 669 pt）、大屏 iPhone 横持虽是 regular，没有竖向栏时系统也用底部浮动标签栏；
    /// 其他设备只在横向 compact 时（iPad 窄布局）显示，iPad 宽布局（顶部标签栏 / 侧边栏）与尺寸类别未知时用侧边气泡。
    static func showsRecognitionTab(
        iOS27Available: Bool,
        isPhoneIdiom: Bool,
        horizontalSizeClass: UserInterfaceSizeClass?,
        hasVerticalTabBar: Bool
    ) -> Bool {
        iOS27Available && !hasVerticalTabBar && (isPhoneIdiom || horizontalSizeClass == .compact)
    }
}

extension View {
    /// 叠一个“听歌识曲”按钮（独立于标签栏）：`.window` 层是竖条里标签组正上方的圆按钮（避开当前页面的导航栏按钮，
    /// 放不下不显示，见 `MusicRecognitionSideBarLayout`），`.content` 层是贴边的侧边气泡。
    /// 有竖向栏时只有 `.window` 那一层显示（在竖条里），没有时只有 `.content` 那一层显示（内容区边缘），两层都要挂。
    /// 标签栏里显示识曲圆钮时（`MusicRecognitionEntryPolicy.showsRecognitionTab`），`.content` 层由调用方传 `isShown: false`。
    /// 点按都走 `AppRouter.startRecognition(with:)`，面板由 `.musicRecognitionSheetHost()` 统一弹出。
    func musicRecognitionButton(scope: MusicRecognitionButtonScope, isShown: Bool = true) -> some View {
        modifier(MusicRecognitionButtonPlacement(scope: scope, isShown: isShown))
    }

    /// 全局唯一的听歌识曲面板（`AppRouter.isRecognitionPresented`），挂在主界面外层一次：竖条按钮、侧边气泡、标签栏圆钮只改
    /// 路由状态，按钮所在层随折叠 / 旋转切换时面板不会跟着收掉。面板关闭（下滑、“关闭”、`dismissPresentations()`）时停止识别。
    func musicRecognitionSheetHost() -> some View {
        modifier(MusicRecognitionSheetHost())
    }

    /// 全屏播放页：有竖向栏时把“收藏 / 添加到歌单”组合放进竖条，约 1/3 高度处留出的空位下方（空位上方是收起按钮），
    /// 这里不放听歌识曲按钮。主界面的按钮组 F2 起改为贴在标签组上方（`MusicRecognitionSideBarLayout`），两处不再同一位置。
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
        @Environment(\.layoutDirection) private var layoutDirection
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
        @Environment(SideBarToolbarRegistry.self) private var sideBarToolbars: SideBarToolbarRegistry?
        @Environment(AppRouter.self) private var router: AppRouter?
        @Environment(PlayerCoordinator.self) private var player: PlayerCoordinator?
        /// 主界面：图层量到的窗口几何（算 `sideBarLayout` 用）。
        @State private var window = SideBarWindowGeometry()

        @ViewBuilder
        func body(content: Content) -> some View {
            if scope == .window, showsRecognition {
                // 主界面：按钮组贴在标签组上方、避开当前页面的导航栏按钮，放不下就不显示（`MusicRecognitionSideBarLayout`）。
                let usesSideBar = isShown && verticalEdge != nil
                let layout = usesSideBar ? sideBarLayout : nil
                content
                    // 收藏组合在竖条里时，告诉里面的曲目信息不用再放；放不下收藏组合时仍由曲目信息放。
                    .environment(\.nowPlayingSaveButtonsInSideBar, layout?.showsSaveGroup == true)
                    .overlay {
                        MusicRecognitionButtonLayer(
                            scope: scope, verticalEdge: verticalEdge, isShown: isShown, showsRecognition: true,
                            sideBar: layout, onMeasure: updateWindow
                        )
                    }
                    // 放不下时不把“已隐藏”写回给页面：资料库“更多”菜单若随之增减一项，工具栏重建又改动登记与布局，
                    // 同一帧里来回触发（真机 Duo 横持栈溢出）。资料库竖向栏下的“更多”菜单始终带“听歌识曲”。
            } else {
                let layer = MusicRecognitionButtonLayer(
                    scope: scope, verticalEdge: verticalEdge, isShown: isShown, showsRecognition: showsRecognition
                )
                if scope == .window {
                    // 全屏播放页：有竖向栏时收藏组合在竖条里（收起按钮下方），告诉里面的曲目信息不用再放。
                    content
                        .environment(\.nowPlayingSaveButtonsInSideBar, isShown && verticalEdge != nil)
                        .overlay { layer }
                } else {
                    content.overlay { layer }
                }
            }
        }

        private var sideBarLayout: MusicRecognitionSideBarLayout? {
            guard verticalEdge != nil, window.height > 0 else { return nil }
            return MusicRecognitionSideBarLayout.resolve(
                containerHeight: window.height,
                statusBarInSideBar: window.statusBarInSideBar,
                // 宽屏（Duo 内屏横持、常驻栏旁）时各页面的导航栏都横在内容区顶部，竖条里只有标签组：推入页也按 0 个算，
                // 不靠根页面登记的“在不在竖条”推断（设置这类没有按钮的根页面会记成在竖条里，推入后按 4 个估，撤掉按钮组）。
                // 只有外屏这类窄屏（compact）导航栏按钮才挤进竖条，才按页面登记 / 推入页估计。
                toolbarItems: horizontalSizeClass == .regular ? 0 : sideBarToolbars?.visibleItemCount(in: router?.selectedTab),
                hasNowPlaying: player?.nowPlaying != nil
            )
        }

        /// 记下图层量到的窗口高度，并重读竖条顶部有没有状态栏：竖向栏时状态栏矩形不是竖条里那一块（模拟器 Duo 外屏竖持读到
        /// 466×2、横持隐藏状态栏读到 0×0），只能看它空不空；取不到按有。相同的值不写回，免得几何回调与重绘互相触发。
        private func updateWindow(size: CGSize, insets _: EdgeInsets) {
            let measured = SideBarWindowGeometry(
                height: size.height,
                statusBarInSideBar: SceneStatusBar.frame().map { !$0.isEmpty } ?? true
            )
            if window != measured { window = measured }
        }
    }
}

/// 主界面竖条图层量到的窗口几何：铺满窗口的高度、竖条顶部有没有状态栏。
private nonisolated struct SideBarWindowGeometry: Equatable, Sendable {
    var height: CGFloat = 0
    var statusBarInSideBar = true
}

private struct MusicRecognitionButtonLayer: View {
    let scope: MusicRecognitionButtonScope
    /// 竖向栏所在的边；没有竖向栏为 nil。
    let verticalEdge: HorizontalEdge?
    let isShown: Bool
    /// 是否放听歌识曲按钮；否则只留出它的位置（全屏播放页）。
    let showsRecognition: Bool
    /// 主界面（`showsRecognition`）竖条里按钮组的纵向位置；nil 时不放（放不下，或还没量到窗口）。
    var sideBar: MusicRecognitionSideBarLayout?
    /// 主界面：把量到的窗口尺寸（铺满窗口）与安全区交回去算 `sideBar`。
    var onMeasure: ((CGSize, EdgeInsets) -> Void)?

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
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .onChange(of: WindowMetrics(size: full.size, insets: insets), initial: true) { _, metrics in
                                onMeasure?(metrics.size, metrics.insets)
                            }
                        if showsRecognition {
                            // 主界面：识曲按钮固定在标签组正上方（各页面同一位置），有正在播放且放得下时“收藏 / 添加到歌单”
                            // 组合在它上面。按按钮下沿对齐（高 0 的框、底对齐）：收藏组合随字号变高时向上长，按钮不动。
                            if let sideBar {
                                VStack(spacing: MusicRecognitionSideBarLayout.saveGroupSpacing) {
                                    if sideBar.showsSaveGroup {
                                        NowPlayingSaveGroup()
                                    }
                                    MusicRecognitionButton()
                                }
                                .frame(width: side, height: 0, alignment: .bottom)
                                .offset(x: center.x - side / 2, y: sideBar.buttonCenterY + side / 2)
                            }
                        } else {
                            // 全屏播放页：留出按钮的位置（上方是收起按钮），收藏组合在下面。
                            VStack(spacing: MusicRecognitionSideBarLayout.saveGroupSpacing) {
                                Color.clear.frame(width: side, height: side).allowsHitTesting(false)
                                NowPlayingSaveGroup()
                            }
                            .frame(width: side)
                            .offset(x: center.x - side / 2, y: center.y - side / 2)
                        }
                    }
                }
                .ignoresSafeArea()
            }
        }
    }

    private nonisolated struct WindowMetrics: Equatable {
        var size: CGSize
        var insets: EdgeInsets
    }

    /// 按钮中心（铺满窗口 / 内容区的容器本地坐标）。有竖向栏且那条竖条够宽时在竖条中心线上（`SideBarStrip`，与系统的
    /// 时钟、返回按钮、标签组对齐），否则贴着安全区的后缘。
    /// 主界面只用其中的 x（y 由 `MusicRecognitionSideBarLayout` 给出）；全屏播放页的 y 取容器的三分之一，
    /// 且不高于顶部 100 pt（竖条顶部是时钟与状态图标）。
    static func center(container: CGSize, insets: EdgeInsets, verticalEdge: HorizontalEdge?) -> CGPoint {
        let side = MusicRecognitionButton.side
        let y = max(container.height / 3, 100 + side / 2)
        if let verticalEdge {
            let inset = verticalEdge == .leading ? insets.leading : insets.trailing
            if inset >= side {
                return CGPoint(x: SideBarStrip.centerX(windowWidth: container.width, edge: verticalEdge, edgeInset: inset), y: y)
            }
        }
        return CGPoint(x: container.width - insets.trailing - side / 2 - 12, y: y)
    }
}

private struct MusicRecognitionSheetHost: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(MusicRecognitionService.self) private var recognition: MusicRecognitionService?

    func body(content: Content) -> some View {
        @Bindable var router = router
        content.sheet(isPresented: $router.isRecognitionPresented, onDismiss: { recognition?.reset() }) {
            // 只有 `startRecognition(with:)` 会打开面板，那时一定有识别服务。
            if recognition != nil {
                MusicRecognitionSheet()
            }
        }
    }
}

/// 圆形的“听歌识曲”按钮：点一下开始识别周围正在播放的音乐，并弹出识别面板（`AppRouter.startRecognition(with:)`）。
struct MusicRecognitionButton: View {
    static let side: CGFloat = MusicRecognitionSideBarLayout.buttonSide

    @Environment(MusicRecognitionService.self) private var recognition: MusicRecognitionService?
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.theme) private var theme

    var body: some View {
        if let recognition, let router {
            Button {
                router.startRecognition(with: recognition)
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
