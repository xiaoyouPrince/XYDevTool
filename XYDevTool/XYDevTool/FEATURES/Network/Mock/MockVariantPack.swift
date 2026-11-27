//
//  MockVariantPack.swift
//  XYDevTool
//
//  人手可写的「响应变体场景包」JSON（一键导入/导出）。
//  body 用真实 JSON 对象，不用转义字符串；用名称引用当前变体，无需手填 UUID。
//

import Foundation

/// 场景包根：可含多条路由，或单路由扁平写法。
struct MockVariantPack: Codable, Equatable {
    var version: Int
    /// 给人 / AI 看的填写说明（导入时忽略语义，仅透传）
    var guide: String?
    /// 多路由写法
    var routes: [MockVariantPackRoute]?
    /// 单路由扁平：与 routes[0] 等价
    var method: String?
    var path: String?
    var query: String?
    var mode: String?
    var active: String?
    var variants: [MockVariantPackVariant]?
    
    static let currentVersion = 1
    
    func resolvedRoutes() throws -> [MockVariantPackRoute] {
        if let routes, routes.isEmpty == false {
            return routes
        }
        if let variants {
            return [
                MockVariantPackRoute(
                    method: method,
                    path: path,
                    query: query,
                    mode: mode,
                    active: active,
                    variants: variants
                )
            ]
        }
        throw VariableResolveError(message: "场景包缺少 routes 或 variants")
    }
    
    static func make(
        routes: [MockVariantPackRoute],
        flattenSingleRoute: Bool = true,
        guide: String? = nil
    ) -> MockVariantPack {
        if flattenSingleRoute, routes.count == 1, let only = routes.first {
            return MockVariantPack(
                version: currentVersion,
                guide: guide,
                routes: nil,
                method: only.method,
                path: only.path,
                query: only.query,
                mode: only.mode,
                active: only.active,
                variants: only.variants
            )
        }
        return MockVariantPack(
            version: currentVersion,
            guide: guide,
            routes: routes,
            method: nil,
            path: nil,
            query: nil,
            mode: nil,
            active: nil,
            variants: nil
        )
    }
}

struct MockVariantPackRoute: Codable, Equatable {
    var method: String?
    var path: String?
    var query: String?
    /// fixed | random | matchBody
    var mode: String?
    /// 当前变体名称（固定/回退用）
    var active: String?
    var variants: [MockVariantPackVariant]
}

struct MockVariantPackVariant: Codable, Equatable {
    var name: String
    var enabled: Bool?
    var statusCode: Int?
    var contentType: String?
    var note: String?
    /// 简写：`{ "sn": "xxx", "data.id": "1" }` → AND 条件
    var match: [String: String]?
    /// 真 JSON（对象/数组/标量），手写友好
    var body: JSONValue?
    /// 兼容：整段 body 字符串
    var bodyText: String?
}

