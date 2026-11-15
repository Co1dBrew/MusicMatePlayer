import AVKit
import MediaPlayer
import MusicMateCore
import SwiftUI

// 正在播放页的控件（各模板复用）。数据经 `NowPlayingSource`（每个控件只读自己用到的属性），命令经 `NowPlayingActions`。

/// 顶栏：标题居中 + 右上（trailing）的收起按钮（真机反馈 UI4：原在左上）。示例内容（`onClose == nil`）时收起按钮只做外观。
/// 顶栏在模板内容区里，内容区已在安全区与 `.screenEdgeAvoidance()` 之内：iPhone / iPad 在状态栏下方，不压状态栏与屏幕圆角。
/// 竖向栏（iOS 27.1+，iPhone Duo 内屏横持、外屏竖持等）时全屏播放页把收起按钮放进状态栏所在的竖条、时钟下方（UI7，
/// `NowPlayingCloseButtonPlacement`），这里只留居中的标题（`\.nowPlayingTopBarShowsCloseButton == false`）。
struct NowPlayingTopBar: View {
    let onClose: (() -> Void)?

    @Environment(\.theme) private var theme
    @Environment(\.nowPlayingTopBarShowsCloseButton) private var showsCloseButton

    var body: some View {
        HStack(spacing: 8) {
            if showsCloseButton {
                // 与收起按钮对称，让标题居中、不与按钮重叠。
                Color.clear
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Text("正在播放")
                .themedFont(.subheadline, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if showsCloseButton {
                NowPlayingCloseButton(onClose: onClose)
            }
        }
        // 按钮挪进竖条时顶栏仍占 44 pt 高（模板按这个高度排版）。
        .frame(minHeight: 44)
    }
}

/// 收起按钮：在顶栏右上，或竖向栏时在竖条里（`nowPlayingSideBarCloseButton(onClose:)`）。示例内容（`onClose == nil`）时只做外观。
struct NowPlayingCloseButton: View {
    let onClose: (() -> Void)?

    var body: some View {
        Button {
            onClose?()
        } label: {
            Label("关闭", systemImage: "chevron.down")
        }
        .buttonStyle(.themedIcon(.title3))
        .allowsHitTesting(onClose != nil)
        .accessibilityHidden(onClose == nil)
        .accessibilityHint(Text("收起播放页"))
    }
}

/// 曲目信息（标题、艺人、专辑）+ 状态提示；没有曲目时为空态说明。
struct NowPlayingTrackInfo: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions
    var alignment: HorizontalAlignment = .center

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 收藏操作的结果提示（`NowPlayingSaveButtons` 写入，几秒后清空）。
    @State private var saveFeedback: String?

    @ViewBuilder
    private func trackText(_ track: TrackItem, lineLimit: Int?) -> some View {
        Text(track.title)
            .themedFont(.title2, weight: .bold)
            .foregroundStyle(theme.colors.textPrimary)
            .lineLimit(lineLimit)
        Text(track.artistName)
            .themedFont(.body)
            .foregroundStyle(theme.colors.textSecondary)
            .lineLimit(lineLimit)
        if let album = track.albumTitle, !album.isEmpty {
            Text(album)
                .themedFont(.footnote)
                .foregroundStyle(theme.colors.textSecondary)
                .lineLimit(lineLimit)
        }
    }

    var body: some View {
        let lineLimit: Int? = dynamicTypeSize.isAccessibilitySize ? nil : 2
        VStack(alignment: alignment, spacing: 4) {
            NowPlayingStationTag(policy: source.queuePolicy)
            if let track = source.track {
                if alignment == .center {
                    trackText(track, lineLimit: lineLimit)
                    if actions.isInteractive {
                        // 快速收藏（星标）与“添加到歌单…”：只写本机歌单，不影响 Apple Music 资料库。
                        NowPlayingSaveButtons(track: track, feedback: $saveFeedback)
                            .padding(.top, 4)
                    }
                } else {
                    // 靠左排版（常驻栏、宽布局）：两个按钮放在歌名、艺人的右侧，贴着信息块的下沿。
                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            trackText(track, lineLimit: lineLimit)
                        }
                        Spacer(minLength: 0)
                        if actions.isInteractive {
                            NowPlayingSaveButtons(track: track, feedback: $saveFeedback)
                        }
                    }
                }
                if actions.isInteractive {
                    NowPlayingSaveFeedback(track: track, message: saveFeedback)
                }
            } else {
                Text("未在播放")
                    .themedFont(.title2, weight: .bold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text("队列为空。从搜索或资料库选一首歌开始播放。")
                    .themedFont(.subheadline)
                    .foregroundStyle(theme.colors.textSecondary)
            }
            NowPlayingStatusBanner(source: source, actions: actions)
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
    }
}

/// 加载中 / 被打断 / 出错（可重试时带“重试”）。出错的详细说明与其他恢复方式由 `.appFeedbackHost()` 的提示框负责。
struct NowPlayingStatusBanner: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions

