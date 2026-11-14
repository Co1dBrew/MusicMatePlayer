import AVKit
import MediaPlayer
import MusicMateCore
import SwiftUI

// 正在播放页的控件（各模板复用）。数据经 `NowPlayingSource`（每个控件只读自己用到的属性），命令经 `NowPlayingActions`。

/// 顶栏：关闭 + 标题。示例内容（`onClose == nil`）时关闭按钮只做外观。
struct NowPlayingTopBar: View {
    let onClose: (() -> Void)?

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button {
                onClose?()
            } label: {
                Label("关闭", systemImage: "chevron.down")
            }
            .buttonStyle(.themedIcon(.title3))
            .allowsHitTesting(onClose != nil)
            .accessibilityHidden(onClose == nil)
            .accessibilityHint(Text("收起播放页"))

            Spacer(minLength: 0)
            Text("正在播放")
                .themedFont(.subheadline, weight: .semibold)
                .foregroundStyle(theme.colors.textSecondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            // 与关闭按钮对称，让标题居中。
            Color.clear
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
    }
}

/// 曲目信息（标题、艺人、专辑）+ 状态提示；没有曲目时为空态说明。
struct NowPlayingTrackInfo: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions
    var alignment: HorizontalAlignment = .center

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let lineLimit: Int? = dynamicTypeSize.isAccessibilitySize ? nil : 2
        VStack(alignment: alignment, spacing: 4) {
            NowPlayingStationTag(policy: source.queuePolicy)
            if let track = source.track {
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
                    .foregroundStyle(theme.colors.accent)
                }
            }
            .themedFont(.footnote)
            .foregroundStyle(theme.colors.textSecondary)
            .accessibilityElement(children: .contain)
        }
    }
}

/// 进度条：拖动时只更新本地显示，松手才 `seek`（`ProgressScrubber`）；VoiceOver 可上下轻扫调节；时长未知时显示 `--:--` 且不可拖动。
/// 直播电台（`source.station?.isLive`）没有可用的进度：不显示进度条与剩余时间（也就不能拖动 / 调节），只标“直播”。
struct NowPlayingProgressBar: View {
    let source: NowPlayingSource
    let actions: NowPlayingActions

    @Environment(\.theme) private var theme
    @State private var scrubber = ProgressScrubber()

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
            Slider(
                value: Binding<TimeInterval>(
                    get: { min(max(0, position), upperBound) },
                    set: { value in
                        if let target = scrubber.valueChanged(to: value) {
                            actions.seek(to: target)
                        }
                    }
                ),
                in: 0...upperBound,
                onEditingChanged: { isEditing in
                    if let target = scrubber.editingChanged(isEditing, currentPosition: position) {
                        actions.seek(to: target)
                    }
                }
            )
            .tint(theme.colors.accent)
            .frame(minHeight: 44)
            .disabled(duration == nil || source.track == nil)
            .accessibilityLabel(Text("播放进度"))
            .accessibilityValue(Text("已播放 \(NowPlayingTimeFormatter.spoken(position))，共 \(NowPlayingTimeFormatter.spoken(duration))"))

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
    let value: String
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
        .accessibilityValue(Text(value))
        .accessibilityHint(Text(unavailableHint ?? String(localized: "轻点切换")))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var foreground: Color {
        guard isEnabled else { return theme.colors.textSecondary.opacity(0.5) }
        return isOn ? theme.colors.accent : theme.colors.textSecondary
    }
}

/// 底部：系统音量 + AirPlay（+ 需要时的队列按钮）。示例内容只画外观，不碰系统音量与输出设备。
struct NowPlayingOutputControls: View {
    let isLive: Bool
    /// 打开队列（sheet）；队列内嵌在页面里时为 nil。
    var onShowQueue: (() -> Void)?
    /// 紧凑：AirPlay（与队列按钮）并到音量条同一行，整块一行高（常驻栏用，见 `DockedPanelSizing`）。
    var isCompact = false

    @Environment(\.theme) private var theme

    var body: some View {
        if isCompact {
            HStack(spacing: 10) {
                volumeRow
                airPlayButton
                queueButton
            }
        } else {
            VStack(spacing: 4) {
                volumeRow
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    airPlayButton
                    Spacer(minLength: 0)
                    if onShowQueue != nil {
                        queueButton
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            speakerIcon("speaker.fill")
            volumeSlider
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
            speakerIcon("speaker.wave.3.fill")
        }
    }

    @ViewBuilder
    private var queueButton: some View {
        if let onShowQueue {
            Button(action: onShowQueue) {
                Label("播放队列", systemImage: "list.bullet")
            }
            .buttonStyle(.themedIcon(.title3))
        }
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
                .frame(height: 34)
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
                .frame(width: 44, height: 44)
        } else {
            Image(systemName: "airplay.audio")
                .themedFont(.title3, weight: .semibold)
                .foregroundStyle(theme.colors.textPrimary)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
    }
}

/// 系统音量滑块：包装 `MPVolumeView`。音量由系统控制，App 不直接设置系统音量；模拟器上不显示滑块。
struct SystemVolumeSlider: UIViewRepresentable {
    var tint: Color

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        // AirPlay 另用 AVRoutePickerView；`showsRouteButton` 已废弃，经 KVC 关闭，避免出现两个输出按钮。
        if view.responds(to: NSSelectorFromString("setShowsRouteButton:")) {
            view.setValue(false, forKey: "showsRouteButton")
        }
        view.tintColor = UIColor(tint)
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        view.tintColor = UIColor(tint)
    }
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