enum MockVariantPackCodec {
    static func encode(_ pack: MockVariantPack) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(pack)
    }
    
    static func decode(from data: Data) throws -> MockVariantPack {
        let pack = try JSONDecoder().decode(MockVariantPack.self, from: data)
        guard pack.version <= MockVariantPack.currentVersion else {
            throw VariableResolveError(message: "不支持的场景包版本：\(pack.version)")
        }
        _ = try pack.resolvedRoutes()
        return pack
    }
    
    /// 从运行时配置导出场景包
    static func pack(
        from configs: [MockRouteVariantConfig],
        matchQuery: Bool
    ) -> MockVariantPack {
        let routes: [MockVariantPackRoute] = configs.compactMap { config in
            guard let parsed = MockRouteTable.parseRouteKey(config.routeKey) else { return nil }
            let activeName: String? = {
                guard let id = config.activeVariantId else { return config.variants.first?.name }
                return config.variants.first(where: { $0.id == id })?.name
            }()
            let variants = config.variants.map { variant -> MockVariantPackVariant in
                let matchDict: [String: String]? = {
                    let pairs = variant.matchConditions
                        .map {
                            (
                                $0.jsonPath.trimmingCharacters(in: .whitespacesAndNewlines),
                                $0.expectedValue
                            )
                        }
                        .filter { $0.0.isEmpty == false }
                    guard pairs.isEmpty == false else { return nil }
                    return Dictionary(uniqueKeysWithValues: pairs)
                }()
                let bodyValue = JSONValue.parse(jsonText: variant.bodyText)
                return MockVariantPackVariant(
                    name: variant.name,
                    enabled: variant.enabled,
                    statusCode: variant.statusCode,
                    contentType: variant.contentType == "application/json" ? nil : variant.contentType,
                    note: variant.note.isEmpty ? nil : variant.note,
                    match: matchDict,
                    body: bodyValue,
                    bodyText: bodyValue == nil ? variant.bodyText : nil
                )
            }
            return MockVariantPackRoute(
                method: parsed.method,
                path: parsed.path,
                query: matchQuery ? parsed.query : nil,
                mode: config.mode,
                active: activeName,
                variants: variants
            )
        }
        .sorted {
            let lhs = "\($0.method ?? "") \($0.path ?? "")"
            let rhs = "\($1.method ?? "") \($1.path ?? "")"
            return lhs < rhs
        }
        return MockVariantPack.make(routes: routes)
    }
    
    static func configs(
        from pack: MockVariantPack,
        defaultRouteKey: String?,
        matchQuery: Bool
    ) throws -> [MockRouteVariantConfig] {
        let routes = try pack.resolvedRoutes()
        return try routes.map { route in
            try config(from: route, defaultRouteKey: defaultRouteKey, matchQuery: matchQuery)
        }
    }
    
    static func config(
        from route: MockVariantPackRoute,
        defaultRouteKey: String?,
        matchQuery: Bool
    ) throws -> MockRouteVariantConfig {
        let routeKey: String
        if let method = route.method?.trimmingCharacters(in: .whitespacesAndNewlines),
           method.isEmpty == false,
           let pathRaw = route.path?.trimmingCharacters(in: .whitespacesAndNewlines),
           pathRaw.isEmpty == false {
            let path = pathRaw.hasPrefix("/") ? pathRaw : "/" + pathRaw
            let query = matchQuery ? route.query?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            routeKey = MockRouteTable.routeKey(
                method: method.uppercased(),
                path: path,
                query: (query?.isEmpty == false) ? query : nil
            )
        } else if let defaultRouteKey, defaultRouteKey.isEmpty == false {
            routeKey = defaultRouteKey
        } else {
            throw VariableResolveError(message: "场景包路由缺少 method/path，且未指定当前路由")
        }
        
        guard route.variants.isEmpty == false else {
            throw VariableResolveError(message: "路由 \(routeKey) 的 variants 为空")
        }
        
        let variants: [MockResponseVariant] = try route.variants.map { item in
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.isEmpty == false else {
                throw VariableResolveError(message: "变体名称不能为空")
            }
            let bodyText: String
            if let body = item.body {
                bodyText = try body.jsonString(pretty: true)
            } else if let text = item.bodyText {
                bodyText = text
            } else {
                bodyText = "{\n\n}"
            }
            let conditions = (item.match ?? [:])
                .map { MockVariantMatchCondition(jsonPath: $0.key, expectedValue: $0.value) }
                .sorted { $0.jsonPath < $1.jsonPath }
            let contentTypeTrimmed = item.contentType?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return MockResponseVariant(
                name: name,
                enabled: item.enabled ?? true,
                statusCode: item.statusCode ?? 200,
                contentType: contentTypeTrimmed.isEmpty ? "application/json" : contentTypeTrimmed,
                bodyText: bodyText,
                matchConditions: conditions,
                note: item.note ?? ""
            )
        }
        
        let mode = MockVariantSelectMode(rawValue: route.mode ?? "") ?? .fixed
        let activeId: UUID? = {
            if let activeName = route.active?.trimmingCharacters(in: .whitespacesAndNewlines),
               activeName.isEmpty == false,
               let hit = variants.first(where: { $0.name == activeName }) {
                return hit.id
            }
            return variants.first?.id
        }()
        
        return MockRouteVariantConfig(
            routeKey: routeKey,
            mode: mode,
            activeVariantId: activeId,
            variants: variants
        )
    }
    
    /// 示例模板：仅公共骨架 + 当前路由 method/path；业务内容由使用方/项目侧 AI 填写。
    static func sampleTemplate(method: String, path: String) -> MockVariantPack {
        MockVariantPack.make(
            routes: [
                MockVariantPackRoute(
                    method: method,
                    path: path,
                    query: nil,
                    mode: MockVariantSelectMode.fixed.rawValue,
                    active: "variant_a",
                    variants: [
                        MockVariantPackVariant(
                            name: "variant_a",
                            enabled: true,
                            statusCode: 200,
                            contentType: nil,
                            note: nil,
                            match: nil,
                            body: .object([:]),
                            bodyText: nil
                        ),
                        MockVariantPackVariant(
                            name: "variant_b",
                            enabled: true,
                            statusCode: 200,
                            contentType: nil,
                            note: nil,
                            match: nil,
                            body: .object([:]),
                            bodyText: nil
                        )
                    ]
                )
            ],
            guide: fieldGuide
        )
    }
    
    /// 公共格式说明（无业务假定）
    static let fieldGuide = """
        XYDevTool Mock response-variant pack. Import into「响应变体」to serve multiple bodies for one route.
        - version: must be 1
        - method / path / query?: route identity; may omit path pair when importing onto the current route in UI
        - mode: fixed | random | matchBody
        - active: name of the variant used for fixed mode / matchBody fallback
        - variants[].name: required unique label within the route
        - variants[].statusCode: HTTP status (default 200)
        - variants[].contentType: optional, default application/json
        - variants[].body: real JSON value (object/array/…), NOT an escaped string
        - variants[].match: optional map of json.path -> expected string; AND within one variant; used only when mode=matchBody
        - variants[].enabled / note: optional
        - multiple routes: top-level routes:[{ method, path, mode, active, variants }, …]
        """
    
    /// 仅输出公共规范 + 运行时 method/path；业务场景由用户向项目侧 AI 口述补充。
    static func aiPrompt(method: String, path: String) -> String {
        let pack = sampleTemplate(method: method, path: path)
        let json: String
        if let data = try? encode(pack), let text = String(data: data, encoding: .utf8) {
            json = text
        } else {
            json = "{}"
        }
        let endpoint = "\(method) \(path)"
        return """
            下面是 XYDevTool（独立 HTTP Mock 工具）的「响应变体场景包」公共格式。请生成一份可直接导入该工具的 JSON。
            
            ## 格式约束（工具侧，必须遵守）
            1. 只输出一个 JSON 对象（不要 Markdown 代码围栏，不要前后解释）。
            2. version 必须为 1；字段含义见 JSON 内 guide 与下列模板。
            3. body 必须是真 JSON 结构，禁止写成转义字符串。
            4. 不要使用 UUID；用 variants[].name 与 active（名称）引用变体。
            5. method / path 使用：\(endpoint)（来自 Mock 当前路由；仅当用户另行指定时才改）。
            6. mode 取 fixed | random | matchBody 之一；match 仅在 matchBody 下生效，期望值为字符串。
            
            ## 业务内容（工具不知道，由对话方补充）
            需要哪些变体、每个 body 的字段与取值、是否按请求参数区分场景等，以用户后续说明及项目上下文为准；本提示不假定任何业务 UI 或错误码约定。
            
            ## 格式模板
            \(json)
            """
    }
}

