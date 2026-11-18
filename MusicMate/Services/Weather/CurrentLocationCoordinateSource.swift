import CoreLocation
import Foundation

/// 定位权限（``LocationClient``）。系统定位服务整体关闭时 CoreLocation 也报 `denied`。
nonisolated enum LocationAuthorization: Sendable, Hashable {
    case notDetermined
    case denied
    /// 受限（家长控制、设备管理）。
    case restricted
    /// “使用 App 期间”（或更高）。
    case authorized

    /// 写日志用。
    var logName: String {
        switch self {
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .restricted: "restricted"
        case .authorized: "authorized"
        }
    }
}

/// 一次定位的结果（``LocationClient/requestLocation()``）。
nonisolated enum LocationFix: Sendable, Hashable {
    case located(WeatherCoordinate)
    /// 定位时发现没有权限（`CLError.denied`）。
    case denied
    /// 定位失败或被取消；`code` 只写日志。
    case failed(code: String)
}

/// 定位与授权的薄封装：``CoreLocationClient`` 接 CoreLocation，单测用假实现。
@MainActor
protocol LocationClient: AnyObject {
    /// 当前权限（只读，不弹授权框）。
    var authorization: LocationAuthorization { get }
    /// 申请“使用 App 期间”的权限（系统授权框），返回用户选择后的权限；已经决定过时直接返回当前权限。
    func requestWhenInUseAuthorization() async -> LocationAuthorization
    /// 定位一次。所在任务被取消时停止定位并返回 `.failed`。
    func requestLocation() async -> LocationFix
}

/// “使用当前位置”的坐标来源（FR-WX-01 位置；`AppEnvironment` 赋给 ``WeatherStore/coordinateSource``）。
///
/// - 只有 `requestingAuthorization` 为 true（用户点了“使用当前位置”）且还没决定过权限时，才申请“使用 App 期间”的权限；
///   自动刷新不弹授权框，按 `.notDetermined` 失败。
/// - 每次调用定位一次（粗略精度），`timeout`（默认 10 秒）内没有结果按超时失败；不在后台持续定位。
/// - 日志（`weather`）只记授权结果与错误码，不记坐标。
final class CurrentLocationCoordinateSource: WeatherCoordinateSource {
    private let client: any LocationClient
    private let log: AppLog
    private let timeout: Duration

    init(client: any LocationClient, log: AppLog, timeout: Duration = .seconds(10)) {
        self.client = client
        self.log = log
        self.timeout = timeout
    }

    var isAuthorized: Bool { client.authorization == .authorized }

    func currentCoordinate(requestingAuthorization: Bool) async -> WeatherCoordinateResult {
        var authorization = client.authorization
        if authorization == .notDetermined, requestingAuthorization {
            authorization = await client.requestWhenInUseAuthorization()
            log.info(.weather, "location authorization: \(authorization.logName)")
        }
        switch authorization {
        case .notDetermined: return .failed(.notDetermined)
        case .denied: return .failed(.denied)
        case .restricted: return .failed(.restricted)
        case .authorized: break
        }
        let result = await locateOnce()
        switch result {
        case .located: log.info(.weather, "location fix ok")
        case let .failed(failure): log.error(.weather, "location fix failed: \(failure.logCode)")
        }
        return result
    }

    /// 定位一次，超时就取消（客户端随之停止定位）。
    private func locateOnce() async -> WeatherCoordinateResult {
        let client = client
        let timeout = timeout
        let fixTask = Task { await client.requestLocation() }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            fixTask.cancel()
        }
        let fix = await fixTask.value
        timer.cancel()
        switch fix {
        case let .located(coordinate): return .located(coordinate)
        case .denied: return .failed(.denied)
        case let .failed(code): return .failed(fixTask.isCancelled ? .timedOut : .failed(code: code))
        }
    }
}

/// ``LocationClient`` 的 CoreLocation 实现。
///
/// `CLLocationManager` 第一次用到时才在主线程创建（回调也在主线程；单测宿主不会走到这里）；
/// 精度 `kCLLocationAccuracyReduced`，只申请“使用 App 期间”，用 `requestLocation()` 单次定位，不持续定位。
final class CoreLocationClient: NSObject, LocationClient, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var authorizationWaiters: [CheckedContinuation<LocationAuthorization, Never>] = []
    private var locationWaiters: [CheckedContinuation<LocationFix, Never>] = []

    var authorization: LocationAuthorization {
        LocationAuthorization(locationManager().authorizationStatus)
    }

    func requestWhenInUseAuthorization() async -> LocationAuthorization {
        let manager = locationManager()
        let current = LocationAuthorization(manager.authorizationStatus)
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            if authorizationWaiters.count == 1 { manager.requestWhenInUseAuthorization() }
        }
    }

    func requestLocation() async -> LocationFix {
        let manager = locationManager()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                locationWaiters.append(continuation)
                if locationWaiters.count == 1 { manager.requestLocation() }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finishLocation(.failed(code: "cancelled"), stopping: true) }
        }
    }

    private func locationManager() -> CLLocationManager {
        if let manager { return manager }
        let created = CLLocationManager()
        created.desiredAccuracy = kCLLocationAccuracyReduced
        created.delegate = self
        manager = created
        return created
    }

    private func authorizationChanged(_ authorization: LocationAuthorization) {
        // 创建 manager 时也会回调一次（还没决定过时是 notDetermined），只在用户做了选择后放行等待者。
        guard authorization != .notDetermined, !authorizationWaiters.isEmpty else { return }
        let waiters = authorizationWaiters
        authorizationWaiters = []
        for waiter in waiters { waiter.resume(returning: authorization) }
    }

    private func finishLocation(_ fix: LocationFix, stopping: Bool) {
        guard !locationWaiters.isEmpty else { return }
        if stopping { manager?.stopUpdatingLocation() }
        let waiters = locationWaiters
        locationWaiters = []
        for waiter in waiters { waiter.resume(returning: fix) }
    }

    // MARK: CLLocationManagerDelegate（在创建 manager 的主线程回调；只取出可发送的值再回到主 actor）

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorization = LocationAuthorization(manager.authorizationStatus)
        Task { @MainActor [weak self] in self?.authorizationChanged(authorization) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let fix = LocationFix.located(WeatherCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude))
        Task { @MainActor [weak self] in self?.finishLocation(fix, stopping: false) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let fix: LocationFix = (error as? CLError)?.code == .denied ? .denied : .failed(code: AppLog.code(of: error))
        Task { @MainActor [weak self] in self?.finishLocation(fix, stopping: false) }
    }
}

private extension LocationAuthorization {
    nonisolated init(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorizedAlways, .authorizedWhenInUse: self = .authorized
        @unknown default: self = .denied
        }
    }
}
