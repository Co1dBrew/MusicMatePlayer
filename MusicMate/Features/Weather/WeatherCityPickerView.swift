import MapKit
import SwiftUI

/// 选择天气位置（sheet，FR-WX-01 位置）：顶部一行“使用当前位置”，下面搜索城市（`MKLocalSearchCompleter` 实时候选）。
///
/// 选中候选后用 `MKLocalSearch` 取坐标，显示名用城市名（没有就用候选标题，见 ``displayName(cityName:completionTitle:)``），
/// 存为手选城市、关闭并取天气。“使用当前位置”成功后关闭；没有权限或定位失败时留在这里显示提示（已退回手选城市）。
/// 用法：`.sheet(isPresented: $isPresented) { WeatherCityPickerView() }`（读环境里的 `WeatherStore`）。
struct WeatherCityPickerView: View {
    @Environment(WeatherStore.self) private var weather
    @Environment(AppEnvironment.self) private var env
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var search = WeatherCitySearch()
    @State private var query = ""

    private var isBusy: Bool { weather.isLocating || search.resolvingID != nil }

    var body: some View {
        NavigationStack {
            List {
                currentLocationSection
                resultsSection
            }
            .scrollContentBackground(.hidden)
            .themedBackground()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("搜索城市"))
            .onChange(of: query) { _, newValue in search.update(query: newValue) }
            .navigationTitle(Text("选择城市"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .multilineTextAlignment(.leading)
        .onAppear { search.log = env.log }
        .onDisappear {
            search.cancel()
            // 提示在这里显示过了，关闭后不再出现。
            weather.dismissLocationNotice()
        }
    }

    private var currentLocationSection: some View {
        Section {
            Button {
                Task { await useCurrentLocation() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "location.fill")
                        .foregroundStyle(theme.colors.accent)
                        .frame(minWidth: 28)
                        .accessibilityHidden(true)
                    Text("使用当前位置")
                        .themedFont(.body, weight: .medium)
                        .foregroundStyle(theme.colors.textPrimary)
                    Spacer(minLength: 8)
                    if weather.isLocating {
                        ProgressView()
                    } else if weather.settings.location == .currentLocation {
                        Image(systemName: "checkmark")
                            .foregroundStyle(theme.colors.accent)
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(isBusy)
            .accessibilityLabel(Text("使用当前位置"))
            .accessibilityValue(currentLocationValue)
            .accessibilityHint(Text("只取粗略位置，用来获取当地天气"))
            if let notice = weather.locationNotice {
                WeatherLocationNoticeView(notice: notice)
            }
        } footer: {
            Text("只取粗略位置；每次取天气时定位一次，不在后台定位。")
        }
        .themedListRowBackground()
    }

    private var currentLocationValue: Text {
        if weather.isLocating { return Text("正在定位") }
        return weather.settings.location == .currentLocation ? Text("已选择") : Text(verbatim: "")
    }

    private var resultsSection: some View {
        Section {
            if search.resolveFailed {
                messageRow(Text("无法取得这个地点的位置，请换一个试试。"), color: theme.colors.danger)
            }
            switch search.phase {
            case .idle:
                messageRow(Text("输入城市名搜索，例如“上海”。"))
            case .searching:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在搜索…")
                        .themedFont(.body)
                        .foregroundStyle(theme.colors.textSecondary)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
            case .results:
                ForEach(search.candidates) { candidate in
                    candidateRow(candidate)
                }
            case .noResults:
                messageRow(Text("没有找到相关城市，换个名字试试。"))
            case .failed:
                messageRow(Text("搜索失败，请检查网络后再试。"))
            }
        } header: {
            Text("城市")
        }
        .themedListRowBackground()
    }

    private func candidateRow(_ candidate: WeatherCitySearch.Candidate) -> some View {
        Button {
            Task { await choose(candidate) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: candidate.title)
                        .themedFont(.body, weight: .medium)
                        .foregroundStyle(theme.colors.textPrimary)
                    if !candidate.subtitle.isEmpty {
                        Text(verbatim: candidate.subtitle)
                            .themedFont(.footnote)
                            .foregroundStyle(theme.colors.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                if search.resolvingID == candidate.id {
                    ProgressView()
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(isBusy)
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel(title: candidate.title, subtitle: candidate.subtitle)))
        .accessibilityHint(Text("把天气位置设为这里"))
    }

    private func messageRow(_ text: Text, color: Color? = nil) -> some View {
        text
            .themedFont(.body)
            .foregroundStyle(color ?? theme.colors.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func useCurrentLocation() async {
        await weather.useCurrentLocation()
        if weather.settings.location == .currentLocation { dismiss() }
    }

    private func choose(_ candidate: WeatherCitySearch.Candidate) async {
        guard let location = await search.resolve(candidate) else { return }
        weather.setLocation(.manual(location))
        dismiss()
        await weather.refresh()
    }

    /// 选中候选后存下的显示名：地图条目的城市名（locality）优先，没有就用候选标题；去掉首尾空白，都为空时为 nil。
    nonisolated static func displayName(cityName: String?, completionTitle: String) -> String? {
        for name in [cityName, completionTitle] {
            if let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// 候选行的读屏文字：“标题，副标题”（没有副标题只读标题）。
    nonisolated static func accessibilityLabel(title: String, subtitle: String) -> String {
        subtitle.isEmpty ? title : title + "，" + subtitle
    }
}

/// 城市搜索（``WeatherCityPickerView`` 用）：`MKLocalSearchCompleter` 给实时候选（只要地址类结果，按城市 / 区县 / 省级过滤），
/// 选中后用 `MKLocalSearch` 取坐标与城市名。日志只记错误码，不记搜索词与城市名。
@Observable
final class WeatherCitySearch: NSObject, MKLocalSearchCompleterDelegate {
    nonisolated enum Phase: Sendable, Hashable {
        /// 还没输入。
        case idle
        /// 等候选。
        case searching
        case results
        case noResults
        /// 搜索出错（网络等）。
        case failed
    }

    struct Candidate: Identifiable, Hashable {
        let id: Int
        let title: String
        let subtitle: String
    }

    private(set) var phase: Phase = .idle
    private(set) var candidates: [Candidate] = []
    /// 正在取坐标的候选。
    private(set) var resolvingID: Int?
    /// 上一次选中的候选取不到坐标。
    private(set) var resolveFailed = false

    @ObservationIgnored var log: AppLog?
    private let completer = MKLocalSearchCompleter()
    @ObservationIgnored private var completions: [MKLocalSearchCompletion] = []
    @ObservationIgnored private var activeSearch: MKLocalSearch?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .address
        completer.addressFilter = MKAddressFilter(including: [.locality, .subLocality, .administrativeArea])
    }

    /// 搜索词变了（去掉首尾空白后为空时清空候选）。
    func update(query: String) {
        let fragment = query.trimmingCharacters(in: .whitespacesAndNewlines)
        resolveFailed = false
        guard !fragment.isEmpty else {
            completer.cancel()
            completer.queryFragment = ""
            completions = []
            candidates = []
            phase = .idle
            return
        }
        guard fragment != completer.queryFragment else { return }
        if candidates.isEmpty { phase = .searching }
        completer.queryFragment = fragment
    }

    /// 取候选的坐标与显示名；取不到时为 nil，并把 ``resolveFailed`` 置为 true。
    func resolve(_ candidate: Candidate) async -> WeatherLocation? {
        guard resolvingID == nil, candidate.id < completions.count else { return nil }
        let completion = completions[candidate.id]
        resolvingID = candidate.id
        resolveFailed = false
        defer {
            resolvingID = nil
            activeSearch = nil
        }
        let request = MKLocalSearch.Request(completion: completion)
        request.resultTypes = .address
        let search = MKLocalSearch(request: request)
        activeSearch = search
        let title = completion.title
        let outcome: (location: WeatherLocation?, errorCode: String?) = await withCheckedContinuation { continuation in
            search.start { response, error in
                guard let item = response?.mapItems.first else {
                    continuation.resume(returning: (nil, error.map { AppLog.code(of: $0) } ?? "noItems"))
                    return
                }
                let coordinate = item.location.coordinate
                let location = WeatherCityPickerView
                    .displayName(cityName: item.addressRepresentations?.cityName, completionTitle: title)
                    .map { WeatherLocation(displayName: $0, latitude: coordinate.latitude, longitude: coordinate.longitude) }
                    .flatMap { $0.cacheKey == nil ? nil : $0 }
                continuation.resume(returning: (location, location == nil ? "invalidItem" : nil))
            }
        }
        if outcome.location == nil {
            resolveFailed = true
            log?.error(.weather, "city resolve failed: \(outcome.errorCode ?? "unknown")")
        }
        return outcome.location
    }

    /// 关闭页面时停止搜索。
    func cancel() {
        completer.cancel()
        activeSearch?.cancel()
    }

    private func applyResults() {
        guard !completer.queryFragment.isEmpty else { return }
        completions = completer.results
        candidates = completions.enumerated().map { index, completion in
            Candidate(id: index, title: completion.title, subtitle: completion.subtitle)
        }
        phase = candidates.isEmpty ? .noResults : .results
    }

    private func applyFailure(notFound: Bool, code: String) {
        guard !completer.queryFragment.isEmpty else { return }
        completions = []
        candidates = []
        phase = notFound ? .noResults : .failed
        if !notFound { log?.error(.weather, "city search failed: \(code)") }
    }

    // MARK: MKLocalSearchCompleterDelegate（主线程回调；只取出可发送的值再回到主 actor）

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        Task { @MainActor [weak self] in self?.applyResults() }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) {
        let notFound = (error as? MKError)?.code == .placemarkNotFound
        let code = AppLog.code(of: error)
        Task { @MainActor [weak self] in self?.applyFailure(notFound: notFound, code: code) }
    }
}