// MARK: - JSONValue（真 JSON，非转义字符串）

indirect enum JSONValue: Codable, Equatable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Decimal)
    case bool(Bool)
    case null
    
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
            return
        }
        if let int = try? container.decode(Int64.self) {
            self = .number(Decimal(int))
            return
        }
        if let decimal = try? container.decode(Decimal.self) {
            self = .number(decimal)
            return
        }
        if let string = try? container.decode(String.self) {
            self = .string(string)
            return
        }
        if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
            return
        }
        if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "无法解析 JSON 值"
        )
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            if let int = Self.int64IfWhole(value) {
                try container.encode(int)
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
    
    static func parse(jsonText: String) -> JSONValue? {
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false,
              let data = trimmed.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return fromAny(any)
    }
    
    func jsonString(pretty: Bool) throws -> String {
        let any = toAny()
        guard JSONSerialization.isValidJSONObject(any)
                || any is String
                || any is NSNumber
                || any is NSNull else {
            throw VariableResolveError(message: "变体 body 无法序列化为 JSON")
        }
        let options: JSONSerialization.WritingOptions = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        // fragments（纯字符串/数字）需包一层再剥，或直接手写
        if let dict = any as? [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: dict, options: options)
            return String(data: data, encoding: .utf8) ?? "{}"
        }
        if let array = any as? [Any] {
            let data = try JSONSerialization.data(withJSONObject: array, options: options)
            return String(data: data, encoding: .utf8) ?? "[]"
        }
        if any is NSNull {
            return "null"
        }
        if let number = any as? NSNumber {
            return number.stringValue
        }
        if let string = any as? String {
            let data = try JSONSerialization.data(withJSONObject: [string], options: [])
            let wrapped = String(data: data, encoding: .utf8) ?? "[\"\"]"
            return String(wrapped.dropFirst().dropLast())
        }
        return "{}"
    }
    
    private static func int64IfWhole(_ value: Decimal) -> Int64? {
        var input = value
        var truncated = Decimal()
        NSDecimalRound(&truncated, &input, 0, .plain)
        guard truncated == value else { return nil }
        return Int64(NSDecimalNumber(decimal: truncated).int64Value)
    }
    
    private static func fromAny(_ any: Any) -> JSONValue {
        switch any {
        case is NSNull:
            return .null
        case let bool as Bool:
            return .bool(bool)
        case let number as NSNumber:
            // Bool 桥接为 NSNumber，上面已处理 Bool；此处按数字
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .number(Decimal(string: number.stringValue) ?? Decimal(number.doubleValue))
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(array.map(fromAny))
        case let dict as [String: Any]:
            return .object(dict.mapValues(fromAny))
        default:
            return .string(String(describing: any))
        }
    }
    
    private func toAny() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .number(let value):
            if let int = Self.int64IfWhole(value) {
                return int
            }
            return NSDecimalNumber(decimal: value)
        case .string(let value):
            return value
        case .array(let value):
            return value.map { $0.toAny() }
        case .object(let value):
            return value.mapValues { $0.toAny() }
        }
    }
}