    @Environment(\.theme) private var theme

    var body: some View {
        if let message = NowPlayingStatusMessage(status: source.status, errorStation: source.lastErrorStation) {
            HStack(spacing: 8) {
                if message.showsProgress {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.colors.textSecondary)
                } else {
                    Image(systemName: message.systemImage)
                        .accessibilityHidden(true)
                }
                Text(message.text)
                if message.showsRetry {
                    Button {
                        Task { await actions.retry() }
                    } label: {
                        Text("重试")
                            .themedFont(.footnote, weight: .semibold)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    // 常驻栏单列时曲目信息在 List 行里：只响应按钮自己的点按区，不让整行变成“重试”。
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.colors.accent)
                }
            }
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            .accessibilityElement(children: .contain)
        }
    }
}

/// 进度条：一次触摸只在松手（或被取消）时 `seek` 一次，移动只更新本地显示（`ProgressScrubber`，SEEK3）；VoiceOver 上下轻扫调节，
/// 连续调节合并成一次 seek；时长未知时显示 `--:--` 且不可拖动。滑块是 `ProgressSlider`（UISlider，触摸各阶段与 VoiceOver 分开回报）。
/// 每次提交记一条日志 `scrub commit (release | cancel | accessibility)`（只记事件）。
/// 直播电台（`source.station?.isLive`）没有可用的进度：不显示进度条与剩余时间（也就不能拖动 / 调节），只标“直播”。
struct NowPlayingProgressBar: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions

    @Environment(\.theme) private var theme
    @Environment(AppEnvironment.self) private var appEnvironment: AppEnvironment?
    @State private var scrubber = ProgressScrubber()
    @State private var accessibilityFlush: Task<Void, Never>?

    init(source: NowPlayingSource, actions: NowPlayingActions) {
        self.source = source
        self.actions = actions
    }

    var body: some View {
        if source.station?.isLive == true {
            liveIndicator
        } else {
            progress
        }
    }

    private var liveIndicator: some View {
        HStack(spacing: 6) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .accessibilityHidden(true)
            Text("直播")
        }
        .themedFont(.footnote, weight: .semibold)
        .foregroundStyle(theme.colors.textSecondary)
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var progress: some View {
        let duration = source.duration
        let position = scrubber.displayedPosition(playerPosition: source.position)
        let upperBound = max(duration ?? 0, 1)
        VStack(spacing: 0) {
            ProgressSlider(
                value: min(max(0, position), upperBound),
                upperBound: upperBound,
                isEnabled: duration != nil && source.track != nil,
                tint: theme.colors.accent,
                accessibilityValue: { Self.spokenValue(position: $0, duration: duration) },
                onTouch: handleTouch,
                onAccessibilityStep: { adjust(by: $0, duration: duration) }
            )
            .frame(minHeight: 44)

            HStack {
                Text(NowPlayingTimeFormatter.string(from: position))
                Spacer(minLength: 8)
                Text(NowPlayingTimeFormatter.remaining(position: position, duration: duration))
            }
            .themedFont(.caption)
            .monospacedDigit()
            .foregroundStyle(theme.colors.textSecondary)
            .accessibilityHidden(true)
        }
    }

    private static func spokenValue(position: TimeInterval, duration: TimeInterval?) -> String {
        String(localized: "已播放 \(NowPlayingTimeFormatter.spoken(position))，共 \(NowPlayingTimeFormatter.spoken(duration))")
    }

    private func handleTouch(_ phase: ProgressSlider.TouchPhase) {
        switch phase {
        case .began(let value):
            accessibilityFlush?.cancel()
            scrubber.touchBegan(at: value)
        case .moved(let value):
            scrubber.touchMoved(to: value)
        case .ended(let value):
            commit(scrubber.touchEnded(at: value))
        case .cancelled(let value):
            commit(scrubber.touchCancelled(at: value))
        }
    }

    /// VoiceOver 调节一步（全长的 10%，同系统滑块），从当前显示的位置继续；返回新位置（滑块立刻读出）。
    private func adjust(by direction: Int, duration: TimeInterval?) -> TimeInterval? {
        guard let duration, duration > 0, source.track != nil else { return nil }
        let base = scrubber.displayedPosition(playerPosition: source.position)
        let target = min(max(0, base + Double(direction) * duration * 0.1), duration)
        scrubber.accessibilityAdjusted(to: target, now: ProcessInfo.processInfo.systemUptime)
        accessibilityFlush?.cancel()
        accessibilityFlush = Task { @MainActor in
            try? await Task.sleep(for: .seconds(ProgressScrubber.accessibilityCoalescingDelay + 0.02))
            guard !Task.isCancelled else { return }
            commit(scrubber.flushAccessibility(now: ProcessInfo.processInfo.systemUptime))
        }
        return target
    }

    private func commit(_ commit: ProgressScrubber.Commit?) {
        guard let commit, actions.isInteractive else { return }
        appEnvironment?.log.info(.player, "scrub commit (\(commit.reason.rawValue))")
        actions.seek(to: commit.target)
    }
}

