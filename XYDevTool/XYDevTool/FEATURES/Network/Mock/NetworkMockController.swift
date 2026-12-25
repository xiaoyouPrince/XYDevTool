//
//  NetworkMockController.swift
//  XYDevTool
//

import AppKit
import Foundation

final class NetworkMockController: NSObject, ObservableObject, NSWindowDelegate {
    @Published var isRunning = false
    @Published var portText = "18080"
    @Published var routes: [MockRoute] = []
    @Published var accessLogs: [MockAccessLog] = []
    @Published var localIPs: [String] = []
    @Published var selectedIP: String = "127.0.0.1"
    @Published var lastError: String?
    @Published var statusText = "Mock 未启动"
    @Published private(set) var preferences = MockPreferences.empty
    
    private let server = MockHTTPServer()
    private let logger = Logger(category: "network_mock")
    private var routeMap: [String: MockRoute] = [:]
    private var latestRoots: [HistoryNode] = []
    private let maxLogs = 50
    /// 访问日志 body 快照上限，避免内存膨胀
    private let maxLogBodyBytes = 256 * 1024
    private let preferencesKey = "xydev.network.mockPreferences"
    
    /// 网络主窗关闭时回调（用于一并关掉文档/Mock 附属窗）
    var onHostWindowWillClose: (() -> Void)?
    /// 透传成功后写入历史
    var onPassthroughCapture: ((MockPassthroughCapture) -> Void)?
    /// 出站 Header 模板变量（P2）
    var variableValuesProvider: (() -> [String: String])?
    /// 抽变量写回（P2）
    var onExtractVariables: (([String: String]) -> Void)?
    
    var conflictCount: Int {
        routes.filter(\.isConflict).count
    }
    
    var enabledRouteCount: Int {
        routes.filter(\.isEnabled).count
    }
    
    var baseURL: String {
        let host = preferences.localhostOnly ? "127.0.0.1" : selectedIP
        return "http://\(host):\(normalizedPortString())"
    }
    
    var matchQuery: Bool { preferences.matchQuery }
    var localhostOnly: Bool { preferences.localhostOnly }
    var delayMS: Int { preferences.delayMS }
    var corsEnabled: Bool { preferences.corsEnabled }
    var assets: [MockAsset] { preferences.assets }
    var passthroughEnabled: Bool { preferences.passthroughEnabled }
    var upstreamBaseURL: String { preferences.upstreamBaseURL }
    var passthroughTimeoutMS: Int { preferences.passthroughTimeoutMS }
    var passthroughWriteBack: Bool { preferences.passthroughWriteBack }
    var passthroughSaveNon2xx: Bool { preferences.passthroughSaveNon2xx }
    var globalHitMode: MockRouteMode { preferences.resolvedGlobalHitMode }
    var routeModeOverrideCount: Int { preferences.routeModeOverrideCount }
    var extractRules: [MockExtractRule] { preferences.extractRules }
    var outboundHeaderTemplates: [String: String] { preferences.outboundHeaderTemplates }
    var routeVariantConfigs: [String: MockRouteVariantConfig] { preferences.routeVariantConfigs }
    
    var hitPolicySummary: String {
        let base = "命中默认：\(globalHitMode.label)"
        if routeModeOverrideCount > 0 {
            return "\(base)（\(routeModeOverrideCount) 条逐条覆盖）"
        }
        return base
    }
    
    override init() {
        super.init()
        preferences = loadPreferences()
    }
    
    func reloadRoutes(from roots: [HistoryNode]) {
        latestRoots = roots
        let built = MockRouteTable.build(from: roots, preferences: preferences)
        routes = built
        routeMap = Dictionary(uniqueKeysWithValues: built.map { ($0.routeKey, $0) })
        refreshStatusText()
        pushRuntimeSettings()
    }
    
    func refreshLocalIPs() {
        let ips = Self.localIPv4Addresses()
        localIPs = ips.isEmpty ? ["127.0.0.1"] : ips
        if preferences.localhostOnly {
            selectedIP = "127.0.0.1"
            return
        }
        if localIPs.contains(selectedIP) == false {
            selectedIP = localIPs.first(where: { $0 != "127.0.0.1" }) ?? localIPs[0]
        }
    }
    
    func start(with roots: [HistoryNode]) {
        lastError = nil
        refreshLocalIPs()
        reloadRoutes(from: roots)
        
        guard let port = UInt16(normalizedPortString()), port > 0 else {
            lastError = "端口无效"
            statusText = lastError ?? ""
            return
        }
        
        do {
            try server.start(
                port: port,
                localhostOnly: preferences.localhostOnly,
                settings: currentRuntimeSettings()
            ) { [weak self] request, respond in
                self?.handle(request: request, respond: respond)
            }
            isRunning = true
            refreshStatusText()
            logger.event(
                "mock.started",
                result: "success",
                fields: [
                    "port": String(port),
                    "routes": String(enabledRouteCount),
                    "localhostOnly": preferences.localhostOnly ? "1" : "0",
                    "passthrough": preferences.passthroughEnabled ? "1" : "0"
                ]
            )
        } catch {
            isRunning = false
            lastError = error.localizedDescription
            statusText = "启动失败：\(error.localizedDescription)"
            logger.event(
                "mock.started",
                result: "failure",
                fields: ["error": error.localizedDescription]
            )
        }
    }
    
