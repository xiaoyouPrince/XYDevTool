//
//  PanelMockView.swift
//  XYDevTool
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PanelMockView: View {
    @EnvironmentObject private var dataModel: NetworkDataModel
    @ObservedObject var mock: NetworkMockController
    
    @State private var conflictRoute: MockRoute?
    @State private var overrideRoute: MockRoute?
    @State private var variantsRoute: MockRoute?
    @State private var inspectedLog: MockAccessLog?
    @State private var showAssets = false
    @State private var showPassthroughExtras = false
    @State private var editingExtractRule: MockExtractRule?
    @State private var headerTemplateDraft = ""
    @State private var routeModeFilter: MockRouteModeFilter = .all
    @State private var routeSearchText = ""
    @State private var routeListHeight: CGFloat = 200
    @State private var logListHeight: CGFloat = 200
    @State private var splitDragStart: (route: CGFloat, log: CGFloat)?
    
    private let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    
    private var filteredRoutes: [MockRoute] {
        mock.routes.filter { route in
            switch routeModeFilter {
            case .all:
                break
            case .cache:
                if mock.routeMode(for: route) != .cache { return false }
            case .passthrough:
                if mock.routeMode(for: route) != .passthrough { return false }
            }
            let keyword = routeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard keyword.isEmpty == false else { return true }
            let haystack = "\(route.method) \(route.displayPath) \(route.sourceName)".lowercased()
            return haystack.contains(keyword.lowercased())
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            configRow
            passthroughSection
            warning
            routeSummary
            splitHandle
            logSection
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            mock.refreshLocalIPs()
            mock.reloadRoutes(from: dataModel.historyRoots)
        }
        .sheet(item: $conflictRoute) { route in
            MockConflictSheet(route: route, mock: mock)
        }
        .sheet(item: $overrideRoute) { route in
            MockOverrideSheet(route: route, mock: mock)
        }
        .sheet(item: $variantsRoute) { route in
            MockVariantsSheet(route: route, mock: mock)
        }
        .sheet(item: $inspectedLog) { log in
            MockAccessLogDetailSheet(log: log, timeFormatter: timeFormatter)
        }
        .sheet(isPresented: $showAssets) {
            PanelMockAssetsView(mock: mock)
        }
    }
    
    private var splitHandle: some View {
        HStack {
            Spacer()
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 36, height: 4)
            Spacer()
        }
        .frame(height: 10)
        .contentShape(Rectangle())
        .help("拖拽调整路由与日志高度")
        // 使用全局坐标，避免分隔条随布局移动时本地 translation 反馈抖动；
        // 两侧用同一 delta，总高度不变，避免触顶/触底时一增一减不同步。
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if splitDragStart == nil {
                        splitDragStart = (routeListHeight, logListHeight)
                    }
                    guard let start = splitDragStart else { return }
                    var delta = value.translation.height
                    delta = min(max(delta, 120 - start.route), 420 - start.route)
                    delta = min(max(delta, start.log - 480), start.log - 120)
                    routeListHeight = start.route + delta
                    logListHeight = start.log - delta
                }
                .onEnded { _ in
                    splitDragStart = nil
                }
        )
    }
    
    private var header: some View {
        HStack {
            Text("Mock 服务")
                .font(.title2.bold())
            Button("资产…") {
                showAssets = true
            }
            if mock.assets.isEmpty == false {
                Text("\(mock.assets.count)")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.15))
                    .clipShape(Capsule())
            }
            Spacer()
            Text(mock.statusText)
                .foregroundStyle(mock.isRunning ? Color.green : Color.secondary)
                .font(.caption)
        }
    }
    
    private var configRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("端口")
                TextField("18080", text: $mock.portText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .disabled(mock.isRunning)
                
                Text("局域网 IP")
                Picker("", selection: $mock.selectedIP) {
                    ForEach(mock.localIPs, id: \.self) { ip in
                        Text(ip).tag(ip)
                    }
                }
                .frame(width: 160)
                .disabled(mock.localIPs.isEmpty || mock.localhostOnly)
                
                Button("刷新 IP") {
                    mock.refreshLocalIPs()
                }
                .disabled(mock.localhostOnly)
                
                Spacer()
                
                if mock.isRunning {
                    Button("停止") {
                        mock.stop()
                    }
                    .keyboardShortcut(.cancelAction)
                } else {
                    Button("启动") {
                        mock.start(with: dataModel.historyRoots)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            
            HStack(spacing: 8) {
                Text("Base URL")
                    .foregroundStyle(.secondary)
                Text(mock.baseURL)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                Button("复制") {
                    mock.copyBaseURL()
                }
                Spacer()
            }
            
            HStack(spacing: 16) {
                Toggle("匹配 Query", isOn: Binding(
                    get: { mock.matchQuery },
                    set: { mock.setMatchQuery($0) }
                ))
                .toggleStyle(.checkbox)
                .help("开启后 Method+Path+Query 才算命中；关闭则忽略 query")
                
                Toggle("仅本机", isOn: Binding(
                    get: { mock.localhostOnly },
                    set: { mock.setLocalhostOnly($0) }
                ))
                .toggleStyle(.checkbox)
                .help("只监听 127.0.0.1，局域网不可访问；切换时若正在运行会自动重启")
                
                Toggle("CORS", isOn: Binding(
                    get: { mock.corsEnabled },
                    set: { mock.setCorsEnabled($0) }
                ))
                .toggleStyle(.checkbox)
                .help("是否返回 Access-Control-Allow-Origin: *")
                
                HStack(spacing: 4) {
                    Text("延迟")
                    TextField(
                        "0",
                        text: Binding(
                            get: { String(mock.delayMS) },
                            set: { mock.setDelayMS(Int($0) ?? 0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    Text("ms")
                        .foregroundStyle(.secondary)
                }
                .help("响应前额外等待，上限 30000ms")
                
                Spacer()
            }
            .font(.caption)
            
            if let error = mock.lastError, error.isEmpty == false {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.caption)
            }
        }
    }
    
    private var passthroughSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle("透传", isOn: Binding(
                    get: { mock.passthroughEnabled },
                    set: { mock.setPassthroughEnabled($0) }
                ))
                .toggleStyle(.checkbox)
                .help("开启后：未命中路由将转发到上游并写入历史；已命中默认仍走缓存，可在路由行改为透传")
                
                Text("上游")
                    .foregroundStyle(.secondary)
                TextField(
                    "https://api.example.com",
                    text: Binding(
                        get: { mock.upstreamBaseURL },
                        set: { mock.setUpstreamBaseURL($0) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 220)
                
                HStack(spacing: 4) {
                    Text("超时")
                    TextField(
                        "20000",
                        text: Binding(
                            get: { String(mock.passthroughTimeoutMS) },
                            set: { mock.setPassthroughTimeoutMS(Int($0) ?? 20_000) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    Text("ms")
                        .foregroundStyle(.secondary)
                }
                
                Spacer()
                
                Button(showPassthroughExtras ? "收起高级" : "高级…") {
                    showPassthroughExtras.toggle()
                    if showPassthroughExtras {
                        headerTemplateDraft = mock.outboundHeaderTemplates
                            .map { "\($0.key)=\($0.value)" }
                            .sorted()
                            .joined(separator: "\n")
                    }
                }
                .font(.caption)
            }
            .font(.caption)
            
            HStack(spacing: 12) {
                Text("命中策略")
                    .foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { mock.globalHitMode },
                    set: { mock.setGlobalHitMode($0) }
                )) {
                    ForEach(MockRouteMode.allCases) { mode in
                        Text(mode == .cache ? "全部缓存" : "全部透传").tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                
                Text(mock.hitPolicySummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                
                if mock.routeModeOverrideCount > 0 {
                    Button("清除逐条覆盖") {
                        mock.clearRouteModeOverrides()
                    }
                    .font(.caption)
                }
                
                Spacer()
            }
            .font(.caption)
            .help("切换后手机无需改 host：已命中路由统一走缓存或透传；未命中仍由上方「透传」开关决定")
            
            if showPassthroughExtras {
                HStack(spacing: 16) {
                    Toggle("写回历史", isOn: Binding(
                        get: { mock.passthroughWriteBack },
                        set: { mock.setPassthroughWriteBack($0) }
                    ))
                    .toggleStyle(.checkbox)
                    
                    Toggle("非 2xx 也留存", isOn: Binding(
                        get: { mock.passthroughSaveNon2xx },
                        set: { mock.setPassthroughSaveNon2xx($0) }
                    ))
                    .toggleStyle(.checkbox)
                    
                    Spacer()
                }
                .font(.caption)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("出站 Header 模板（每行 Name={{var}}，透传时覆盖/追加）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $headerTemplateDraft)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 56)
                        .border(Color.secondary.opacity(0.25))
                    Button("应用 Header 模板") {
                        applyHeaderTemplates()
                    }
                    .font(.caption)
                }
                
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("响应抽变量")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button("新增规则") {
                            editingExtractRule = MockExtractRule(jsonPath: "data.token", variableKey: "token")
                        }
                        .font(.caption)
                    }
                    if mock.extractRules.isEmpty {
                        Text("例如登录响应 data.token → 变量 token，供出站 Header 使用。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(mock.extractRules) { rule in
                            HStack {
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: {
                                        var next = rule
                                        next.enabled = $0
                                        mock.upsertExtractRule(next)
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                                Text("\(rule.jsonPath) → \(rule.variableKey)")
                                    .font(.caption.monospaced())
                                if rule.routeKey.isEmpty == false {
                                    Text("(\(rule.routeKey))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("编辑") { editingExtractRule = rule }
                                    .font(.caption2)
                                Button("删除", role: .destructive) {
                                    mock.deleteExtractRule(id: rule.id)
                                }
                                .font(.caption2)
                            }
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .sheet(item: $editingExtractRule) { rule in
            ExtractRuleEditorSheet(rule: rule) { saved in
                mock.upsertExtractRule(saved)
                editingExtractRule = nil
            } onCancel: {
                editingExtractRule = nil
            }
        }
    }
    
    private func applyHeaderTemplates() {
        var map: [String: String] = [:]
        for line in headerTemplateDraft.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false,
                  let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard name.isEmpty == false else { continue }
            map[name] = value
        }
        mock.setOutboundHeaderTemplates(map)
    }
    
    private var warning: some View {
        Label(
            mock.passthroughEnabled
                ? "透传开启：未命中将转发到上游真实环境并写入「透传捕获」历史；请确认上游地址无误。"
                : (mock.localhostOnly
                    ? "仅本机模式：只有本机可访问。右键路由可配置响应变体或多套场景。"
                    : "调试用途：开启后会向局域网暴露当前历史中的接口响应数据。右键路由可配置响应变体或多套场景。"),
            systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    
    private var routeSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(routeCountTitle)
                    .font(.headline)
                if mock.conflictCount > 0 {
                    Text("冲突 \(mock.conflictCount)")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2))
                        .clipShape(Capsule())
                }
                Spacer()
                Picker("", selection: $routeModeFilter) {
                    ForEach(MockRouteModeFilter.allCases) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                TextField("搜索 path / 名称", text: $routeSearchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
            }
            
            if mock.routes.isEmpty {
                Text(
                    mock.passthroughEnabled
                        ? "暂无缓存路由。开启透传后，客户端请求会自动录制到历史。"
                        : "暂无可用路由。请先对接口 Submit，或开启透传从真实上游录制。"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if filteredRoutes.isEmpty {
                Text("无匹配路由。可改筛选为「全部」或清空搜索。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: routeListHeight, alignment: .topLeading)
            } else {
                List(filteredRoutes) { route in
                    routeRow(route)
                        .contextMenu {
                            Button("复制路径") {
                                mock.copyPath(for: route)
                            }
                            Button("复制完整 URL") {
                                mock.copyFullURL(for: route)
                            }
                            Button("复制 curl") {
                                mock.copyCurl(for: route)
                            }
                            Divider()
                            Button("模式：缓存") {
                                mock.setRouteMode(route, mode: .cache)
                            }
                            Button("模式：透传") {
                                mock.setRouteMode(route, mode: .passthrough)
                            }
                            Divider()
                            if route.isConflict {
                                Button("选择冲突来源…") {
                                    conflictRoute = route
                                }
                            }
                            Button("响应变体…") {
                                variantsRoute = route
                            }
                            Button("自定义返回…") {
                                overrideRoute = route
                            }
                            Button("保存为资产") {
                                mock.addAsset(from: route)
                            }
                            if route.hasVariants {
                                Button("清除响应变体", role: .destructive) {
                                    mock.clearVariants(routeKey: route.routeKey)
                                }
                            }
                            if route.hasCustomOverride || route.hasAsset {
                                Button("清除自定义返回", role: .destructive) {
                                    mock.clearOverride(routeKey: route.routeKey)
                                    if let asset = mock.asset(forRouteKey: route.routeKey) {
                                        mock.deleteAsset(id: asset.id)
                                    }
                                }
                            }
                        }
                }
                .listStyle(.inset)
                .frame(height: routeListHeight)
            }
        }
    }
    
    private var routeCountTitle: String {
        if filteredRoutes.count == mock.routes.count {
            return "路由 \(mock.routes.count) 条"
        }
        return "路由 \(mock.routes.count) 条 · 显示 \(filteredRoutes.count)"
    }
    
    private func routeRow(_ route: MockRoute) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { route.isEnabled },
                set: { mock.setRouteEnabled(route, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            
            Text(route.method)
                .font(.caption.monospaced())
                .frame(width: 48, alignment: .leading)
                .foregroundStyle(route.isEnabled ? Color.primary : Color.secondary)
            
            Text(route.displayPath)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
                .foregroundStyle(route.isEnabled ? Color.primary : Color.secondary)
            
            Picker("", selection: Binding(
                get: { mock.routeMode(for: route) },
                set: { mock.setRouteMode(route, mode: $0) }
            )) {
                ForEach(MockRouteMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: 72)
            .disabled(route.isEnabled == false)
            
            Spacer()
            
            Text(route.sourceName)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            
            if route.hasVariants {
                Button("变体 \(route.enabledVariantCount)") {
                    variantsRoute = route
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(.purple)
            } else if route.hasAsset || route.isAssetOnly {
                Text(route.isAssetOnly ? "仅资产" : "资产")
                    .font(.caption2)
                    .foregroundStyle(.blue)
            } else if route.hasCustomOverride {
                Text("自定义")
                    .font(.caption2)
                    .foregroundStyle(.blue)
            }
            
            if route.isConflict {
                Button("冲突") {
                    conflictRoute = route
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(.orange)
            }
        }
        .contentShape(Rectangle())
        .opacity(route.isEnabled ? 1 : 0.55)
    }
    
    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("访问日志")
                    .font(.headline)
                Text("双击查看当次返回")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            
            if mock.accessLogs.isEmpty {
                Text("尚无访问")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: logListHeight, alignment: .topLeading)
            } else {
                List(mock.accessLogs) { log in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(timeFormatter.string(from: log.timestamp))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 60, alignment: .leading)
                            Text(log.method)
                                .font(.caption.monospaced())
                                .frame(width: 48, alignment: .leading)
                            Text(log.path)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Text(log.hitName ?? "未命中")
                                .foregroundStyle(log.hitName == nil ? Color.orange : Color.secondary)
                                .lineLimit(1)
                            if log.hasResponseBody {
                                Image(systemName: "doc.text")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .help("有响应快照，双击查看")
                            }
                            Text(String(log.statusCode))
                                .font(.caption.monospaced())
                                .frame(width: 36, alignment: .trailing)
                        }
                        if let hint = log.hint {
                            Text(hint)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(.leading, 116)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        inspectedLog = log
                    }
                    .contextMenu {
                        Button("查看响应…") {
                            inspectedLog = log
                        }
                        .disabled(log.hasResponseBody == false && log.hint == nil)
                        Button("复制路径") {
                            mock.copyToPasteboard(log.path)
                        }
                    }
                }
                .listStyle(.inset)
                .frame(height: logListHeight)
            }
        }
    }
}

private struct MockAccessLogDetailSheet: View {
    let log: MockAccessLog
    let timeFormatter: DateFormatter
    @Environment(\.dismiss) private var dismiss
    
    private var displayBody: String {
        guard let raw = log.bodyText, raw.isEmpty == false else {
            return log.hint ?? "(无响应体)"
        }
        if let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           JSONSerialization.isValidJSONObject(object),
           let pretty = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
           ),
           let text = String(data: pretty, encoding: .utf8) {
            return text
        }
        return raw
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("当次响应")
                .font(.headline)
            Text("\(timeFormatter.string(from: log.timestamp))  \(log.method)  \(log.path)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Text("HTTP \(log.statusCode)")
                Text(log.hitName ?? "未命中")
                    .foregroundStyle(.secondary)
                if let contentType = log.contentType, contentType.isEmpty == false {
                    Text(contentType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if log.bodyTruncated {
                    Text("已截断")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            
            ScrollView {
                Text(displayBody)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .border(Color.secondary.opacity(0.3))
            
            HStack {
                Button("复制 Body") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayBody, forType: .string)
                }
                .disabled(log.hasResponseBody == false && log.hint == nil)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 640, height: 480)
    }
}

private struct MockConflictSheet: View {
    let route: MockRoute
    @ObservedObject var mock: NetworkMockController
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择 Mock 来源")
                .font(.headline)
            Text("\(route.method) \(route.displayPath)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
            
            Text("同 Method+Path（及 Query，若已开启）有多条历史时，可指定当前生效的一条。")
                .font(.caption)
                .foregroundStyle(.secondary)
            
            List(route.candidates) { candidate in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.sourceName)
                        Text("HTTP \(candidate.statusCode)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if candidate.sourceId == route.selectedSourceId {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    mock.selectConflictWinner(routeKey: route.routeKey, sourceId: candidate.sourceId)
                    dismiss()
                }
            }
            
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 420, height: 320)
    }
}

private struct MockOverrideSheet: View {
    let route: MockRoute
    @ObservedObject var mock: NetworkMockController
    @Environment(\.dismiss) private var dismiss
    
    @State private var statusText: String = "200"
    @State private var bodyText: String = "{\n\n}"
    @State private var contentType: String = "application/json"
    @State private var errorMessage: String?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义返回")
                .font(.headline)
            Text("\(route.method) \(route.displayPath)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("仅影响 Mock 回放，不会修改网络历史中的真实响应。")
                .font(.caption)
                .foregroundStyle(.secondary)
            
            HStack {
                Text("状态码")
                TextField("200", text: $statusText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                Text("Content-Type")
                TextField("application/json", text: $contentType)
                    .textFieldStyle(.roundedBorder)
            }
            
            Text("Body")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $bodyText)
                .font(.system(.body, design: .monospaced))
                .border(Color.secondary.opacity(0.3))
            
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            
            HStack {
                if mock.override(for: route.routeKey) != nil {
                    Button("清除自定义", role: .destructive) {
                        mock.clearOverride(routeKey: route.routeKey)
                        dismiss()
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 420)
        .onAppear(perform: loadInitial)
    }
    
    private func loadInitial() {
        if let existing = mock.override(for: route.routeKey) {
            statusText = String(existing.statusCode)
            bodyText = existing.bodyText
            contentType = existing.contentType
            return
        }
        if let active = route.activeCandidate,
           let text = String(data: active.body, encoding: .utf8) {
            statusText = String(active.statusCode)
            bodyText = text
            contentType = active.contentType
        }
    }
    
    private func save() {
        guard let code = Int(statusText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (100...599).contains(code) else {
            errorMessage = "状态码无效"
            return
        }
        let type = contentType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard type.isEmpty == false else {
            errorMessage = "Content-Type 不能为空"
            return
        }
        mock.saveOverride(
            routeKey: route.routeKey,
            override: MockRouteOverride(
                statusCode: code,
                bodyText: bodyText,
                contentType: type
            )
        )
        dismiss()
    }
}

private struct MockVariantsSheet: View {
    let route: MockRoute
    @ObservedObject var mock: NetworkMockController
    @Environment(\.dismiss) private var dismiss
    
    @State private var editingVariant: MockResponseVariant?
    @State private var isCreatingBlank = false
    @State private var statusMessage: String?
    @State private var pendingImportURL: URL?
    @State private var confirmImport = false
    
    private var config: MockRouteVariantConfig? {
        mock.variantConfig(for: route.routeKey)
    }
    
    private var mode: MockVariantSelectMode {
        config?.resolvedMode ?? .fixed
    }
    
    private var variants: [MockResponseVariant] {
        config?.variants ?? []
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("响应变体")
                .font(.headline)
            Text("\(route.method) \(route.displayPath)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("同一路由可配置多套返回；可用场景包 JSON 一键导入/导出（body 为真 JSON，无需 UUID）。")
                .font(.caption)
                .foregroundStyle(.secondary)
            
            HStack(spacing: 8) {
                Button("导入 JSON…") { chooseImport() }
                Button("导出 JSON…") { exportPack() }
                    .disabled(variants.isEmpty)
                Button("复制模板") {
                    mock.copyVariantPackTemplate(for: route)
                    statusMessage = "已复制场景包 JSON（含 guide）"
                }
                Button("复制 AI 提示词") {
                    mock.copyVariantPackAIPrompt(for: route)
                    statusMessage = "已复制：可粘贴到项目侧 AI，生成后整段导入"
                }
                Spacer()
            }
            .font(.caption)
            
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            
            Picker("选择模式", selection: Binding(
                get: { mode },
                set: { mock.setVariantSelectMode(routeKey: route.routeKey, mode: $0) }
            )) {
                ForEach(MockVariantSelectMode.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .disabled(variants.isEmpty)
            
            Text(modeHint)
                .font(.caption2)
                .foregroundStyle(.secondary)
            
            if variants.isEmpty {
                Text("尚未配置变体。可导入 JSON、复制模板后编辑再导入，或从当前缓存另存。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                List {
                    ForEach(variants) { variant in
                        variantRow(variant)
                    }
                }
                .listStyle(.inset)
                .frame(minHeight: 200, maxHeight: 280)
            }
            
            HStack {
                Button("从当前另存") {
                    mock.addVariantFromCurrent(route: route)
                }
                Button("新建空白") {
                    isCreatingBlank = true
                    editingVariant = MockResponseVariant(name: "场景 \(variants.count + 1)")
                }
                if variants.isEmpty == false {
                    Button("全部清除", role: .destructive) {
                        mock.clearVariants(routeKey: route.routeKey)
                    }
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 560, height: 520)
        .sheet(item: $editingVariant) { variant in
            MockVariantEditorSheet(
                variant: variant,
                showMatchHint: mode == .matchBody || variant.matchConditions.isEmpty == false,
                onSave: { updated in
                    mock.upsertVariant(
                        routeKey: route.routeKey,
                        variant: updated,
                        makeActive: isCreatingBlank && config?.activeVariantId == nil
                    )
                    isCreatingBlank = false
                    editingVariant = nil
                },
                onCancel: {
                    isCreatingBlank = false
                    editingVariant = nil
                }
            )
        }
        .confirmationDialog(
            "导入场景包",
            isPresented: $confirmImport,
            titleVisibility: .visible
        ) {
            Button("替换本包涉及的路由") {
                runImport(mode: .replace)
            }
            Button("按名称合并变体") {
                runImport(mode: .merge)
            }
            Button("取消", role: .cancel) {
                pendingImportURL = nil
            }
        } message: {
            Text("包内写了 method/path 的路由会落到对应接口；若省略则应用到当前路由。")
        }
    }
    
    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.title = "导入响应变体场景包 JSON"
        panel.allowedContentTypes = [.json, .text]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pendingImportURL = url
        confirmImport = true
    }
    
    private func runImport(mode: NetworkMockController.VariantPackImportMode) {
        guard let url = pendingImportURL else { return }
        pendingImportURL = nil
        do {
            let count = try mock.importVariantPack(
                from: url,
                defaultRouteKey: route.routeKey,
                mode: mode
            )
            statusMessage = mode == .replace
                ? "已替换导入 \(count) 条路由变体"
                : "已合并导入 \(count) 条路由变体"
        } catch {
            statusMessage = "导入失败：\(error.localizedDescription)"
        }
    }
    
    private func exportPack() {
        let panel = NSSavePanel()
        panel.title = "导出响应变体场景包"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "mock-variants-\(route.method.lowercased())\(route.path.replacingOccurrences(of: "/", with: "-")).json"
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try mock.exportVariantPack(routeKey: route.routeKey, to: url)
            statusMessage = "已导出 \(url.lastPathComponent)"
        } catch {
            statusMessage = "导出失败：\(error.localizedDescription)"
        }
    }
    
    private var modeHint: String {
        switch mode {
        case .fixed:
            return "固定当前：始终返回左侧打勾的那一条（可点「设为当前」切换）。"
        case .random:
            return "随机：每次请求在「已启用」变体中随机一条。"
        case .matchBody:
            return "按请求匹配：用请求 Body 的 JSON 路径条件命中；都不中则回退「当前」变体。"
        }
    }
    
    private func variantRow(_ variant: MockResponseVariant) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { variant.enabled },
                set: { enabled in
                    var next = variant
                    next.enabled = enabled
                    mock.upsertVariant(routeKey: route.routeKey, variant: next)
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(variant.name)
                        .fontWeight(.medium)
                    Text("HTTP \(variant.statusCode)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if variant.matchConditions.isEmpty == false {
                        Text("条件 \(variant.matchConditions.count)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if variant.note.isEmpty == false {
                    Text(variant.note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            
            Spacer()
            
            if config?.activeVariantId == variant.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("当前固定/回退变体")
            } else {
                Button("设为当前") {
                    mock.setActiveVariant(routeKey: route.routeKey, variantId: variant.id)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            
            Button("编辑") {
                isCreatingBlank = false
                editingVariant = variant
            }
            .buttonStyle(.borderless)
            
            Button("复制") {
                mock.duplicateVariant(routeKey: route.routeKey, variantId: variant.id)
            }
            .buttonStyle(.borderless)
            
            Button("删除", role: .destructive) {
                mock.deleteVariant(routeKey: route.routeKey, variantId: variant.id)
            }
            .buttonStyle(.borderless)
        }
        .opacity(variant.enabled ? 1 : 0.55)
    }
}

private struct MockVariantEditorSheet: View {
    @State var variant: MockResponseVariant
    let showMatchHint: Bool
    let onSave: (MockResponseVariant) -> Void
    let onCancel: () -> Void
    
    @State private var statusText: String = "200"
    @State private var errorMessage: String?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("编辑变体")
                .font(.headline)
            
            TextField("名称（如：高分完整 / 无血氧 / 业务错误）", text: $variant.name)
                .textFieldStyle(.roundedBorder)
            
            HStack {
                Text("状态码")
                TextField("200", text: $statusText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                Text("Content-Type")
                TextField("application/json", text: $variant.contentType)
                    .textFieldStyle(.roundedBorder)
                Toggle("启用", isOn: $variant.enabled)
                    .toggleStyle(.checkbox)
            }
            
            TextField("备注（可选）", text: $variant.note)
                .textFieldStyle(.roundedBorder)
            
            Text("Body")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $variant.bodyText)
                .font(.system(.body, design: .monospaced))
                .border(Color.secondary.opacity(0.3))
                .frame(minHeight: 160)
            
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("匹配条件（按请求匹配时使用，同变体内为 AND）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("加条件") {
                        variant.matchConditions.append(MockVariantMatchCondition())
                    }
                    .font(.caption)
                }
                if showMatchHint {
                    Text("路径示例：sn、data.id、tempSummaryData.structureVersion；期望值按字符串比较（数字也写成 2）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                ForEach($variant.matchConditions) { $condition in
                    HStack {
                        TextField("JSON 路径", text: $condition.jsonPath)
                            .textFieldStyle(.roundedBorder)
                        TextField("期望值", text: $condition.expectedValue)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                        Button("删", role: .destructive) {
                            variant.matchConditions.removeAll { $0.id == condition.id }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 560, height: 560)
        .onAppear {
            statusText = String(variant.statusCode)
        }
    }
    
    private func save() {
        guard let code = Int(statusText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (100...599).contains(code) else {
            errorMessage = "状态码无效"
            return
        }
        let type = variant.contentType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard type.isEmpty == false else {
            errorMessage = "Content-Type 不能为空"
            return
        }
        let name = variant.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty == false else {
            errorMessage = "名称不能为空"
            return
        }
        variant.name = name
        variant.statusCode = code
        variant.contentType = type
        variant.matchConditions = variant.matchConditions.filter {
            $0.jsonPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                || $0.expectedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        onSave(variant)
    }
}

private struct ExtractRuleEditorSheet: View {
    @State var rule: MockExtractRule
    let onSave: (MockExtractRule) -> Void
    let onCancel: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("响应抽变量")
                .font(.headline)
            TextField("JSON 路径（如 data.token）", text: $rule.jsonPath)
                .textFieldStyle(.roundedBorder)
            TextField("变量名", text: $rule.variableKey)
                .textFieldStyle(.roundedBorder)
            TextField("限定 routeKey（可空=全部）", text: $rule.routeKey)
                .textFieldStyle(.roundedBorder)
            Toggle("启用", isOn: $rule.enabled)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                Button("保存") {
                    onSave(rule)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    rule.jsonPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || rule.variableKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}