/// 进度条的滑块（SEEK3）：包装 UISlider，按控件事件回报一次触摸的各阶段——按下（`.touchDown`）、移动（按下之后的 `.valueChanged`）、
/// 松手（`.touchUpInside` / `.touchUpOutside`）、被取消（`.touchCancel`）；VoiceOver 的上下轻扫走 `accessibilityIncrement/Decrement`，
/// 与触摸分开。SwiftUI `Slider` 只有 `onEditingChanged` 和取值绑定：松手与取消是同一个回调，也分不出 VoiceOver 调节和
/// 松手 / 被打断后才送到的值。触摸期间不让外层滚动视图的拖动手势开始，并经 `\.sliderTracking` 让常驻栏的 List 暂停滚动；
/// 触摸期间不按外部的值改滑块位置（不和手指抢）。外观同系统滑块，`tint` 是已播放部分的颜色。
struct ProgressSlider: UIViewRepresentable {
    enum TouchPhase: Equatable {
        case began(TimeInterval)
        case moved(TimeInterval)
        case ended(TimeInterval)
        case cancelled(TimeInterval)
    }

    var value: TimeInterval
    var upperBound: TimeInterval
    var isEnabled: Bool
    var tint: Color
    var accessibilityValue: (TimeInterval) -> String
    var onTouch: (TouchPhase) -> Void
    /// VoiceOver 调节（+1 / -1），返回新位置；nil 为不能调节。
    var onAccessibilityStep: (Int) -> TimeInterval?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TrackingSlider {
        let slider = TrackingSlider(frame: .zero)
        slider.isContinuous = true
        slider.minimumValue = 0
        slider.accessibilityLabel = String(localized: "播放进度")
        let coordinator = context.coordinator
        slider.addTarget(coordinator, action: #selector(Coordinator.touchDown(_:)), for: .touchDown)
        slider.addTarget(coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        slider.addTarget(coordinator, action: #selector(Coordinator.touchUp(_:)), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(coordinator, action: #selector(Coordinator.touchCancel(_:)), for: .touchCancel)
        slider.onAccessibilityStep = { [weak coordinator] direction in
            coordinator?.parent?.onAccessibilityStep(direction)
        }
        return slider
    }

    func updateUIView(_ slider: TrackingSlider, context: Context) {
        context.coordinator.parent = self
        context.coordinator.tracking = context.environment.sliderTracking
        slider.tintColor = UIColor(tint)
        slider.maximumValue = Float(upperBound)
        if !slider.isTouchActive {
            slider.value = Float(min(max(0, value), upperBound))
        }
        slider.accessibilityValueText = accessibilityValue
        slider.accessibilityValue = accessibilityValue(value)
        // 放在最后：触摸中被禁用会触发 `.touchCancel`（取消提交一次）。
        slider.isEnabled = isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TrackingSlider, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: max(uiView.intrinsicContentSize.height, 34))
    }

    static func dismantleUIView(_ slider: TrackingSlider, coordinator: Coordinator) {
        if slider.isTouchActive {
            slider.isTouchActive = false
            coordinator.parent?.onTouch(.cancelled(TimeInterval(slider.value)))
        }
        coordinator.setTracking(false)
    }

    final class Coordinator: NSObject {
        var parent: ProgressSlider?
        var tracking: SliderTrackingState?
        private var reportsTracking = false

        func setTracking(_ isTracking: Bool) {
            guard reportsTracking != isTracking else { return }
            reportsTracking = isTracking
            if isTracking { tracking?.begin() } else { tracking?.end() }
        }

        @objc func touchDown(_ slider: TrackingSlider) {
            slider.isTouchActive = true
            setTracking(true)
            parent?.onTouch(.began(TimeInterval(slider.value)))
        }

        @objc func valueChanged(_ slider: TrackingSlider) {
            guard slider.isTouchActive else { return }
            parent?.onTouch(.moved(TimeInterval(slider.value)))
        }

        @objc func touchUp(_ slider: TrackingSlider) {
            guard slider.isTouchActive else { return }
            slider.isTouchActive = false
            parent?.onTouch(.ended(TimeInterval(slider.value)))
            setTracking(false)
        }

        @objc func touchCancel(_ slider: TrackingSlider) {
            guard slider.isTouchActive else { return }
            slider.isTouchActive = false
            parent?.onTouch(.cancelled(TimeInterval(slider.value)))
            setTracking(false)
        }
    }
}

/// `ProgressSlider` 的 UISlider：记下是否在一次触摸中（按下到松手 / 取消），VoiceOver 调节交给回调并立刻更新取值与朗读值。
final class TrackingSlider: UISlider {
    var isTouchActive = false
    var onAccessibilityStep: ((Int) -> TimeInterval?)?
    var accessibilityValueText: ((TimeInterval) -> String)?

    /// 触摸在滑块上（或正在拖动）时，外层滚动视图（常驻栏 List、模板里的 ScrollView）的拖动手势不开始——横拖不被纵向滚动抢走。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer, let owner = gestureRecognizer.view, !owner.isDescendant(of: self),
           isTouchActive || bounds.contains(gestureRecognizer.location(in: self)) {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func accessibilityIncrement() { step(1) }
    override func accessibilityDecrement() { step(-1) }

    private func step(_ direction: Int) {
        guard let target = onAccessibilityStep?(direction) else { return }
        value = Float(target)
        accessibilityValue = accessibilityValueText?(target)
    }
}

/// “有滑块正在跟踪触摸”（SEEK3）：进度条、音量条按下时 `begin()`、松手或被取消时 `end()`（各自成对调用）。
/// 常驻栏单列的 List 在 `isActive` 期间 `scrollDisabled`，横拖滑块时不被列表的纵向滚动抢走。
@Observable
final class SliderTrackingState {
    private(set) var activeCount = 0
    var isActive: Bool { activeCount > 0 }

    func begin() { activeCount += 1 }
    func end() { activeCount = max(0, activeCount - 1) }
}

private nonisolated struct SliderTrackingKey: EnvironmentKey {
    static let defaultValue: SliderTrackingState? = nil
}

extension EnvironmentValues {
    /// 滑块跟踪状态（常驻栏单列设置，见 `SliderTrackingState`）；没有设置时滑块只靠自己挡住外层滚动手势。
    nonisolated var sliderTracking: SliderTrackingState? {
        get { self[SliderTrackingKey.self] }
        set { self[SliderTrackingKey.self] = newValue }
    }
}

/// 播放控制：随机 / 上一首 / 播放暂停 / 下一首 / 循环。放不下一行（大字号）时分两行。
/// 紧凑（`isCompact`，常驻栏单列用）：五个按钮等距排成一行、间距收窄（默认字号下约 254 pt，常驻栏内容宽 268 起放得下）；
/// 仍放不下时同样分两行。完整播放器（classic / vinyl）用常规形态。
struct NowPlayingTransportControls: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions
    var isCompact = false

    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .largeTitle) private var playIconSide: CGFloat = 34

    var body: some View {
        let state = MiniPlayerBarState(
            nowPlaying: source.track,
            status: source.status,
            queueCount: source.queue.count,
            currentIndex: source.currentIndex,
            repeatMode: source.repeatMode
        )
        ViewThatFits(in: .horizontal) {
            if isCompact {
                HStack(spacing: 0) {
                    shuffleButton(enabled: state != nil)
                    Spacer(minLength: 4)
                    previousButton(state)
                    Spacer(minLength: 4)
                    playPauseButton(state)
                    Spacer(minLength: 4)
                    nextButton(state)
                    Spacer(minLength: 4)
                    repeatButton(enabled: state != nil)
                }
            } else {
                HStack(spacing: 0) {
                    shuffleButton(enabled: state != nil)
                    Spacer(minLength: 8)
                    transport(state)
                    Spacer(minLength: 8)
                    repeatButton(enabled: state != nil)
                }
            }
            VStack(spacing: 12) {
                transport(state)
                HStack(spacing: 32) {
                    shuffleButton(enabled: state != nil)
                    repeatButton(enabled: state != nil)
                }
            }
        }
    }

    private func transport(_ state: MiniPlayerBarState?) -> some View {
        HStack(spacing: 20) {
            previousButton(state)
            playPauseButton(state)
            nextButton(state)
        }
    }

    private func previousButton(_ state: MiniPlayerBarState?) -> some View {
        Button {
            Task { await actions.skipToPrevious() }
        } label: {
            Label("上一首", systemImage: "backward.fill")
        }
        .buttonStyle(.themedIcon(.title2))
        .disabled(state == nil)
    }

    private func nextButton(_ state: MiniPlayerBarState?) -> some View {
        Button {
            Task { await actions.skipToNext() }
        } label: {
            Label("下一首", systemImage: "forward.fill")
        }
        .buttonStyle(.themedIcon(.title2))
        .disabled(!(state?.canSkipToNext ?? false))
    }

    private func playPauseButton(_ state: MiniPlayerBarState?) -> some View {
        let isLoading = source.status == .loading
        let title = state?.playPauseTitle ?? String(localized: "播放")
        let systemImage = state?.playPauseSystemImage ?? "play.fill"
        return Button {
            Task { await actions.togglePlayPause() }
        } label: {
            Label {
                Text(title)
            } icon: {
                Group {
                    if isLoading {
                        ProgressView()
                            .tint(theme.colors.onAccent)
                    } else {
                        Image(systemName: systemImage)
                    }
                }
                .frame(width: playIconSide, height: playIconSide)
            }
        }
        .buttonStyle(.themedIcon(.largeTitle, prominent: true))
        .disabled(state == nil)
        .accessibilityValue(isLoading ? Text("正在加载") : Text(""))
    }

    /// 电台不支持随机与重复（`QueueEditingPolicy`）：按钮禁用（变暗、不显示打开态）并在无障碍提示里说明。
    private func shuffleButton(enabled: Bool) -> some View {
        let policy = source.queuePolicy
        let allowed = policy.allows(.shuffle)
        let isOn = source.shuffle && allowed
        return NowPlayingModeButton(
            title: String(localized: "随机播放"),
            value: isOn ? String(localized: "已打开") : String(localized: "已关闭"),
            systemImage: "shuffle",
            isOn: isOn,
            unavailableHint: allowed ? nil : policy.playbackModesUnavailableHint
        ) {
            actions.toggleShuffle()
        }
        .disabled(!enabled || !allowed)
    }

    private func repeatButton(enabled: Bool) -> some View {
        let policy = source.queuePolicy
        let allowed = policy.allows(.repeatMode)
        let mode = allowed ? source.repeatMode : .off
        return NowPlayingModeButton(
            title: String(localized: "循环模式"),
            value: mode.nowPlayingTitle,
            systemImage: mode.nowPlayingSystemImage,
            isOn: mode != .off,
            unavailableHint: allowed ? nil : policy.playbackModesUnavailableHint
        ) {
            actions.cycleRepeat()
        }
        .disabled(!enabled || !allowed)
    }
}

/// 随机 / 循环这类开关按钮：打开时 accent 色加浅色圆底；VoiceOver 读名称 + 当前模式。
struct NowPlayingModeButton: View {
    let title: String
    /// 当前模式（如“已打开”）；标题本身已说明状态时（队列按钮）为 nil。
    var value: String?
    let systemImage: String
    let isOn: Bool
    /// 当前内容不支持这个模式时的说明（如“电台不支持随机和重复”），替代“轻点切换”；调用方同时禁用按钮。
    var unavailableHint: String? = nil
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(foreground)
                .frame(minWidth: 44, minHeight: 44)
                .background {
                    if isOn {
                        Circle().fill(theme.colors.accent.opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value ?? ""))
        .accessibilityHint(Text(unavailableHint ?? String(localized: "轻点切换")))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var foreground: Color {
        guard isEnabled else { return theme.colors.textSecondary.opacity(0.5) }
        return isOn ? theme.colors.accent : theme.colors.textSecondary
    }
}

/// 音量 + AirPlay。示例内容只画外观，不碰系统音量与输出设备。
/// - 默认一行：音量条（含两端小喇叭，让出 AirPlay 的宽度而缩短）+ 行尾的 AirPlay（全屏播放页各形态、常驻栏单列）；
/// - `isStacked`：AirPlay 在音量条下方单独一行居中（常驻栏折痕分区的下块）。
/// 对齐：音量条与 AirPlay 按钮都占 `rowHeight`（44 pt）高、垂直居中，并排时在同一条水平线上；
/// MPVolumeView 自己把滑块排在顶部，由 `CenteredVolumeView` 移到垂直中线（真机上原来滑块比喇叭和 AirPlay 偏上）。
/// 队列按钮另见 `NowPlayingQueueToggle`。
struct NowPlayingOutputControls: View {
    let isLive: Bool
    /// AirPlay 单独一行（常驻栏折痕分区的下块用）。
    var isStacked = false

