import Foundation
import MusicMateCore
import Testing
@testable import MusicMate

/// 假定位客户端：当前权限、申请后的权限、定位结果（或一直不返回直到被取消）都可设，记调用次数。
@MainActor
final class FakeLocationClient: LocationClient {
    var authorization: LocationAuthorization
    /// 还没决定过时，申请后变成的权限（模拟用户在授权框里的选择）。
    var authorizationAfterRequest: LocationAuthorization
    var fix: LocationFix
    /// 为 true 时定位一直不返回，直到所在任务被取消（测超时）。
    var hangs = false
    private(set) var authorizationRequests = 0
    private(set) var locationRequests = 0

    init(
        authorization: LocationAuthorization = .authorized,
        authorizationAfterRequest: LocationAuthorization = .authorized,
        fix: LocationFix = .located(WeatherCoordinate(latitude: 22.5431, longitude: 114.0579))
    ) {
        self.authorization = authorization
        self.authorizationAfterRequest = authorizationAfterRequest
        self.fix = fix
    }

    func requestWhenInUseAuthorization() async -> LocationAuthorization {
        authorizationRequests += 1
        if authorization == .notDetermined { authorization = authorizationAfterRequest }
        return authorization
    }

    func requestLocation() async -> LocationFix {
        locationRequests += 1
        if hangs {
            try? await Task.sleep(for: .seconds(30))
            return .failed(code: "cancelled")
        }
        return fix
    }
}

