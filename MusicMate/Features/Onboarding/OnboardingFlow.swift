import Observation

/// 首启引导的状态机（界面见 `OnboardingView`）：说明权限用途 →“继续”请求授权 → 已授权即完成；
/// 拒绝 / 受限时停在说明页（去设置 / 暂不授权），在系统设置里打开权限、回到前台后自动完成。
@MainActor
@Observable
final class OnboardingFlow {
    enum Step: Hashable {
        /// 说明权限用途，只有“继续”一个按钮（随后弹系统授权框）。
        case intro
        /// 等待系统授权框的结果。
        case requesting
        /// 用户拒绝（或之前在设置里关掉了）：说明 + 去设置 + 暂不授权。
        case denied
        /// 受“屏幕使用时间”或设备管理限制：说明 + 去设置 + 暂不授权。
        case restricted
    }

    private(set) var step: Step = .intro
    /// 引导结束（已授权或暂不授权）。界面据此调用 `router.completeOnboarding()`。
    private(set) var isFinished = false

    /// “继续”：请求授权（未决定时弹系统授权框，已决定时直接返回结果）。
    func requestAccess(using auth: MusicAuthService) async {
        guard step != .requesting, !isFinished else { return }
        step = .requesting
        apply(await auth.request())
    }

    /// 授权状态变了（例如在系统设置里打开权限后回到前台）：只在拒绝 / 受限说明页上跟随。
    func authorizationDidChange(_ authorization: MusicAuthService.Authorization) {
        guard step == .denied || step == .restricted else { return }
        apply(authorization)
    }

    /// “暂不授权”：直接进入主界面（主题与设置可用；音乐页面显示权限空态）。
    func skip() {
        isFinished = true
    }

    /// 授权结果对应的下一步；nil 表示引导完成（已授权）。
    static func step(after authorization: MusicAuthService.Authorization) -> Step? {
        switch authorization {
        case .authorized: nil
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .intro
        }
    }

    private func apply(_ authorization: MusicAuthService.Authorization) {
        if let next = Self.step(after: authorization) {
            step = next
        } else {
            isFinished = true
        }
    }
}
