import Foundation

// MARK: - SSE 解析器

/// 纯逻辑 Server-Sent Events 解析器：支持多行 data、空行分隔、注释、事件字段与跨 chunk 分片。
public struct SSEParser: Sendable {
    public enum Event: Equatable, Sendable {
        case data(String)
        case done
        case error(String)
    }

    private var lineBuffer = Data()
    private var dataLines: [String] = []
    private var lastEventName: String?
    public private(set) var ignoredLines = 0

    public init() {}

    public mutating func feed(_ chunk: Data) -> [Event] {
        var events: [Event] = []
        lineBuffer.append(chunk)
        while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
            var lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<newlineIndex)
            if lineData.last == 0x0D { lineData.removeLast() }
            lineBuffer.removeSubrange(lineBuffer.startIndex...newlineIndex)
            let line = String(decoding: lineData, as: UTF8.self)
            events.append(contentsOf: process(line: line))
        }
        return events
    }

    public mutating func feed(line: String) -> [Event] {
        process(line: line)
    }

    /// 流结束时先处理 EOF 前未换行的最后一行，再按空行同一规则派发尚未提交的 data。
    public mutating func finish() -> [Event] {
        var events: [Event] = []
        if !lineBuffer.isEmpty {
            var lineData = lineBuffer
            if lineData.last == 0x0D { lineData.removeLast() }
            lineBuffer.removeAll()
            events.append(contentsOf: process(line: String(decoding: lineData, as: UTF8.self)))
        }
        events.append(contentsOf: dispatchPendingData())
        dataLines.removeAll()
        lastEventName = nil
        return events
    }

    private mutating func process(line rawLine: String) -> [Event] {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty {
            return dispatchPendingData()
        }
        if line.hasPrefix(":") {
            ignoredLines += 1
            return []
        }
        guard let colon = line.firstIndex(of: ":") else {
            let bareField = line.lowercased()
            if bareField == "data" {
                dataLines.append("")
            } else if bareField == "event" {
                lastEventName = ""
            } else {
                ignoredLines += 1
            }
            return []
        }
        let field = String(line[..<colon]).lowercased()
        var value = String(line[line.index(after: colon)...])
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "data":
            dataLines.append(value)
        case "event":
            lastEventName = value
        case "id", "retry":
            break
        default:
            ignoredLines += 1
        }
        return []
    }

    private mutating func dispatchPendingData() -> [Event] {
        guard !dataLines.isEmpty else {
            lastEventName = nil
            return []
        }
        let payload = dataLines.joined(separator: "\n")
        let eventName = lastEventName?.lowercased()
        dataLines.removeAll()
        lastEventName = nil
        if eventName == "error" { return [.error(payload)] }
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "[DONE]" { return [.done] }
        return [.data(payload)]
    }
}

// MARK: - 行命令解析器（clean-room）
//
// 解析策略与公开证据边界（只采用公开资料中可核对的行为描述，不复刻私有代码/协议）：
// - 公开行为线索：
//   * `Start each command on its own line.`、`The rest of the affected reply was skipped.`
//     表明命令按行解析，且某条命令非法时会跳过该 reply 剩余内容；
//   * 未知命令、非法换行、非法参数会作为命令错误处理（如 `Invalid Skydive command.` 等文案）；
//   * 消息/历史层把 `assistantText`/`userText` 与 `command`/`commandResult`/`observation`
//     分开，相关 schema 有 `history_reply_messages` / `reply_cursor` 线索，说明回答文本与
//     动作/反馈分层。
// - 未恢复：官方完整系统提示词原文、官方回复气泡取文本的具体函数、官方显式“回答”命令名
//   （官方 `done` 字符串仅见任务状态相关 SQL，不能证明它是回答命令）。
// - 因此本实现使用 clean-room 的显式 `done <回答>` 作为唯一回答通道：不采集相邻自然语言，
//   `type`/`draw_text` 等动作参数绝不进入回复气泡；未知命令/拼写错误/非法参数仍安全失败。

public enum LineCommandError: Error, LocalizedError, Equatable, Sendable {
    case unknownCommand(command: String, line: String)
    case missingArguments(command: String, detail: String)
    case invalidArguments(command: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .unknownCommand(let command, _):
            return "未知行命令: \(command)（可用格式见系统提示；复杂动作可用 JSON 兼容格式）"
        case .missingArguments(let command, let detail):
            return "行命令 \(command) 缺少参数：\(detail)"
        case .invalidArguments(let command, let detail):
            return "行命令 \(command) 参数无效：\(detail)"
        }
    }
}

/// 把极简行命令映射为现有 Action；所有构造仍走 ActionParser 的字段校验。
public enum LineCommandParser {
    fileprivate struct Arguments {
        var positional: [String]
        var named: [String: String]
    }