    @Environment(\.theme) private var theme

    /// 音量条与 AirPlay 按钮共用的高度（也是点按区高度）。
    private static let rowHeight: CGFloat = 44

    var body: some View {
        if isStacked {
            VStack(spacing: 4) {
                volumeRow
                airPlayButton
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                volumeRow
                airPlayButton
            }
        }
    }

    private var volumeRow: some View {
        HStack(alignment: .center, spacing: 10) {
            speakerIcon("speaker.fill")
            volumeSlider
                .frame(maxWidth: .infinity)
            speakerIcon("speaker.wave.3.fill")
        }
        .frame(minHeight: Self.rowHeight)
    }

    private func speakerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var volumeSlider: some View {
        if isLive {
            SystemVolumeSlider(tint: theme.colors.accent)
                .frame(height: Self.rowHeight)
        } else {
            ProgressView(value: 0.6)
                .tint(theme.colors.textSecondary)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var airPlayButton: some View {
        if isLive {
            AirPlayRoutePicker(tint: theme.colors.textPrimary, activeTint: theme.colors.accent)
                .frame(width: Self.rowHeight, height: Self.rowHeight)
        } else {
            Image(systemName: "airplay.audio")
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(width: Self.rowHeight, height: Self.rowHeight)
                .accessibilityHidden(true)
        }
    }
}

/// 队列按钮（全屏播放页控件区下方，真机反馈 UI4）：点一下封面区换成队列，再点恢复封面（`NowPlayingRegionPlan`）。
/// 外观同随机 / 循环（打开时 accent 色加浅色圆底、`.isSelected`）；VoiceOver 读“播放队列” / “关闭播放队列”。
struct NowPlayingQueueToggle: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        NowPlayingModeButton(title: Self.title(isOn: isOn), systemImage: "list.bullet", isOn: isOn, action: action)
    }