/// 位置来源（FR-WX-01、E2E-20）：当前位置授权与定位、权限被拒 / 定位失败退回手选城市、上一次手选城市的持久化、候选显示名。
@MainActor
struct WeatherLocationTests {
    private let fileStore = JSONFileStore(
        directory: URL.temporaryDirectory.appending(path: "WeatherLocationTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    )
    private let provider = FakeWeatherProvider()
    private let clock = WeatherTestClock(WeatherTestDates.date(2026, 11, 16, 12))
    private let shanghai = WeatherLocation(displayName: "上海", latitude: 31.2304, longitude: 121.4737)
    private let here = WeatherCoordinate(latitude: 22.5431, longitude: 114.0579)

    private func makeStore(client: FakeLocationClient, timeout: Duration = .seconds(5)) -> WeatherStore {
        let clock = clock
        return WeatherStore(
            provider: provider,
            store: fileStore,
            log: AppLog(),
            coordinateSource: CurrentLocationCoordinateSource(client: client, log: AppLog(), timeout: timeout),
            calendar: WeatherTestDates.calendar,
            now: { clock.now }
        )
    }

    // MARK: 当前位置

    @Test func grantedPermissionLocatesAndFetchesWeather() async throws {
        let client = FakeLocationClient(authorization: .notDetermined, authorizationAfterRequest: .authorized, fix: .located(here))
        let store = makeStore(client: client)
        await store.useCurrentLocation()
        let key = try #require(WeatherCachePolicy.locationKey(latitude: here.latitude, longitude: here.longitude))
        #expect(client.authorizationRequests == 1)
        #expect(client.locationRequests == 1)
        #expect(store.settings.location == .currentLocation)
        #expect(store.locationNotice == nil)
        #expect(store.isLocating == false)
        #expect(provider.requestedKeys == [key])
        #expect(store.snapshot?.locationKey == key)

        // 30 分钟内自动刷新：用上次定位的天气，不再定位、不请求。
        await store.refresh()
        #expect(client.locationRequests == 1)
        #expect(provider.snapshotCalls == 1)

        // 强制刷新：定位一次再取。
        await store.refresh(force: true)
        #expect(client.locationRequests == 2)
        #expect(provider.snapshotCalls == 2)
        #expect(client.authorizationRequests == 1)
    }

    @Test(arguments: [LocationAuthorization.denied, .restricted])
    func refusedPermissionFallsBackToLastManualCity(_ refused: LocationAuthorization) async {
        let client = FakeLocationClient(authorization: .notDetermined, authorizationAfterRequest: refused)
        let store = makeStore(client: client)
        store.setLocation(.manual(shanghai))
        await store.refresh()
        #expect(provider.snapshotCalls == 1)

        await store.useCurrentLocation()
        #expect(client.authorizationRequests == 1)
        #expect(client.locationRequests == 0)
        #expect(store.settings.location == .manual(shanghai))
        #expect(store.locationNotice == WeatherLocationNotice(reason: .permissionDenied, fellBackToManual: true))
        #expect(store.locationNotice?.suggestsSystemSettings == true)
        // 上海的天气还新鲜：直接显示，不再请求。
        #expect(store.snapshot?.locationKey == shanghai.cacheKey)
        #expect(provider.snapshotCalls == 1)
        #expect(store.isLocating == false)

        store.dismissLocationNotice()
        #expect(store.locationNotice == nil)
    }

    @Test func refusedPermissionWithoutManualCityFallsBackToNone() async {
        let client = FakeLocationClient(authorization: .denied)
        let store = makeStore(client: client)
        await store.useCurrentLocation()
        #expect(client.authorizationRequests == 0)
        #expect(store.settings.location == .none)
        #expect(store.locationNotice == WeatherLocationNotice(reason: .permissionDenied, fellBackToManual: false))
        #expect(store.state == .unavailable(.noLocation))
        #expect(provider.snapshotCalls == 0)
    }

    @Test func locationTimeoutCountsAsFailure() async {
        let client = FakeLocationClient(authorization: .authorized)
        client.hangs = true
        let store = makeStore(client: client, timeout: .milliseconds(50))
        store.setLocation(.manual(shanghai))
        await store.useCurrentLocation()
        #expect(client.locationRequests == 1)
        #expect(store.settings.location == .manual(shanghai))
        #expect(store.locationNotice == WeatherLocationNotice(reason: .locationFailed, fellBackToManual: true))
        #expect(store.locationNotice?.suggestsSystemSettings == false)
        #expect(provider.requestedKeys == [shanghai.cacheKey].compactMap { $0 })
    }

    @Test func sourceReportsTimeoutAndErrors() async {
        let client = FakeLocationClient(authorization: .authorized)
        client.hangs = true
        let source = CurrentLocationCoordinateSource(client: client, log: AppLog(), timeout: .milliseconds(50))
        #expect(await source.currentCoordinate(requestingAuthorization: false) == .failed(.timedOut))

        client.hangs = false
        client.fix = .failed(code: "kCLErrorDomain#0")
        #expect(await source.currentCoordinate(requestingAuthorization: false) == .failed(.failed(code: "kCLErrorDomain#0")))
        client.fix = .denied
        #expect(await source.currentCoordinate(requestingAuthorization: false) == .failed(.denied))
        client.fix = .located(here)
        #expect(await source.currentCoordinate(requestingAuthorization: false) == .located(here))
    }

    @Test func automaticRefreshNeverPromptsAndKeepsSettingOnTransientFailure() async {
        let client = FakeLocationClient(authorization: .notDetermined)
        let store = makeStore(client: client)
        store.setLocation(.currentLocation)
        await store.refresh()
        #expect(client.authorizationRequests == 0)
        #expect(client.locationRequests == 0)
        #expect(store.settings.location == .currentLocation)
        #expect(store.state == .unavailable(.noLocation))
        #expect(store.locationNotice == nil)

        // 有权限但这次定位失败：保持“使用当前位置”，不提示。
        client.authorization = .authorized
        client.fix = .failed(code: "kCLErrorDomain#0")
        await store.refresh()
        #expect(client.locationRequests == 1)
        #expect(store.settings.location == .currentLocation)
        #expect(store.state == .unavailable(.noLocation))
        #expect(store.locationNotice == nil)
        #expect(provider.snapshotCalls == 0)
    }

    @Test func revokedPermissionDuringRefreshFallsBack() async {
        let client = FakeLocationClient(authorization: .authorized, fix: .located(here))
        let store = makeStore(client: client)
        store.setLocation(.manual(shanghai))
        await store.useCurrentLocation()
        #expect(store.settings.location == .currentLocation)
        #expect(provider.snapshotCalls == 1)

        client.authorization = .denied
        await store.refresh(force: true)
        #expect(store.settings.location == .manual(shanghai))
        #expect(store.locationNotice == WeatherLocationNotice(reason: .permissionDenied, fellBackToManual: true))
        #expect(store.snapshot?.locationKey == shanghai.cacheKey)
        #expect(provider.snapshotCalls == 2)
    }

    @Test func choosingCityClearsNotice() async {
        let client = FakeLocationClient(authorization: .denied)
        let store = makeStore(client: client)
        await store.useCurrentLocation()
        #expect(store.locationNotice != nil)
        store.setLocation(.manual(shanghai))
        #expect(store.locationNotice == nil)
    }

    // MARK: 上一次手选的城市

    @Test func lastManualLocationPersists() {
        let store = makeStore(client: FakeLocationClient())
        store.setLocation(.manual(shanghai))
        store.setLocation(.currentLocation)
        #expect(store.settings.lastManualLocation == shanghai)

        let reloaded = makeStore(client: FakeLocationClient())
        #expect(reloaded.settings.location == .currentLocation)
        #expect(reloaded.settings.lastManualLocation == shanghai)
    }

    @Test func oldSettingsWithoutLastManualLocationDecode() throws {
        let manualJSON = #"{"location":{"manual":{"_0":{"displayName":"上海","latitude":31.2304,"longitude":121.4737}}},"recommendationUsesWeather":false}"#
        let manual = try JSONDecoder().decode(WeatherSettings.self, from: Data(manualJSON.utf8))
        #expect(manual.location == .manual(shanghai))
        #expect(manual.lastManualLocation == shanghai)
        #expect(manual.recommendationUsesWeather == false)

        let currentJSON = #"{"location":{"currentLocation":{}}}"#
        let current = try JSONDecoder().decode(WeatherSettings.self, from: Data(currentJSON.utf8))
        #expect(current.location == .currentLocation)
        #expect(current.lastManualLocation == nil)
        #expect(current.recommendationUsesWeather == true)

        let settings = WeatherSettings(location: .currentLocation, lastManualLocation: shanghai)
        #expect(try JSONDecoder().decode(WeatherSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    // MARK: 界面用的纯函数

    @Test func candidateDisplayNamePrefersCityName() {
        #expect(WeatherCityPickerView.displayName(cityName: "上海市", completionTitle: "浦东新区") == "上海市")
        #expect(WeatherCityPickerView.displayName(cityName: "  ", completionTitle: " 東京 ") == "東京")
        #expect(WeatherCityPickerView.displayName(cityName: nil, completionTitle: "Paris") == "Paris")
        #expect(WeatherCityPickerView.displayName(cityName: nil, completionTitle: " \n") == nil)
        #expect(WeatherCityPickerView.accessibilityLabel(title: "杭州市", subtitle: "浙江省") == "杭州市，浙江省")
        #expect(WeatherCityPickerView.accessibilityLabel(title: "杭州市", subtitle: "") == "杭州市")
    }

    @Test func locationSummaryText() {
        #expect(WeatherLocationSection.summary(for: .manual(shanghai)) == "手选城市：上海")
        #expect(WeatherLocationSection.summary(for: .currentLocation) == "使用当前位置")
        #expect(WeatherLocationSection.summary(for: .none) == "未设置")
    }
}