    public static func parse(line: String) throws -> [Action] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("```") { return [] }
        if trimmed.hasPrefix("#") || trimmed.hasPrefix("//") { return [] }
        // 行内也允许单个/数组 JSON 兼容输出。
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            do {
                return try ActionParser.parse(trimmed)
            } catch let error as ActionParseError {
                throw LineCommandError.invalidArguments(command: "json", detail: error.errorDescription ?? "JSON 无效")
            }
        }
        let (rawCommand, rawRest) = splitFirst(trimmed)
        let command = normalize(rawCommand)
        let rest = rawRest.trimmingCharacters(in: .whitespacesAndNewlines)
        let args = parseArguments(rest)

        switch command {
        case "click", "click_count":
            let (x, y) = try requirePoint(args, command: command)
            var dict: [String: Any] = ["action": "click", "x": x, "y": y]
            if let count = args.named["count"] { dict["count"] = try requireNumber(count, command: command, field: "count") }
            if let button = args.named["button"] { dict["button"] = button }
            if let press = args.named["press_ms"] { dict["press_ms"] = try requireNumber(press, command: command, field: "press_ms") }
            if command == "click_count", args.named["count"] == nil {
                let extra = try numericPositionals(args, command: command)
                if extra.count >= 3 { dict["count"] = extra[2] }
            }
            return [try build(dict, command: command)]
        case "double_click", "doubleclick":
            let (x, y) = try requirePoint(args, command: command)
            return [try build(["action": "double_click", "x": x, "y": y], command: command)]
        case "right_click", "rightclick":
            let (x, y) = try requirePoint(args, command: command)
            return [try build(["action": "right_click", "x": x, "y": y], command: command)]
        case "middle_click", "middleclick":
            let (x, y) = try requirePoint(args, command: command)
            return [try build(["action": "middle_click", "x": x, "y": y], command: command)]
        case "confirm":
            let (x, y) = try requirePoint(args, command: command)
            var dict: [String: Any] = ["action": "confirm", "x": x, "y": y]
            if let ms = args.named["ms"] { dict["ms"] = try requireNumber(ms, command: command, field: "ms") }
            return [try build(dict, command: command)]
        case "move":
            if args.named["dx"] != nil || args.named["dy"] != nil {
                let dx = try requireNumber(args.named["dx"] ?? "0", command: command, field: "dx")
                let dy = try requireNumber(args.named["dy"] ?? "0", command: command, field: "dy")
                return [try build(["action": "move", "dx": dx, "dy": dy], command: command)]
            }
            let (x, y) = try requirePoint(args, command: command)
            return [try build(["action": "move", "x": x, "y": y], command: command)]
        case "move_relative":
            guard args.positional.count >= 2 else { throw LineCommandError.missingArguments(command: command, detail: "需要 dx,dy") }
            let dx = try requireNumber(args.positional[0], command: command, field: "dx")
            let dy = try requireNumber(args.positional[1], command: command, field: "dy")
            return [try build(["action": "move", "dx": dx, "dy": dy], command: command)]
        case "drag":
            let parsed = OfficialLineParser.parseArguments(rest)
            let named = parsed.named
            var positionalNumbers: [Double] = []
            for token in parsed.positional {
                for part in token.split(separator: ",") {
                    let cleaned = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleaned.isEmpty || ["to", "->", ">"].contains(cleaned.lowercased()) { continue }
                    guard let value = parseNumber(cleaned) else {
                        throw LineCommandError.invalidArguments(command: command, detail: "无效坐标数字: \(cleaned)")
                    }
                    positionalNumbers.append(value)
                }
            }
            func pointValue(_ keys: String...) -> (Double, Double)? {
                for key in keys {
                    if let raw = named[key], let point = OfficialLineParser.parsePoint(raw) {
                        return (point.x, point.y)
                    }
                }
                return nil
            }
            func numberValue(_ keys: String...) -> Double? {
                for key in keys {
                    if let raw = named[key] { return try? requireNumber(raw, command: command, field: key) }
                }
                return nil
            }
            let rawButton = named["button"] ?? named["btn"] ?? named["mouse_button"] ?? "left"
            let normalizedButton = rawButton.lowercased() == "center" ? "middle" : rawButton.lowercased()
            guard ["left", "right", "middle"].contains(normalizedButton) else {
                throw LineCommandError.invalidArguments(command: command, detail: "不支持的鼠标键 \(rawButton)（可用 left/right/middle）")
            }
            let from = pointValue("from") ?? (positionalNumbers.count >= 2 ? (positionalNumbers[0], positionalNumbers[1]) : nil)
            let to = pointValue("to") ?? (positionalNumbers.count >= 4 ? (positionalNumbers[2], positionalNumbers[3]) : nil)
            if let duration = named["duration_ms"] ?? named["durationms"] ?? named["duration"] {
                _ = try requireNumber(duration, command: command, field: "duration_ms")
            }
            if let from, let to {
                let dict: [String: Any] = [
                    "action": "drag",
                    "from_x": from.0, "from_y": from.1,
                    "to_x": to.0, "to_y": to.1,
                    "button": normalizedButton
                ]
                return [try build(dict, command: command)]
            }
            if let to {
                let dict: [String: Any] = [
                    "action": "drag_from_cursor",
                    "to_x": to.0, "to_y": to.1,
                    "button": normalizedButton
                ]
                return [try build(dict, command: command)]
            }
            let dx = numberValue("dx", "delta_x")
            let dy = numberValue("dy", "delta_y")
            if dx != nil || dy != nil {
                return [try build([
                    "action": "drag_from_cursor",
                    "dx": dx ?? 0, "dy": dy ?? 0,
                    "button": normalizedButton
                ], command: command)]
            }
            if let relative = named["relative"] ?? named["delta"] {
                if let point = OfficialLineParser.parsePoint(relative) {
                    return [try build([
                        "action": "drag_from_cursor",
                        "dx": point.x, "dy": point.y,
                        "button": normalizedButton
                    ], command: command)]
                }
                if let value = parseNumber(relative) {
                    return [try build([
                        "action": "drag_from_cursor",
                        "dx": value, "dy": 0,
                        "button": normalizedButton
                    ], command: command)]
                }
                throw LineCommandError.invalidArguments(command: command, detail: "relative 需要 dx,dy")
            }
            throw LineCommandError.missingArguments(command: command, detail: "需要 from=.. to=..、to=..，或 dx=.. dy=..")
        case "drag_path":
            let points = try parsePointList(args, command: command)
            guard points.count >= 2 else { throw LineCommandError.missingArguments(command: command, detail: "需要至少两个点 x1,y1 x2,y2") }
            var dict: [String: Any] = ["action": "drag_path", "points": points.map { ["x": $0.0, "y": $0.1] }]
            if let duration = args.named["duration_ms"] { dict["duration_ms"] = try requireNumber(duration, command: command, field: "duration_ms") }
            return [try build(dict, command: command)]
        case "type", "fill":
            let text = try rawText(rest, command: command)
            return [try build(["action": "type", "text": text], command: command)]
        case "key":
            guard !args.positional.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要按键名") }
            return [try build(["action": "key", "key": args.positional.joined(separator: " ")], command: command)]
        case "press":
            let key = rest.isEmpty ? (args.named["key"] ?? "") : rest
            guard !key.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要按键名") }
            return [try build(["action": "key", "key": key], command: command)]
        case "hotkey":
            let key = rest.isEmpty ? (args.named["key"] ?? "") : rest
            guard !key.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要组合键，如 cmd+a") }
            return [try build(["action": "key", "key": key], command: command)]
        case "hold":
            let key = args.positional.first ?? args.named["key"]
            guard let key, !key.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要按键名") }
            return [try build(["action": "hold", "key": key], command: command)]
        case "release":
            let key = args.positional.first ?? args.named["key"] ?? args.positional.joined(separator: " ")
            var dict: [String: Any] = ["action": "release"]
            if !key.isEmpty { dict["key"] = key }
            return [try build(dict, command: command)]
        case "mouse_button_hold", "mouse_hold":
            let button = args.positional.first ?? args.named["button"] ?? "left"
            return [try build(["action": "mouse_button_hold", "button": button], command: command)]
        case "mouse_button_release", "mouse_release":
            var dict: [String: Any] = ["action": "mouse_button_release"]
            if let button = args.positional.first ?? args.named["button"] { dict["button"] = button }
            return [try build(dict, command: command)]
        case "scroll":
            let (dx, dy) = try scrollDelta(args, command: command)
            return [try build(["action": "scroll", "dx": dx, "dy": dy], command: command)]
        case "wait", "sleep", "delay":
            let token = args.positional.first ?? args.named["ms"] ?? args.named["seconds"].map { ($0.hasSuffix("s") ? $0 : $0 + "s") } ?? ""
            guard !token.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要等待时长，如 500ms 或 0.5s") }
            let ms = try parseDurationMs(token, command: command)
            return [try build(["action": "wait", "ms": ms], command: command)]
        case "inspect":
            var dict: [String: Any] = ["action": "inspect"]
            let query = args.positional.isEmpty ? rest : args.positional.joined(separator: " ")
            let cleaned = stripQuotes(query).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { dict["query"] = cleaned }
            return [try build(dict, command: command)]
        case "inspect_displays", "list_displays":
            return [.inspect(query: "displays")]
        case "clipboard_read":
            return [.clipboardRead]
        case "clipboard_write":
            let text = try rawText(rest, command: command)
            return [try build(["action": "clipboard_write", "text": text], command: command)]
        case "clipboard_release", "clipboard_clear":
            return [.clipboardClear]
        case "screenshot_region":
            return try mapScreenshotAndFocus(command, args: args, rest: rest)
        case "focus":
            return try mapScreenshotAndFocus(command, args: args, rest: rest)
        case "draw_arrow", "draw_line":
            let points = try parsePointList(args, command: command)
            guard points.count >= 2 else { throw LineCommandError.missingArguments(command: command, detail: "需要 x1,y1,x2,y2") }
            var dict: [String: Any] = [
                "action": command,
                "from_x": points[0].0, "from_y": points[0].1,
                "to_x": points[1].0, "to_y": points[1].1
            ]
            copyStyle(args, into: &dict)
            return [try build(dict, command: command)]
        case "draw_rect", "draw_ellipse", "draw_highlight":
            let rect = try rectArguments(args, command: command)
            var dict: [String: Any] = ["action": command, "x": rect.0, "y": rect.1, "width": rect.2, "height": rect.3]
            copyStyle(args, into: &dict)
            if command == "draw_highlight", args.named["opacity"] == nil, dict["opacity"] == nil { dict["opacity"] = 0.35 }
            return [try build(dict, command: command)]
        case "draw_text":
            let (nums, text) = try splitLeadingNumbers(rest, count: 2, command: command)
            guard !text.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要 x,y,文本") }
            var dict: [String: Any] = ["action": "draw_text", "x": nums[0], "y": nums[1], "text": text]
            copyStyle(args, into: &dict)
            if let size = args.named["size"] { dict["size"] = try requireNumber(size, command: command, field: "size") }
            if let alignment = args.named["alignment"] ?? args.named["align"] { dict["alignment"] = alignment }
            if let background = args.named["background"] ?? args.named["bg"] { dict["background"] = background }
            return [try build(dict, command: command)]
        case "draw_path":
            let points = try parsePointList(args, command: command)
            guard points.count >= 2 else { throw LineCommandError.missingArguments(command: command, detail: "需要至少两个点") }
            var dict: [String: Any] = ["action": "draw_path", "points": points.map { ["x": $0.0, "y": $0.1] }]
            copyStyle(args, into: &dict)
            return [try build(dict, command: command)]
        case "draw_badge":
            let (x, y) = try requirePoint(args, command: command)
            var dict: [String: Any] = ["action": "draw_badge", "x": x, "y": y]
            copyStyle(args, into: &dict)
            if let number = args.named["number"] { dict["number"] = try requireNumber(number, command: command, field: "number") }
            if let size = args.named["size"] { dict["size"] = try requireNumber(size, command: command, field: "size") }
            return [try build(dict, command: command)]
        case "spotlight":
            var dict: [String: Any] = ["action": "spotlight"]
            if args.named["x"] != nil || args.positional.count >= 4 {
                let rect = try rectArguments(args, command: command)
                dict["x"] = rect.0; dict["y"] = rect.1; dict["width"] = rect.2; dict["height"] = rect.3
            } else {
                let (x, y) = try requirePoint(args, command: command)
                if let radius = args.named["radius"] ?? args.named["r"], let r = try? requireNumber(radius, command: command, field: "radius") {
                    dict["x"] = x; dict["y"] = y; dict["radius"] = r
                } else {
                    throw LineCommandError.missingArguments(command: command, detail: "需要 x,y,w,h 或 x,y radius=..")
                }
            }
            copyStyle(args, into: &dict)
            return [try build(dict, command: command)]
        case "dim_screen", "dim":
            var dict: [String: Any] = ["action": "dim_screen"]
            if args.named["x"] != nil || args.positional.count >= 4 {
                let rect = try rectArguments(args, command: command)
                dict["x"] = rect.0; dict["y"] = rect.1; dict["width"] = rect.2; dict["height"] = rect.3
            }
            copyStyle(args, into: &dict)
            return [try build(dict, command: command)]
        case "undo_annotation":
            return [.undoAnnotation]
        case "redo_annotation":
            return [.redoAnnotation]
        case "remove_annotation":
            let id = args.named["id"] ?? args.positional.joined(separator: " ")
            guard !id.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要 id") }
            return [try build(["action": "remove_annotation", "id": id], command: command)]
        case "clear_annotations":
            return [.clearAnnotations]
        case "invert_screen":
            var dict: [String: Any] = ["action": "invert_screen"]
            if args.named["x"] != nil || args.positional.count >= 4 {
                let rect = try rectArguments(args, command: command)
                dict["x"] = rect.0; dict["y"] = rect.1; dict["width"] = rect.2; dict["height"] = rect.3
            }
            return [try build(dict, command: command)]
        case "note_list":
            var dict: [String: Any] = ["action": "note_list"]
            let query = args.positional.isEmpty ? "" : args.positional.joined(separator: " ")
            if !query.isEmpty { dict["query"] = query }
            return [try build(dict, command: command)]
        case "note_read":
            let target = args.named["id"] ?? args.positional.joined(separator: " ")
            guard !target.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要 id 或标题") }
            return [try build(["action": "note_read", "target": target], command: command)]
        case "note_link":
            let target = args.named["id"] ?? args.positional.joined(separator: " ")
            guard !target.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要 id 或标题") }
            return [try build(["action": "note_link", "target": target], command: command)]
        case "note_write", "note_append":
            return try parseNoteWrite(command: command, rest: rest, args: args)
        case "ax_query":
            var dict: [String: Any] = ["action": "ax_query"]
            for key in ["query", "role", "title", "label", "value", "identifier"] {
                if let v = args.named[key] { dict[key] = v }
            }
            if let exact = args.named["exact"] { dict["exact"] = exact.lowercased() == "true" || exact == "1" }
            if let limit = args.named["limit"] { dict["limit"] = try requireNumber(limit, command: command, field: "limit") }
            if let first = args.positional.first, args.named["query"] == nil { dict["query"] = first }
            return [try build(dict, command: command)]
        case "ax_actions", "ax_press", "ax_focus", "ax_set_value", "ax_select", "ax_show_menu", "ax_confirm", "ax_raise_window":
            var dict: [String: Any] = ["action": command]
            for key in ["query", "role", "title", "label", "value", "identifier", "id"] {
                if let v = args.named[key] { dict[key] = v }
            }
            if let id = args.named["id"], let number = Int(id) { dict["id"] = number }
            if command == "ax_raise_window", let title = args.positional.first, args.named["title"] == nil { dict["title"] = title }
            if command == "ax_set_value", args.named["value"] == nil, args.positional.count >= 2 {
                dict["value"] = args.positional.dropFirst().joined(separator: " ")
            }
            if args.named["id"] == nil, args.named["query"] == nil, args.named["title"] == nil, let first = args.positional.first, Int(first) == nil {
                if command == "ax_focus" || command == "ax_confirm" { dict["query"] = first }
            }
            return [try build(dict, command: command)]
        case "done", "finish":
            let message = stripQuotes(rest).trimmingCharacters(in: .whitespacesAndNewlines)
            var dict: [String: Any] = ["action": "done"]
            if !message.isEmpty { dict["message"] = message }
            return [try build(dict, command: command)]
        case "stop", "hangup":
            // stop/hangup 是安全/会话停止，不是任务完成；不能伪装成 done 触发状态 completed。
            return [try build(["action": "task_stopped", "reason": command], command: command)]
        default:
            throw LineCommandError.unknownCommand(command: rawCommand, line: trimmed)
        }
    }

    // MARK: 参数辅助

    private static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
    }

    private static func splitFirst(_ text: String) -> (String, String) {
        guard let idx = text.firstIndex(where: { $0.isWhitespace }) else { return (text, "") }
        return (String(text[..<idx]), String(text[text.index(after: idx)...]))
    }

    private static func parseArguments(_ rest: String) -> Arguments {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for ch in rest {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
                continue
            }
            if ch == "," || ch.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        var positional: [String] = []
        var named: [String: String] = [:]
        for token in tokens {
            if let eq = token.firstIndex(of: "=") {
                let key = String(token[..<eq]).lowercased()
                let value = stripQuotes(String(token[token.index(after: eq)...]))
                if !key.isEmpty { named[key] = value }
            } else {
                positional.append(stripQuotes(token))
            }
        }
        return Arguments(positional: positional, named: named)
    }

    private static func stripQuotes(_ text: String) -> String {
        guard text.count >= 2 else { return text }
        if (text.hasPrefix("\"") && text.hasSuffix("\"")) || (text.hasPrefix("'") && text.hasSuffix("'")) {
            return String(text.dropFirst().dropLast())
        }
        return text
    }

    private static func parseNumber(_ token: String) -> Double? {
        let lower = token.lowercased().replacingOccurrences(of: "px", with: "")
        guard let value = Double(lower), value.isFinite else { return nil }
        return value
    }

    private static func requireNumber(_ token: String, command: String, field: String) throws -> Double {
        guard let value = parseNumber(token) else {
            throw LineCommandError.invalidArguments(command: command, detail: "\(field) 不是有效数字: \(token)")
        }
        return value
    }

    private static func numericPositionals(_ args: Arguments, command: String) throws -> [Double] {
        var result: [Double] = []
        for token in args.positional {
            if let v = parseNumber(token) { result.append(v) }
            else { throw LineCommandError.invalidArguments(command: command, detail: "无效数字: \(token)") }
        }
        return result
    }

    private static func requirePoint(_ args: Arguments, command: String) throws -> (Double, Double) {
        if let x = args.named["x"], let y = args.named["y"] {
            return (try requireNumber(x, command: command, field: "x"), try requireNumber(y, command: command, field: "y"))
        }
        let nums = try numericPositionals(args, command: command)
        guard nums.count >= 2 else { throw LineCommandError.missingArguments(command: command, detail: "需要坐标 x,y") }
        return (nums[0], nums[1])
    }

    private static func parsePointList(_ args: Arguments, command: String) throws -> [(Double, Double)] {
        let numbers = try numericPositionals(args, command: command)
        guard numbers.count % 2 == 0 else {
            throw LineCommandError.invalidArguments(command: command, detail: "坐标点需要成对出现 x,y")
        }
        var points: [(Double, Double)] = []
        var i = 0
        while i + 1 < numbers.count {
            points.append((numbers[i], numbers[i + 1]))
            i += 2
        }
        return points
    }

    private static func rectArguments(_ args: Arguments, command: String) throws -> (Double, Double, Double, Double) {
        if let x = args.named["x"], let y = args.named["y"],
           let w = args.named["w"] ?? args.named["width"], let h = args.named["h"] ?? args.named["height"] {
            return (
                try requireNumber(x, command: command, field: "x"),
                try requireNumber(y, command: command, field: "y"),
                try requireNumber(w, command: command, field: "width"),
                try requireNumber(h, command: command, field: "height")
            )
        }
        let nums = try numericPositionals(args, command: command)
        guard nums.count >= 4 else { throw LineCommandError.missingArguments(command: command, detail: "需要 x,y,w,h") }
        return (nums[0], nums[1], nums[2], nums[3])
    }

    private static func scrollDelta(_ args: Arguments, command: String) throws -> (Double, Double) {
        if let dy = args.named["dy"] {
            return (try requireNumber(args.named["dx"] ?? "0", command: command, field: "dx"), try requireNumber(dy, command: command, field: "dy"))
        }
        let nums = try numericPositionals(args, command: command)
        guard !nums.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要 dx,dy 或 dy") }
        if nums.count == 1 { return (0, nums[0]) }
        return (nums[0], nums[1])
    }

    private static func parseDurationMs(_ token: String, command: String) throws -> Double {
        let lower = token.lowercased()
        if lower.hasSuffix("ms") {
            return try requireNumber(String(lower.dropLast(2)), command: command, field: "ms")
        }
        if lower.hasSuffix("s") {
            let seconds = try requireNumber(String(lower.dropLast()), command: command, field: "seconds")
            return seconds * 1000.0
        }
        return try requireNumber(lower, command: command, field: "ms")
    }

    private static func rawText(_ rest: String, command: String) throws -> String {
        let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要文本") }
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") {
            if let data = trimmed.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(String.self, from: data) {
                return decoded
            }
        }
        return trimmed
    }

    private static func splitLeadingNumbers(_ rest: String, count: Int, command: String) throws -> ([Double], String) {
        var idx = rest.startIndex
        var nums: [Double] = []
        for _ in 0..<count {
            while idx < rest.endIndex && (rest[idx] == "," || rest[idx].isWhitespace) {
                idx = rest.index(after: idx)
            }
            var token = ""
            while idx < rest.endIndex && rest[idx] != "," && !rest[idx].isWhitespace {
                token.append(rest[idx])
                idx = rest.index(after: idx)
            }
            guard !token.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "缺少前 \(count) 个数字参数") }
            nums.append(try requireNumber(token, command: command, field: "坐标/尺寸"))
        }
        while idx < rest.endIndex && (rest[idx] == "," || rest[idx].isWhitespace) {
            idx = rest.index(after: idx)
        }
        var tail = String(rest[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let styleKeys: Set<String> = ["color", "size", "background", "bg", "alignment", "align", "opacity", "line_width"]
        while let lastSpace = tail.lastIndex(of: " "), tail.startIndex < lastSpace {
            let lastToken = String(tail[tail.index(after: lastSpace)...])
            guard let eq = lastToken.firstIndex(of: "=") else { break }
            let key = String(lastToken[..<eq]).lowercased()
            guard styleKeys.contains(key) else { break }
            tail = String(tail[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if tail.hasPrefix("\"") && tail.hasSuffix("\"") {
            if let data = tail.data(using: .utf8), let decoded = try? JSONDecoder().decode(String.self, from: data) {
                tail = decoded
            } else {
                tail = stripQuotes(tail)
            }
        }
        return (nums, tail)
    }

    private static func copyStyle(_ args: Arguments, into dict: inout [String: Any]) {
        for key in ["color", "opacity", "line_width", "alignment", "align", "background", "bg"] {
            if let value = args.named[key] { dict[key] = value }
        }
    }

    private static func parseNoteWrite(command: String, rest: String, args: Arguments) throws -> [Action] {
        // 笔记正文含换行等复杂内容时建议 JSON；行命令支持 id=.. text/body=.. 简单形式。
        var dict: [String: Any] = ["action": command]
        if let id = args.named["id"] { dict["id"] = id }
        if let title = args.named["title"] { dict["title"] = title }
        if let body = args.named["body"] ?? args.named["text"] { dict["body"] = body; dict["text"] = body }
        if dict["body"] == nil {
            throw LineCommandError.missingArguments(command: command, detail: "需要 body=... 或改用 JSON 兼容格式（正文含空格/换行时推荐 JSON）")
        }
        _ = rest
        return [try build(dict, command: command)]
    }

    private static func build(_ dict: [String: Any], command: String) throws -> Action {
        do {
            return try ActionParser.parseSingleAction(dict)
        } catch let error as ActionParseError {
            throw LineCommandError.invalidArguments(command: command, detail: error.errorDescription ?? "动作字段无效")
        }
    }
}

// 修正 screenshot_region / focus 的行命令实现：由于上面 switch 里提前调用了占位校验，这里改为补全映射。
extension LineCommandParser {
    fileprivate static func mapScreenshotAndFocus(_ command: String, args: Arguments, rest: String) throws -> [Action] {
        if command == "screenshot_region" {
            let nums = try numericPositionalsPublic(args, command: command)
            var x = 0.0, y = 0.0, w = 0.0, h = 0.0
            if let sx = args.named["x"], let sy = args.named["y"],
               let sw = args.named["w"] ?? args.named["width"], let sh = args.named["h"] ?? args.named["height"] {
                x = try requireNumberPublic(sx, command: command); y = try requireNumberPublic(sy, command: command)
                w = try requireNumberPublic(sw, command: command); h = try requireNumberPublic(sh, command: command)
            } else if nums.count >= 4 {
                x = nums[0]; y = nums[1]; w = nums[2]; h = nums[3]
            } else {
                throw LineCommandError.missingArguments(command: command, detail: "需要 x,y,w,h")
            }
            var dict: [String: Any] = ["action": "screenshot_region", "x": x, "y": y, "width": w, "height": h]
            if args.positional.contains(where: { ["clipboard", "clip", "copy"].contains($0.lowercased()) }) || args.named["clipboard"] == "true" || args.named["to_clipboard"] == "true" {
                dict["to_clipboard"] = true
            }
            if let out = args.named["out"] ?? args.named["path"] { dict["out"] = out }
            return [try build(dict, command: command)]
        }
        if command == "focus" {
            let target = args.positional.first ?? args.named["target"] ?? ""
            guard !target.isEmpty else { throw LineCommandError.missingArguments(command: command, detail: "需要 target") }
            var dict: [String: Any] = ["action": "focus", "target": target]
            if let app = args.named["app"] ?? (args.positional.count > 1 ? args.positional[1] : nil) { dict["app"] = app }
            return [try build(dict, command: command)]
        }
        _ = rest
        throw LineCommandError.unknownCommand(command: command, line: "")
    }

    private static func numericPositionalsPublic(_ args: Arguments, command: String) throws -> [Double] {
        var out: [Double] = []
        for token in args.positional {
            if let d = Double(token) { out.append(d) }
            else if ["clipboard", "clip", "copy"].contains(token.lowercased()) { continue }
            else { throw LineCommandError.invalidArguments(command: command, detail: "无效数字: \(token)") }
        }
        return out
    }

    private static func requireNumberPublic(_ token: String, command: String) throws -> Double {
        guard let d = Double(token), d.isFinite else { throw LineCommandError.invalidArguments(command: command, detail: "无效数字: \(token)") }
        return d
    }
}

// MARK: - 流式命令解析状态机

public enum CommandStreamEvent: Equatable {
    case action(Action, rawLine: String)
    case parseError(String)
}

/// 处理模型流式输出：优先行命令逐行边收边产出；首字符为 JSON 时切换旧 JSON 解析兼容。
/// 解析失败不会静默执行：记录明确错误并在流结束/无已产出动作时报告（若全文实际是 JSON 则回退 JSON）。
public struct StreamingCommandParser: Sendable {
    private enum Mode: Sendable { case undecided, line, json }

    private var mode: Mode = .undecided
    private var decisionBuffer = ""
    private var lineBuffer = ""
    private var raw = ""
    private var aborted = false
    private var pendingError: String?
    private var emittedActionCount = 0
    private var finished = false
    /// 未标记的自然语言/说明行数（只做审计计数，绝不进入动作或回复气泡）。
    public private(set) var ignoredUnmarkedLineCount = 0
    private var doneSeen = false

    public init() {}

    public var rawContent: String { raw }
    public var emittedActions: Int { emittedActionCount }
    public mutating func reset() {
        mode = .undecided
        decisionBuffer = ""
        lineBuffer = ""
        raw = ""
        aborted = false
        pendingError = nil
        emittedActionCount = 0
        finished = false
        ignoredUnmarkedLineCount = 0
        doneSeen = false
    }

    public mutating func consume(_ delta: String) -> [CommandStreamEvent] {
        guard !finished, !delta.isEmpty else { return [] }
        raw += delta
        if aborted { return [] }
        switch mode {
        case .json:
            return []
        case .line:
            lineBuffer += delta
            return drainLines()
        case .undecided:
            decisionBuffer += delta
            return decideIfPossible()
        }
    }

    /// `truncated=true` 表示上游 finish_reason 为 length/content_filter：禁止执行末尾未换行/半截命令。
    public mutating func finish(truncated: Bool = false) -> [CommandStreamEvent] {
        guard !finished else { return [] }
        finished = true
        if truncated {
            lineBuffer = ""
            decisionBuffer = ""
            aborted = true
            let message = "模型输出被截断（finish_reason=length/content_filter），已停止执行不完整尾部"
            pendingError = message
            return [.parseError(message)]
        }
        var events: [CommandStreamEvent] = []
        switch mode {
        case .undecided:
            let trimmed = decisionBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return [] }
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.lowercased().hasPrefix("```json") {
                mode = .json
            } else {
                // 去掉可能的围栏头后按行解析
                decisionBuffer = stripFenceHeader(decisionBuffer)
                mode = .line
                lineBuffer += decisionBuffer
                decisionBuffer = ""
                events.append(contentsOf: drainLines())
            }
        case .line:
            if !aborted, !lineBuffer.isEmpty {
                let line = lineBuffer
                lineBuffer = ""
                events.append(contentsOf: processLine(line))
            }
        case .json:
            break
        }

        if aborted {
            if emittedActionCount == 0, let jsonActions = tryJSONFallback() {
                for (idx, action) in jsonActions.enumerated() {
                    if doneSeen { break }
                    emit(action, rawLine: idx == 0 ? preview(raw) : "json[\(idx)]", into: &events)
                }
                aborted = false
                pendingError = nil
            } else if let error = pendingError {
                events.append(.parseError(error))
            }
            return events
        }

        if mode == .json {
            if let actions = tryJSONFallback() {
                for (idx, action) in actions.enumerated() {
                    if doneSeen { break }
                    emit(action, rawLine: idx == 0 ? preview(raw) : "json[\(idx)]", into: &events)
                }
            } else if emittedActionCount == 0 {
                events.append(.parseError(pendingError ?? "模型输出不是有效 JSON 动作数组"))
            }
        }
        if !aborted,
           emittedActionCount == 0,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !events.contains(where: { if case .parseError = $0 { return true } else { return false } }) {
            let message = ignoredUnmarkedLineCount > 0
                ? "模型输出只有未标记文字，没有任何可执行命令或显式 done（未标记文字不会进入回复气泡）"
                : "模型输出未包含可执行命令或显式 done（复杂动作可用 JSON 兼容格式）"
            events.append(.parseError(pendingError ?? message))
        }
        return events
    }

    // MARK: 内部

    private mutating func decideIfPossible() -> [CommandStreamEvent] {
        let trimmedLeading = decisionBuffer.drop(while: { $0.isWhitespace })
        guard let first = trimmedLeading.first else { return [] }
        if first == "{" || first == "[" {
            mode = .json
            decisionBuffer = ""
            return []
        }
        if first == "`" || first == "#" || first == "/" {
            // 需要看到第一行才能判断是否围栏/注释；非围栏普通行也可快速进入 line 模式。
            guard let newline = decisionBuffer.firstIndex(of: "\n") else { return [] }
            let header = String(decisionBuffer[...newline]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if header.hasPrefix("```") {
                decisionBuffer.removeSubrange(...newline)
                if header.contains("json") {
                    mode = .json
                    decisionBuffer = ""
                } else {
                    mode = .line
                    lineBuffer += decisionBuffer
                    decisionBuffer = ""
                    return drainLines()
                }
                return []
            }
            mode = .line
            lineBuffer += decisionBuffer
            decisionBuffer = ""
            return drainLines()
        }
        // 普通行命令：尽早进入 line 模式，避免等待整段输出。
        mode = .line
        lineBuffer += decisionBuffer
        decisionBuffer = ""
        return drainLines()
    }

    private mutating func drainLines() -> [CommandStreamEvent] {
        var events: [CommandStreamEvent] = []
        while !aborted, let newline = lineBuffer.firstIndex(of: "\n") {
            var line = String(lineBuffer[..<newline])
            lineBuffer.removeSubrange(...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            events.append(contentsOf: processLine(line))
        }
        return events
    }

    private mutating func processLine(_ line: String) -> [CommandStreamEvent] {
        guard !aborted, !doneSeen else { return [] }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("```") || trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
            return []
        }
        // 严格协议：只有“命令词开头”的行或 JSON 动作行才按命令解析。
        // 其它行（中文说明、计划、思考、裸文字等）是未标记文字：流中静默忽略，
        // 不执行、不作为命令、绝不自动提升为 done 回答；整段只有此类文字时在 finish 报解析错误。
        if !Self.looksLikeCommandLine(trimmed) {
            ignoredUnmarkedLineCount += 1
            return []
        }
        do {
            let actions = try LineCommandParser.parse(line: line)
            var events: [CommandStreamEvent] = []
            for action in actions {
                if doneSeen { break }
                emit(action, rawLine: trimmed, into: &events)
            }
            return events
        } catch let error as LineCommandError {
            // 命令词拼写错误、缺参数、非法参数继续安全失败，不静默忽略。
            aborted = true
            pendingError = error.errorDescription ?? error.localizedDescription
            return []
        } catch {
            aborted = true
            pendingError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return []
        }
    }

    /// 统一产出动作：只有显式 done 的 message 才归一成单行回答并立即终止；
    /// 其它动作（含 type 文本、draw_text 文本等参数）绝不进入回答，也绝不视为 done。
    private mutating func emit(_ action: Action, rawLine: String, into events: inout [CommandStreamEvent]) {
        guard !doneSeen else { return }
        if case .done(let message) = action {
            let answer = FinalReplyText.normalize(message ?? "")
            doneSeen = true
            emittedActionCount += 1
            events.append(.action(.done(message: answer.isEmpty ? nil : answer), rawLine: rawLine))
            return
        }
        if case .taskStopped = action {
            doneSeen = true
            emittedActionCount += 1
            events.append(.action(action, rawLine: rawLine))
            return
        }
        emittedActionCount += 1
        events.append(.action(action, rawLine: rawLine))
    }

    /// 命令协议词法：JSON 动作行或首词为 ASCII 标识符（字母开头，仅字母/数字/_/-）。
    /// 用于区分“命令/拼写错误”和未标记自然语言，不猜测句子语义。
    private static func looksLikeCommandLine(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return true }
        let firstToken = trimmed.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        guard let first = firstToken.unicodeScalars.first else { return false }
        guard first.value < 0x80, CharacterSet.letters.contains(first) else { return false }
        return firstToken.unicodeScalars.allSatisfy { scalar in
            guard scalar.value < 0x80 else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-"
        }
    }

    private func tryJSONFallback() -> [Action]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let actions = try? ActionParser.parse(trimmed), !actions.isEmpty {
            return actions
        }
        return nil
    }

    private mutating func drainAllRemainingAfterDecision() -> [CommandStreamEvent] {
        var events: [CommandStreamEvent] = []
        if !decisionBuffer.isEmpty {
            lineBuffer += decisionBuffer
            decisionBuffer = ""
        }
        events.append(contentsOf: drainLines())
        return events
    }

    private func stripFenceHeader(_ text: String) -> String {
        let trimmed = text
        guard trimmed.hasPrefix("```") else { return text }
        guard let newline = trimmed.firstIndex(of: "\n") else { return "" }
        return String(trimmed[trimmed.index(after: newline)...])
    }

    private func preview(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 80 ? String(trimmed.prefix(80)) + "…" : trimmed
    }
}