    /// 无障碍标签：关闭时“播放队列”，打开时“关闭播放队列”。
    nonisolated static func title(isOn: Bool) -> String {
        isOn ? String(localized: "关闭播放队列") : String(localized: "播放队列")
    }
}

/// 队列面板（classic / vinyl 共用）：完整 `QueueView`（整块可滚动；点歌跳转、左滑删除、编辑拖动，电台按 `QueueEditingPolicy` 禁用）。
/// 不加卡片底色 / 阴影 / 边框（真机反馈 UI5）：队列行直接铺在播放页背景上，与常驻栏的无框队列一致；当前曲目仍是整行浅色高亮。
/// 队列打开时替换封面区；halfFold 次区够高时内嵌在控件下方。
struct NowPlayingQueuePanel: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions

    var body: some View {
        QueueView(source: source, actions: actions)
    }
}

/// 系统音量滑块：包装 `MPVolumeView`（`CenteredVolumeView`，滑块垂直居中）。音量由系统控制，App 不直接设置系统音量；模拟器上不显示滑块。
/// 按下 / 松手（含被取消）经 `\.sliderTracking` 回报，常驻栏的 List 拖动期间暂停滚动（SEEK3）。
struct SystemVolumeSlider: UIViewRepresentable {
    var tint: Color