    func stop() {
        guard isRunning || server.isRunning else { return }
        server.stop()
        isRunning = false
        statusText = "Mock 已停止"
        logger.event("mock.stopped", result: "success")
    }
    
    // MARK: - P2 settings
    
    func setMatchQuery(_ enabled: Bool) {
        preferences.matchQuery = enabled
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func setLocalhostOnly(_ enabled: Bool) {
        let wasRunning = isRunning
        if wasRunning {
            stop()
        }
        preferences.localhostOnly = enabled
        persistPreferences()
        refreshLocalIPs()
        if wasRunning {
            start(with: latestRoots)
        }
    }
    
    func setDelayMS(_ value: Int) {
        preferences.delayMS = max(0, min(value, 30_000))
        persistPreferences()
        pushRuntimeSettings()
    }
    
    func setCorsEnabled(_ enabled: Bool) {
        preferences.corsEnabled = enabled
        persistPreferences()
        pushRuntimeSettings()
    }
    
    func setPassthroughEnabled(_ enabled: Bool) {
        preferences.passthroughEnabled = enabled
        persistPreferences()
        refreshStatusText()
        objectWillChange.send()
    }
    
    func setUpstreamBaseURL(_ url: String) {
        preferences.upstreamBaseURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        persistPreferences()
        objectWillChange.send()
    }
    
    func setPassthroughTimeoutMS(_ value: Int) {
        preferences.passthroughTimeoutMS = max(1_000, min(value, 120_000))
        persistPreferences()
        objectWillChange.send()
    }
    
    func setPassthroughWriteBack(_ enabled: Bool) {
        preferences.passthroughWriteBack = enabled
        persistPreferences()
        objectWillChange.send()
    }
    
    func setPassthroughSaveNon2xx(_ enabled: Bool) {
        preferences.passthroughSaveNon2xx = enabled
        persistPreferences()
        objectWillChange.send()
    }
    
    func setRouteMode(_ route: MockRoute, mode: MockRouteMode) {
        // 与全局一致则清掉覆盖，避免「假覆盖」计数膨胀
        if mode == preferences.resolvedGlobalHitMode {
            preferences.routeModes.removeValue(forKey: route.routeKey)
        } else {
            preferences.routeModes[route.routeKey] = mode.rawValue
        }
        persistPreferences()
        objectWillChange.send()
    }
    
    func routeMode(for route: MockRoute) -> MockRouteMode {
        preferences.mode(for: route.routeKey)
    }
    
    /// 全局命中策略：已命中路由默认走缓存或透传；并清除逐条覆盖。
    func setGlobalHitMode(_ mode: MockRouteMode) {
        preferences.globalHitMode = mode.rawValue
        preferences.routeModes = [:]
        if mode == .passthrough {
            preferences.passthroughEnabled = true
        }
        persistPreferences()
        refreshStatusText()
        objectWillChange.send()
    }
    
    func setAllRoutesCache() {
        setGlobalHitMode(.cache)
    }
    
    func setAllRoutesPassthrough() {
        setGlobalHitMode(.passthrough)
    }
    
    func clearRouteModeOverrides() {
        preferences.routeModes = [:]
        persistPreferences()
        objectWillChange.send()
    }
    
    func upsertExtractRule(_ rule: MockExtractRule) {
        if let index = preferences.extractRules.firstIndex(where: { $0.id == rule.id }) {
            preferences.extractRules[index] = rule
        } else {
            preferences.extractRules.append(rule)
        }
        persistPreferences()
        objectWillChange.send()
    }
    
    func deleteExtractRule(id: UUID) {
        preferences.extractRules.removeAll { $0.id == id }
        persistPreferences()
        objectWillChange.send()
    }
    
    func setOutboundHeaderTemplates(_ templates: [String: String]) {
        preferences.outboundHeaderTemplates = templates
        persistPreferences()
        objectWillChange.send()
    }
    
    // MARK: - Route actions
    
    func setRouteEnabled(_ route: MockRoute, enabled: Bool) {
        if route.isAssetOnly, var asset = asset(forRouteKey: route.routeKey) {
            asset.enabled = enabled
            upsertAsset(asset)
            return
        }
        var disabled = preferences.disabledKeySet
        if enabled {
            disabled.remove(route.routeKey)
        } else {
            disabled.insert(route.routeKey)
        }
        preferences.disabledKeys = Array(disabled).sorted()
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func selectConflictWinner(routeKey: String, sourceId: String) {
        preferences.preferredSourceIds[routeKey] = sourceId
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func saveOverride(routeKey: String, override: MockRouteOverride) {
        preferences.overrides[routeKey] = override
        // 同步写入/更新资产，便于批量管理与导出
        if let parsed = MockRouteTable.parseRouteKey(routeKey) {
            upsertAsset(
                MockAsset(
                    id: asset(forRouteKey: routeKey)?.id ?? UUID(),
                    name: asset(forRouteKey: routeKey)?.name
                        ?? routes.first(where: { $0.routeKey == routeKey })?.sourceName
                        ?? "\(parsed.method) \(parsed.path)",
                    method: parsed.method,
                    path: parsed.path,
                    query: parsed.query,
                    enabled: true,
                    statusCode: override.statusCode,
                    contentType: override.contentType,
                    bodyText: override.bodyText
                )
            )
            return
        }
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func clearOverride(routeKey: String) {
        preferences.overrides.removeValue(forKey: routeKey)
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func override(for routeKey: String) -> MockRouteOverride? {
        preferences.overrides[routeKey]
    }
    
    // MARK: - Assets (P3)
    
    func asset(forRouteKey key: String) -> MockAsset? {
        preferences.assets.first { $0.routeKey(matchQuery: preferences.matchQuery) == key }
    }
    
    func upsertAsset(_ asset: MockAsset) {
        let key = asset.routeKey(matchQuery: preferences.matchQuery)
        if let index = preferences.assets.firstIndex(where: {
            $0.id == asset.id || $0.routeKey(matchQuery: preferences.matchQuery) == key
        }) {
            preferences.assets[index] = asset
        } else {
            preferences.assets.append(asset)
        }
        // 与旧 override 对齐，避免两套数据打架
        preferences.overrides[key] = MockRouteOverride(
            statusCode: asset.statusCode,
            bodyText: asset.bodyText,
            contentType: asset.contentType
        )
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func deleteAsset(id: UUID) {
        guard let asset = preferences.assets.first(where: { $0.id == id }) else { return }
        let key = asset.routeKey(matchQuery: preferences.matchQuery)
        preferences.assets.removeAll { $0.id == id }
        preferences.overrides.removeValue(forKey: key)
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func replaceAssets(_ assets: [MockAsset]) {
        preferences.assets = assets
        // 重建 overrides 映射
        var nextOverrides: [String: MockRouteOverride] = [:]
        for asset in assets {
            let key = asset.routeKey(matchQuery: preferences.matchQuery)
            nextOverrides[key] = MockRouteOverride(
                statusCode: asset.statusCode,
                bodyText: asset.bodyText,
                contentType: asset.contentType
            )
        }
        preferences.overrides = nextOverrides
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func addAsset(from route: MockRoute) {
        let response = baseResolvedResponse(for: route)
        let bodyText = String(data: response.body, encoding: .utf8) ?? "{}"
        upsertAsset(
            MockAsset(
                name: route.sourceName,
                method: route.method,
                path: route.path,
                query: route.query,
                enabled: true,
                statusCode: response.statusCode,
                contentType: response.contentType,
                bodyText: bodyText
            )
        )
    }
    
    // MARK: - Response variants
    
    func variantConfig(for routeKey: String) -> MockRouteVariantConfig? {
        preferences.routeVariantConfigs[routeKey]
    }
    
    func setVariantSelectMode(routeKey: String, mode: MockVariantSelectMode) {
        var config = preferences.routeVariantConfigs[routeKey]
            ?? MockRouteVariantConfig(routeKey: routeKey)
        config.mode = mode.rawValue
        preferences.routeVariantConfigs[routeKey] = config
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func setActiveVariant(routeKey: String, variantId: UUID) {
        guard var config = preferences.routeVariantConfigs[routeKey] else { return }
        config.activeVariantId = variantId
        preferences.routeVariantConfigs[routeKey] = config
        persistPreferences()
        objectWillChange.send()
    }
    
    func upsertVariant(routeKey: String, variant: MockResponseVariant, makeActive: Bool = false) {
        var config = preferences.routeVariantConfigs[routeKey]
            ?? MockRouteVariantConfig(routeKey: routeKey)
        if let index = config.variants.firstIndex(where: { $0.id == variant.id }) {
            config.variants[index] = variant
        } else {
            config.variants.append(variant)
        }
        if makeActive || config.activeVariantId == nil {
            config.activeVariantId = variant.id
        }
        preferences.routeVariantConfigs[routeKey] = config
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func deleteVariant(routeKey: String, variantId: UUID) {
        guard var config = preferences.routeVariantConfigs[routeKey] else { return }
        config.variants.removeAll { $0.id == variantId }
        if config.activeVariantId == variantId {
            config.activeVariantId = config.enabledVariants.first?.id ?? config.variants.first?.id
        }
        if config.variants.isEmpty {
            preferences.routeVariantConfigs.removeValue(forKey: routeKey)
        } else {
            preferences.routeVariantConfigs[routeKey] = config
        }
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    func clearVariants(routeKey: String) {
        preferences.routeVariantConfigs.removeValue(forKey: routeKey)
        persistPreferences()
        reloadRoutes(from: latestRoots)
    }
    
    /// 从当前（非变体）解析结果另存为一条变体。
    @discardableResult
    func addVariantFromCurrent(route: MockRoute, name: String? = nil) -> MockResponseVariant {
        let response = baseResolvedResponse(for: route)
        let bodyText = String(data: response.body, encoding: .utf8) ?? "{}"
        let existingCount = preferences.routeVariantConfigs[route.routeKey]?.variants.count ?? 0
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let variant = MockResponseVariant(
            name: trimmedName.isEmpty ? "场景 \(existingCount + 1)" : trimmedName,
            enabled: true,
            statusCode: response.statusCode,
            contentType: response.contentType,
            bodyText: bodyText
        )
        upsertVariant(routeKey: route.routeKey, variant: variant, makeActive: true)
        return variant
    }
    
    @discardableResult
    func duplicateVariant(routeKey: String, variantId: UUID) -> MockResponseVariant? {
        guard let config = preferences.routeVariantConfigs[routeKey],
              let source = config.variants.first(where: { $0.id == variantId }) else {
            return nil
        }
        let copy = MockResponseVariant(
            name: "\(source.name) 副本",
            enabled: source.enabled,
            statusCode: source.statusCode,
            contentType: source.contentType,
            bodyText: source.bodyText,
            matchConditions: source.matchConditions.map {
                MockVariantMatchCondition(jsonPath: $0.jsonPath, expectedValue: $0.expectedValue)
            },
            note: source.note
        )
        upsertVariant(routeKey: routeKey, variant: copy, makeActive: false)
        return copy
    }
    
    enum VariantPackImportMode {
        /// 覆盖包内出现的路由变体配置
        case replace
        /// 同名变体覆盖，其余追加；模式/当前以包为准
        case merge
    }
    
    /// 导出场景包：`routeKey == nil` 导出全部路由变体。
    func exportVariantPack(routeKey: String? = nil, to fileURL: URL) throws {
        let configs: [MockRouteVariantConfig]
        if let routeKey {
            guard let config = preferences.routeVariantConfigs[routeKey],
                  config.variants.isEmpty == false else {
                throw VariableResolveError(message: "当前路由尚无变体可导出")
            }
            configs = [config]
        } else {
            configs = preferences.routeVariantConfigs.values
                .filter { $0.variants.isEmpty == false }
                .sorted { $0.routeKey < $1.routeKey }
            guard configs.isEmpty == false else {
                throw VariableResolveError(message: "没有可导出的响应变体")
            }
        }
        let pack = MockVariantPackCodec.pack(
            from: configs,
            matchQuery: preferences.matchQuery
        )
        let data = try MockVariantPackCodec.encode(pack)
        try data.write(to: fileURL, options: .atomic)
        logger.event(
            "mock.variant_pack_export",
            result: "success",
            fields: ["routes": String(configs.count)]
        )
    }
    
    /// 导入人手可写的场景包；也可识别 Mock 资产包里的 `routeVariantConfigs`。
    @discardableResult
    func importVariantPack(
        from fileURL: URL,
        defaultRouteKey: String?,
        mode: VariantPackImportMode
    ) throws -> Int {
        let data = try Data(contentsOf: fileURL)
        return try importVariantPack(
            data: data,
            defaultRouteKey: defaultRouteKey,
            mode: mode
        )
    }
    
    @discardableResult
    func importVariantPack(
        data: Data,
        defaultRouteKey: String?,
        mode: VariantPackImportMode
    ) throws -> Int {
        let configs: [MockRouteVariantConfig]
        if let pack = try? MockVariantPackCodec.decode(from: data) {
            configs = try MockVariantPackCodec.configs(
                from: pack,
                defaultRouteKey: defaultRouteKey,
                matchQuery: preferences.matchQuery
            )
        } else if let bundle = try? JSONDecoder().decode(MockAssetBundle.self, from: data),
                  let imported = bundle.routeVariantConfigs,
                  imported.isEmpty == false {
            configs = imported
        } else {
            throw VariableResolveError(
                message: "无法识别场景包（需要 version + variants/routes，或含 routeVariantConfigs 的资产包）"
            )
        }
        
        for config in configs {
            switch mode {
            case .replace:
                preferences.routeVariantConfigs[config.routeKey] = config
            case .merge:
                if var existing = preferences.routeVariantConfigs[config.routeKey] {
                    existing.mode = config.mode
                    for variant in config.variants {
                        if let index = existing.variants.firstIndex(where: { $0.name == variant.name }) {
                            var kept = variant
                            kept.id = existing.variants[index].id
                            existing.variants[index] = kept
                        } else {
                            existing.variants.append(variant)
                        }
                    }
                    if let active = config.activeVariantId,
                       let name = config.variants.first(where: { $0.id == active })?.name,
                       let matched = existing.variants.first(where: { $0.name == name }) {
                        existing.activeVariantId = matched.id
                    } else if existing.activeVariantId == nil {
                        existing.activeVariantId = existing.variants.first?.id
                    }
                    preferences.routeVariantConfigs[config.routeKey] = existing
                } else {
                    preferences.routeVariantConfigs[config.routeKey] = config
                }
            }
        }
        
        persistPreferences()
        reloadRoutes(from: latestRoots)
        logger.event(
            "mock.variant_pack_import",
            result: "success",
            fields: [
                "routes": String(configs.count),
                "mode": mode == .replace ? "replace" : "merge"
            ]
        )
        return configs.count
    }
    
    func copyVariantPackTemplate(for route: MockRoute) {
        let pack = MockVariantPackCodec.sampleTemplate(method: route.method, path: route.path)
        guard let data = try? MockVariantPackCodec.encode(pack),
              let text = String(data: data, encoding: .utf8) else { return }
        copyToPasteboard(text)
    }
    
    /// 复制「提示词 + 模板」，方便喂给有项目上下文的 AI 生成可导入 JSON。
    func copyVariantPackAIPrompt(for route: MockRoute) {
        copyToPasteboard(
            MockVariantPackCodec.aiPrompt(method: route.method, path: route.path)
        )
    }
    
    func makeAssetBundle() -> MockAssetBundle {
        let formatter = ISO8601DateFormatter()
        let variantList = preferences.routeVariantConfigs.values.sorted { $0.routeKey < $1.routeKey }
        return MockAssetBundle(
            version: MockAssetBundle.currentVersion,
            exportedAt: formatter.string(from: Date()),
            settings: MockAssetBundleSettings(
                matchQuery: preferences.matchQuery,
                localhostOnly: preferences.localhostOnly,
                delayMS: preferences.delayMS,
                corsEnabled: preferences.corsEnabled
            ),
            assets: preferences.assets,
            routeVariantConfigs: variantList.isEmpty ? nil : variantList
        )
    }
    
    func exportAssets(to fileURL: URL) throws {
        let bundle = makeAssetBundle()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(bundle)
        try data.write(to: fileURL, options: .atomic)
        logger.event(
            "mock.assets_export",
            result: "success",
            fields: [
                "count": String(bundle.assets.count),
                "variants": String(bundle.routeVariantConfigs?.count ?? 0)
            ]
        )
    }
    
    enum AssetImportMode {
        case replace
        case merge
    }
    
    func importAssets(from fileURL: URL, mode: AssetImportMode, applySettings: Bool) throws {
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        let bundle = try decoder.decode(MockAssetBundle.self, from: data)
        guard bundle.version <= MockAssetBundle.currentVersion else {
            throw VariableResolveError(message: "不支持的 Mock 资产版本：\(bundle.version)")
        }
        
        switch mode {
        case .replace:
            preferences.assets = bundle.assets
            if let importedVariants = bundle.routeVariantConfigs {
                preferences.routeVariantConfigs = Dictionary(
                    uniqueKeysWithValues: importedVariants.map { ($0.routeKey, $0) }
                )
            }
        case .merge:
            for asset in bundle.assets {
                if let index = preferences.assets.firstIndex(where: {
                    $0.id == asset.id
                        || $0.routeKey(matchQuery: preferences.matchQuery)
                        == asset.routeKey(matchQuery: preferences.matchQuery)
                }) {
                    preferences.assets[index] = asset
                } else {
                    preferences.assets.append(asset)
                }
            }
            if let importedVariants = bundle.routeVariantConfigs {
                for config in importedVariants {
                    preferences.routeVariantConfigs[config.routeKey] = config
                }
            }
        }
        
        if applySettings, let settings = bundle.settings {
            if let matchQuery = settings.matchQuery {
                preferences.matchQuery = matchQuery
            }
            if let localhostOnly = settings.localhostOnly {
                preferences.localhostOnly = localhostOnly
            }
            if let delayMS = settings.delayMS {
                preferences.delayMS = max(0, min(delayMS, 30_000))
            }
            if let corsEnabled = settings.corsEnabled {
                preferences.corsEnabled = corsEnabled
            }
        }
        
        // sync overrides
        var nextOverrides = preferences.overrides
        for asset in preferences.assets {
            let key = asset.routeKey(matchQuery: preferences.matchQuery)
            nextOverrides[key] = MockRouteOverride(
                statusCode: asset.statusCode,
                bodyText: asset.bodyText,
                contentType: asset.contentType
            )
        }
        preferences.overrides = nextOverrides
        persistPreferences()
        refreshLocalIPs()
        reloadRoutes(from: latestRoots)
        pushRuntimeSettings()
        logger.event(
            "mock.assets_import",
            result: "success",
            fields: [
                "count": String(bundle.assets.count),
                "mode": mode == .replace ? "replace" : "merge"
            ]
        )
    }
    
    func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
    
    func copyBaseURL() {
        copyToPasteboard(baseURL)
    }
    
    func copyPath(for route: MockRoute) {
        copyToPasteboard(route.displayPath)
    }
    
    func copyFullURL(for route: MockRoute) {
        copyToPasteboard("\(baseURL)\(route.displayPath)")
    }
    
    func copyCurl(for route: MockRoute) {
        let url = "\(baseURL)\(route.displayPath)"
        let curl: String
        if route.method == "GET" {
            curl = "curl -X GET '\(url)'"
        } else {
            curl = "curl -X \(route.method) '\(url)' -H 'Content-Type: application/json' -d '{}'"
        }
        copyToPasteboard(curl)
    }
    
    // MARK: - NSWindowDelegate
    
    func windowWillClose(_ notification: Notification) {
        onHostWindowWillClose?()
        stop()
    }
    
    // MARK: - Private
    
    private func handle(
        request: MockHTTPServer.RequestInfo,
        respond: @escaping (Int, String, Data, String?) -> Void
    ) {
        let key = MockRouteTable.routeKey(
            method: request.method,
            path: request.path,
            query: preferences.matchQuery ? request.query : nil
        )
        let logPath = request.pathAndQuery
        
        let decision: (shouldPassthrough: Bool, route: MockRoute?, cacheLabel: String?) = DispatchQueue.main.sync {
            if let route = self.routeMap[key], route.isEnabled {
                let mode = self.preferences.mode(for: route.routeKey)
                if mode == .passthrough {
                    return (true, route, nil)
                }
                let response = self.resolvedResponse(for: route, requestBody: request.body)
                let hitLabel = response.hitLabel
                self.appendLog(
                    method: request.method,
                    path: logPath,
                    statusCode: response.statusCode,
                    hitName: hitLabel,
                    hint: nil,
                    contentType: response.contentType,
                    body: response.body
                )
                self.logger.event(
                    "mock.hit",
                    fields: [
                        "method": request.method,
                        "path": logPath,
                        "mode": "cache",
                        "status": String(response.statusCode),
                        "variant": response.variantName ?? ""
                    ]
                )
                respond(response.statusCode, response.contentType, response.body, hitLabel)
                return (false, route, hitLabel)
            }
            
            let canPassthrough = self.preferences.passthroughEnabled
                && self.preferences.upstreamBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            if canPassthrough {
                return (true, nil, nil)
            }
            
            let hint = self.missHint(method: request.method, path: request.path, query: request.query)
            var bodyObject: [String: Any] = [
                "error": "mock_not_found",
                "method": request.method,
                "path": request.path
            ]
            if let query = request.query {
                bodyObject["query"] = query
            }
            if let hint {
                bodyObject["hint"] = hint
            }
            let body = (try? JSONSerialization.data(withJSONObject: bodyObject))
                ?? Data(#"{"error":"mock_not_found"}"#.utf8)
            self.appendLog(
                method: request.method,
                path: logPath,
                statusCode: 404,
                hitName: nil,
                hint: hint,
                contentType: "application/json",
                body: body
            )
            self.logger.event(
                "mock.miss",
                fields: [
                    "method": request.method,
                    "path": logPath
                ]
            )
            respond(404, "application/json", body, nil)
            return (false, nil, nil)
        }
        
        guard decision.shouldPassthrough else { return }
        
        let variables = variableValuesProvider?() ?? [:]
        let templates = preferences.outboundHeaderTemplates
        let timeout = TimeInterval(preferences.passthroughTimeoutMS) / 1000.0
        let upstream = preferences.upstreamBaseURL
        let writeBack = preferences.passthroughWriteBack
        let saveNon2xx = preferences.passthroughSaveNon2xx
        let isMiss = decision.route == nil
        
        MockUpstreamClient.forward(
            request: request,
            upstreamBaseURL: upstream,
            timeout: timeout,
            headerTemplates: templates,
            variables: variables
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let upstreamResult):
                let label = isMiss ? "透传(新)" : "透传"
                DispatchQueue.main.async {
                    self.appendLog(
                        method: request.method,
                        path: logPath,
                        statusCode: upstreamResult.statusCode,
                        hitName: label,
                        hint: nil,
                        contentType: upstreamResult.contentType,
                        body: upstreamResult.body
                    )
                    self.logger.event(
                        "mock.passthrough",
                        result: "success",
                        fields: [
                            "method": request.method,
                            "path": logPath,
                            "status": String(upstreamResult.statusCode),
                            "miss": isMiss ? "1" : "0"
                        ]
                    )
                    self.applyExtractRules(
                        routeKey: key,
                        responseBody: upstreamResult.body
                    )
                    let shouldWrite = writeBack
                        && (saveNon2xx || (200..<300).contains(upstreamResult.statusCode))
                    if shouldWrite {
                        let capture = MockPassthroughCapture(
                            method: request.method,
                            path: request.path,
                            query: request.query,
                            requestHeaders: request.headers,
                            requestBody: request.body,
                            responseText: upstreamResult.storageResponseText,
                            statusCode: upstreamResult.statusCode
                        )
                        self.onPassthroughCapture?(capture)
                    }
                }
                respond(
                    upstreamResult.statusCode,
                    upstreamResult.contentType,
                    upstreamResult.body,
                    label
                )
            case .failure(let error):
                let message = error.localizedDescription
                let body = (try? JSONSerialization.data(withJSONObject: [
                    "error": "upstream_error",
                    "message": message
                ])) ?? Data(#"{"error":"upstream_error"}"#.utf8)
                DispatchQueue.main.async {
                    self.appendLog(
                        method: request.method,
                        path: logPath,
                        statusCode: 502,
                        hitName: nil,
                        hint: message,
                        contentType: "application/json",
                        body: body
                    )
                    self.logger.event(
                        "mock.passthrough",
                        result: "failure",
                        fields: [
                            "method": request.method,
                            "path": logPath,
                            "error": message
                        ]
                    )
                    self.lastError = "透传失败：\(message)"
                }
                respond(502, "application/json", body, nil)
            }
        }
    }
    
    private func applyExtractRules(routeKey: String, responseBody: Data) {
        guard preferences.extractRules.isEmpty == false,
              let json = try? JSONSerialization.jsonObject(with: responseBody) else {
            return
        }
        var updates: [String: String] = [:]
        for rule in preferences.extractRules where rule.enabled {
            if rule.routeKey.isEmpty == false, rule.routeKey != routeKey {
                continue
            }
            let value = MockUpstreamClient.value(atPath: rule.jsonPath, in: json)
            if let string = MockUpstreamClient.stringValue(value) {
                updates[rule.variableKey] = string
            }
        }
        guard updates.isEmpty == false else { return }
        onExtractVariables?(updates)
    }
    
    private struct ResolvedMockResponse {
        let statusCode: Int
        let contentType: String
        let body: Data
        let hitLabel: String
        let variantName: String?
    }
    
    /// 不含变体：资产 > 自定义 > 历史候选（用于另存变体，避免自引用）
    private func baseResolvedResponse(for route: MockRoute) -> (statusCode: Int, contentType: String, body: Data) {
        if let asset = asset(forRouteKey: route.routeKey), asset.enabled {
            let data = asset.bodyText.data(using: .utf8) ?? Data()
            return (asset.statusCode, asset.contentType, data)
        }
        if let override = preferences.overrides[route.routeKey] {
            let data = override.bodyText.data(using: .utf8) ?? Data()
            return (override.statusCode, override.contentType, data)
        }
        if let active = route.activeCandidate {
            return (active.statusCode, active.contentType, active.body)
        }
        return (200, "application/json", Data("{}".utf8))
    }
    
    private func resolvedResponse(
        for route: MockRoute,
        requestBody: Data? = nil
    ) -> ResolvedMockResponse {
        if let config = preferences.routeVariantConfigs[route.routeKey],
           let picked = MockVariantResolver.pick(config: config, requestBody: requestBody) {
            let data = picked.variant.bodyText.data(using: .utf8) ?? Data()
            return ResolvedMockResponse(
                statusCode: picked.variant.statusCode,
                contentType: picked.variant.contentType,
                body: MockResponseAssembler.compactJSONBodyIfNeeded(data),
                hitLabel: "\(picked.variant.name) (\(picked.label))",
                variantName: picked.variant.name
            )
        }
        
        let base = baseResolvedResponse(for: route)
        let hitLabel: String
        if route.hasAsset || asset(forRouteKey: route.routeKey) != nil {
            let assetName = asset(forRouteKey: route.routeKey)?.name ?? route.sourceName
            hitLabel = "\(assetName) (缓存)"
        } else if route.hasCustomOverride {
            hitLabel = "\(route.sourceName) (缓存·自定义)"
        } else {
            hitLabel = "\(route.sourceName) (缓存)"
        }
        return ResolvedMockResponse(
            statusCode: base.statusCode,
            contentType: base.contentType,
            body: MockResponseAssembler.compactJSONBodyIfNeeded(base.body),
            hitLabel: hitLabel,
            variantName: nil
        )
    }
    
    private func missHint(method: String, path: String, query: String?) -> String? {
        var hints: [String] = []
        
        let methodOthers = routes
            .filter { $0.path == path && $0.method != method && $0.isEnabled }
            .map(\.method)
        if methodOthers.isEmpty == false {
            hints.append("同 path 存在 \(methodOthers.sorted().joined(separator: "/")) 路由，当前是 \(method)")
        }
        
        if preferences.matchQuery {
            let sameMethodPath = routes.filter {
                $0.path == path && $0.method == method && $0.isEnabled
            }
            if sameMethodPath.isEmpty == false {
                let queries = sameMethodPath.compactMap(\.query)
                if queries.isEmpty == false {
                    hints.append("已启用 query 匹配；可试已登记的 query，或关闭「匹配 Query」")
                } else if query != nil {
                    hints.append("路由未带 query，但请求带了 query；可去掉 query 或关闭「匹配 Query」")
                }
            }
        }
        
        guard hints.isEmpty == false else { return nil }
        return hints.joined(separator: "；")
    }
    
    private func appendLog(
        method: String,
        path: String,
        statusCode: Int,
        hitName: String?,
        hint: String?,
        contentType: String? = nil,
        body: Data? = nil
    ) {
        let snapshot = makeLogBodySnapshot(body: body)
        let entry = MockAccessLog(
            method: method,
            path: path,
            statusCode: statusCode,
            hitName: hitName,
            hint: hint,
            contentType: contentType,
            bodyText: snapshot.text,
            bodyTruncated: snapshot.truncated
        )
        accessLogs.insert(entry, at: 0)
        if accessLogs.count > maxLogs {
            accessLogs = Array(accessLogs.prefix(maxLogs))
        }
    }
    
    private func makeLogBodySnapshot(body: Data?) -> (text: String?, truncated: Bool) {
        guard let body, body.isEmpty == false else {
            return (nil, false)
        }
        let truncated = body.count > maxLogBodyBytes
        let slice = truncated ? body.prefix(maxLogBodyBytes) : body
        if let text = String(data: Data(slice), encoding: .utf8) {
            return (text, truncated)
        }
        let encoded = Data(slice).base64EncodedString()
        let prefix = truncated ? "<binary truncated base64>\n" : "<binary base64>\n"
        return (prefix + encoded, truncated)
    }
    
    private func refreshStatusText() {
        guard isRunning else {
            if statusText.hasPrefix("启动失败") == false {
                statusText = "Mock 未启动"
            }
            return
        }
        var parts = ["Mock 运行中 · \(enabledRouteCount)/\(routes.count) 条路由"]
        parts.append("命中\(preferences.resolvedGlobalHitMode.label)")
        if preferences.passthroughEnabled {
            parts.append("未命中可透传")
        }
        if preferences.localhostOnly {
            parts.append("仅本机")
        }
        if preferences.delayMS > 0 {
            parts.append("延迟 \(preferences.delayMS)ms")
        }
        statusText = parts.joined(separator: " · ")
    }
    
    private func currentRuntimeSettings() -> MockHTTPServer.RuntimeSettings {
        MockHTTPServer.RuntimeSettings(
            delayMS: preferences.delayMS,
            corsEnabled: preferences.corsEnabled,
            matchQuery: preferences.matchQuery
        )
    }
    
    private func pushRuntimeSettings() {
        guard isRunning else { return }
        server.updateRuntimeSettings(currentRuntimeSettings())
    }
    
    private func normalizedPortString() -> String {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "18080" : trimmed
    }
    
    private func loadPreferences() -> MockPreferences {
        guard let data = UserDefaults.standard.data(forKey: preferencesKey),
              let decoded = try? JSONDecoder().decode(MockPreferences.self, from: data) else {
            return .empty
        }
        return decoded
    }
    
    private func persistPreferences() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        UserDefaults.standard.set(data, forKey: preferencesKey)
    }
    
    private static func localIPv4Addresses() -> [String] {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return ["127.0.0.1"]
        }
        defer { freeifaddrs(ifaddr) }
        
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let iface = pointer {
            defer { pointer = iface.pointee.ifa_next }
            
            guard let addr = iface.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostname)
            if ip.hasPrefix("169.254.") { continue }
            if addresses.contains(ip) == false {
                addresses.append(ip)
            }
        }
        
        if addresses.contains("127.0.0.1") == false {
            addresses.insert("127.0.0.1", at: 0)
        } else if let loopback = addresses.firstIndex(of: "127.0.0.1"), loopback != 0 {
            addresses.remove(at: loopback)
            addresses.insert("127.0.0.1", at: 0)
        }
        return addresses
    }
}