    func makeCoordinator() -> ProgressSlider.Coordinator { ProgressSlider.Coordinator() }

    func makeUIView(context: Context) -> CenteredVolumeView {
        let view = CenteredVolumeView(frame: .zero)
        view.onTrackingChanged = { [weak coordinator = context.coordinator] isTracking in
            coordinator?.setTracking(isTracking)
        }
        // AirPlay 另用 AVRoutePickerView；`showsRouteButton` 已废弃，经 KVC 关闭，避免出现两个输出按钮。
        if view.responds(to: NSSelectorFromString("setShowsRouteButton:")) {
            view.setValue(false, forKey: "showsRouteButton")
        }
        view.tintColor = UIColor(tint)
        return view
    }

    func updateUIView(_ view: CenteredVolumeView, context: Context) {
        context.coordinator.tracking = context.environment.sliderTracking
        view.tintColor = UIColor(tint)
    }

    static func dismantleUIView(_ view: CenteredVolumeView, coordinator: ProgressSlider.Coordinator) {
        coordinator.setTracking(false)
    }
}

/// MPVolumeView 把滑块排在自身顶部、高度取滑块自己的（不随给定高度居中），放进 44 pt 的行里时滑块比两端喇叭和 AirPlay 偏上
/// （Duo 真机反馈）。这里把滑块移到垂直中线：系统按 `volumeSliderRect(forBounds:)` 排滑块时把这个矩形居中；
/// 没走这个方法时 `layoutSubviews` 兜底，把直接子视图里的滑块挪到中线（已居中时不动）。
/// 另外给系统滑块挂上按下 / 松手事件（`onTrackingChanged`），只挂一次。
final class CenteredVolumeView: MPVolumeView {
    var onTrackingChanged: ((Bool) -> Void)?
    private weak var observedSlider: UISlider?

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        var rect = super.volumeSliderRect(forBounds: bounds)
        rect.origin.y = bounds.midY - rect.height / 2
        return rect
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for case let slider as UISlider in subviews {
            if abs(slider.center.y - bounds.midY) > 0.5 {
                slider.center.y = bounds.midY
            }
            if slider !== observedSlider {
                observedSlider = slider
                slider.addTarget(self, action: #selector(trackingBegan), for: .touchDown)
                slider.addTarget(self, action: #selector(trackingEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
            }
        }
    }

    @objc private func trackingBegan() { onTrackingChanged?(true) }
    @objc private func trackingEnded() { onTrackingChanged?(false) }
}

/// AirPlay 输出选择：包装 `AVRoutePickerView`（系统的设备选择面板）。
struct AirPlayRoutePicker: UIViewRepresentable {
    var tint: Color
    var activeTint: Color

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView(frame: .zero)
        view.accessibilityLabel = String(localized: "选择播放设备")
        apply(to: view)
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: AVRoutePickerView) {
        view.tintColor = UIColor(tint)
        view.activeTintColor = UIColor(activeTint)
    }
}
