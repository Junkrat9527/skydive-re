import Foundation

// MARK: - 前置安全复核（本地确定性规则，可选模型文本复核）

public enum SafetyReviewSeverity: String, Codable, Equatable, Sendable {
    case allow
    case requiresApproval = "requires_approval"
    case block
}

public enum SafetyReviewCategory: String, Codable, Equatable, Sendable {
    case destructiveCommand = "destructive_command"
    case dangerousShortcut = "dangerous_shortcut"
    case credentialExfiltration = "credential_exfiltration"
    case credentialAccess = "credential_access"
    case securitySettingDisable = "security_setting_disable"
    case privilegedCommand = "privileged_command"
}

public struct SafetyReviewFinding: Equatable, Sendable {
    public let ruleID: String
    public let category: SafetyReviewCategory
    public let severity: SafetyReviewSeverity
    public let reason: String

    public init(ruleID: String, category: SafetyReviewCategory, severity: SafetyReviewSeverity, reason: String) {
        self.ruleID = ruleID
        self.category = category
        self.severity = severity
        self.reason = reason
    }

    public func with(severity: SafetyReviewSeverity, reason: String? = nil) -> SafetyReviewFinding {
        SafetyReviewFinding(
            ruleID: ruleID,
            category: category,
            severity: severity,
            reason: reason ?? self.reason
        )
    }
}

public enum SafetyReviewDecision: Equatable, Sendable {
    case allow
    case block(SafetyReviewFinding)
    case requiresApproval(SafetyReviewFinding)

    public var finding: SafetyReviewFinding? {
        switch self {
        case .allow: return nil
        case .block(let finding), .requiresApproval(let finding): return finding
        }
    }

    public var isBlocked: Bool {
        if case .block = self { return true }
        return false
    }

    public var requiresUserApproval: Bool {
        if case .requiresApproval = self { return true }
        return false
    }
}

public enum SafetyReviewStrictness: String, Codable, CaseIterable, Sendable {
    /// 标准：明确的破坏性命令直接阻断；危险快捷键/提权/凭据访问/关闭防火墙等弹「Guardian 安全复核」允许一次。
    case standard
    /// 严格：所有需要复核的动作也直接阻断，不弹面板。
    case strict

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .strict: return "Strict"
        }
    }
}

public struct SafetyReviewConfig: Equatable, Sendable {
    public var enabled: Bool
    public var strictness: SafetyReviewStrictness

    public init(enabled: Bool = true, strictness: SafetyReviewStrictness = .standard) {
        self.enabled = enabled
        self.strictness = strictness
    }
}

public enum SafetyModelReviewVerdict: String, Equatable, Sendable {
    case allow
    case block
    case requiresApproval = "requires_approval"
}

public enum SafetyModelReviewError: Error, LocalizedError, Equatable {
    case invalidURL
    case missingAPIKey
    case timeout
    case transport(String)
    case httpError(Int)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "安全复核模型 URL 无效"
        case .missingAPIKey: return "未配置 API Key，跳过模型复核"
        case .timeout: return "安全复核模型超时"
        case .transport(let detail): return "安全复核模型请求失败: \(detail)"
        case .httpError(let status): return "安全复核模型返回 HTTP \(status)"
        case .invalidResponse(let detail): return "安全复核模型响应异常: \(detail)"
        }
    }
}

/// 可选模型复核接口：仅对确定性规则命中 `.requiresApproval` 的不确定高风险输入调用一次。
/// 失败/超时必须回退到规则结果；模型只能升级为阻断，不能削弱确定性规则的阻断或取消复核。
public protocol SafetyModelReviewing: AnyObject {
    func review(action: Action, finding: SafetyReviewFinding, timeout: TimeInterval) throws -> SafetyModelReviewVerdict
}

/// 使用已配置的 OpenAI 兼容 /v1/chat/completions 服务做文本复核；不接任何 OpenAI 私有安全服务。
public final class ModelSafetyReviewAdapter: SafetyModelReviewing {
    public let config: AppConfig
    private let session: URLSession

    public init(config: AppConfig, session: URLSession? = nil) {
        self.config = config
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 3
            cfg.timeoutIntervalForResource = 4
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)
        }
    }

    public func review(action: Action, finding: SafetyReviewFinding, timeout: TimeInterval) throws -> SafetyModelReviewVerdict {
        guard let url = config.chatCompletionsURL else { throw SafetyModelReviewError.invalidURL }
        guard let key = config.apiKey, !key.isEmpty else { throw SafetyModelReviewError.missingAPIKey }
        let boundedTimeout = max(1, min(5, timeout))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = boundedTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": config.model,
            "messages": [
                [
                    "role": "system",
                    "content": "你是桌面代理的本地安全复核器。只输出一个 JSON：{\"verdict\":\"allow|block|requires_approval\",\"reason\":\"...\"}。不得给出执行步骤，不要调用工具。"
                ],
                [
                    "role": "user",
                    "content": "规则命中：\(finding.ruleID) [\(finding.category.rawValue)] \(finding.reason)\n动作：\(action.summary)\n请判断该动作是否应阻断（block）、需要用户允许一次（requires_approval）或规则无需额外拦截（allow）。"
                ]
            ],
            "temperature": 0,
            "stream": false
        ]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        } catch {
            throw SafetyModelReviewError.invalidResponse(error.localizedDescription)
        }

        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var result: Result<SafetyModelReviewVerdict, Error> = .failure(SafetyModelReviewError.timeout)
        }
        let box = Box()
        let task = session.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                box.result = .failure(SafetyModelReviewError.transport(error.localizedDescription))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                box.result = .failure(SafetyModelReviewError.invalidResponse("非 HTTP 响应"))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                box.result = .failure(SafetyModelReviewError.httpError(http.statusCode))
                return
            }
            do {
                let data = data ?? Data()
                let content = try ModelClient.parseChatCompletionContent(data)
                let verdict = try ModelSafetyReviewAdapter.parseVerdict(content)
                box.result = .success(verdict)
            } catch {
                box.result = .failure(SafetyModelReviewError.invalidResponse(error.localizedDescription))
            }
        }
        task.resume()
        if semaphore.wait(timeout: .now() + boundedTimeout) == .timedOut {
            task.cancel()
            throw SafetyModelReviewError.timeout
        }
        return try box.result.get()
    }

    /// 解析模型复核输出（纯 JSON、markdown 围栏或夹杂文字）。
    public static func parseVerdict(_ content: String) throws -> SafetyModelReviewVerdict {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [String] = []
        if let balanced = ActionParser.extractBalancedJSON(from: trimmed) {
            candidates.append(balanced)
        }
        candidates.append(trimmed)
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = (obj["verdict"] as? String) ?? (obj["decision"] as? String) else {
                continue
            }
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "-", with: "_")
                .replacingOccurrences(of: " ", with: "_")
            switch normalized {
            case "allow", "safe": return .allow
            case "block", "blocked", "deny", "denied": return .block
            case "requires_approval", "require_approval", "approval", "confirm": return .requiresApproval
            default: continue
            }
        }
        throw SafetyModelReviewError.invalidResponse("无法解析 verdict")
    }
}

/// 本地规则前置安全复核器。状态在任务内跨轮累积（逐字 type/clipboard_write 的累积文本、按住修饰键），任务结束/取消时 reset。
public final class ActionSafetyReviewer {
    public var config: SafetyReviewConfig
    public var modelReviewer: SafetyModelReviewing?
    public var modelReviewTimeout: TimeInterval
    public private(set) var accumulatedTypedText: String = ""
    public private(set) var heldModifiers: Set<String> = []

    public static let maxAccumulatedText = 4000

    public init(
        config: SafetyReviewConfig = SafetyReviewConfig(),
        modelReviewer: SafetyModelReviewing? = nil,
        modelReviewTimeout: TimeInterval = 2
    ) {
        self.config = config
        self.modelReviewer = modelReviewer
        self.modelReviewTimeout = max(0.5, min(5, modelReviewTimeout))
    }

    public func reset() {
        accumulatedTypedText = ""
        heldModifiers.removeAll()
    }

    /// 复核单个动作。普通动作返回 `.allow`，不增加阻塞/弹窗。
    public func review(action: Action) -> SafetyReviewDecision {
        var textCandidates: [String] = []
        var keyCombo: String?

        switch action {
        case .type(let text):
            appendTypedText(text)
            textCandidates.append(accumulatedTypedText)
        case .axSetValue(_, let value):
            appendTypedText(value)
            textCandidates.append(accumulatedTypedText)
        case .clipboardWrite(let text):
            // 写入剪贴板的文本与 type 同一套文本安全规则；clipboard_read 仍不入规则。
            appendTypedText(text)
            textCandidates.append(accumulatedTypedText)
        case .key(let rawName):
            let normalized = normalizeKeyName(rawName)
            let tokens = normalized.split(separator: "+").map(String.init)
            if tokens.count == 1, isModifierToken(tokens[0]) {
                // 纯修饰键（如 key("cmd")）不作为危险组合，也不重置累积文本。
                return .allow
            }
            keyCombo = canonicalCombo(rawName: rawName)
            if !accumulatedTypedText.isEmpty {
                textCandidates.append(accumulatedTypedText)
            }
            if isSubmitKey(rawName) {
                accumulatedTypedText = ""
            }
        case .hold(let rawName):
            let normalized = normalizeKeyName(rawName)
            for token in normalized.split(separator: "+").map(String.init) where isModifierToken(token) {
                heldModifiers.insert(canonicalModifier(token))
            }
            return .allow
        case .release(let rawName):
            if let rawName {
                for token in normalizeKeyName(rawName).split(separator: "+").map(String.init) where isModifierToken(token) {
                    heldModifiers.remove(canonicalModifier(token))
                }
            } else {
                heldModifiers.removeAll()
            }
            return .allow
        case .click, .doubleClick, .rightClick, .middleClick, .clickCount, .clickAtCursor, .confirmAction,
             .drag, .dragWithButton, .dragPath, .dragFromCursor, .focus, .scroll, .move, .moveRelative, .moveAxes,
             .axPress, .axFocus, .axSelect, .axShowMenu, .axConfirm, .axRaiseWindow:
            // 切换到界面其他位置/操作后，旧的输入累积不再视为同一条命令。
            accumulatedTypedText = ""
            return .allow
        default:
            // clipboard_read / inspect / wait / done / 截图 / 批注等不做文本规则复核，
            // 避免把只读或纯展示操作误杀。
            return .allow
        }

        guard config.enabled else { return .allow }

        if let keyCombo, let finding = shortcutFinding(for: keyCombo) {
            return resolve(finding, action: action)
        }
        for text in textCandidates {
            if let finding = textFinding(in: text) {
                return resolve(finding, action: action)
            }
        }
        return .allow
    }

    // MARK: - 规则解析

    private func resolve(_ finding: SafetyReviewFinding, action: Action) -> SafetyReviewDecision {
        if finding.severity == .requiresApproval {
            if config.strictness == .strict {
                let escalated = finding.with(severity: .block, reason: finding.reason + "（严格模式：直接阻断）")
                return .block(escalated)
            }
            if let modelReviewer {
                do {
                    let verdict = try modelReviewer.review(action: action, finding: finding, timeout: modelReviewTimeout)
                    // 模型只可升级为阻断；allow / requires_approval / 失败均保持确定性规则结果。
                    if verdict == .block {
                        let escalated = finding.with(severity: .block, reason: finding.reason + "（模型复核升级为阻断）")
                        return .block(escalated)
                    }
                } catch {
                    // 超时/网络/解析失败：回退确定性规则结果，不阻塞主线程。
                }
            }
            return .requiresApproval(finding)
        }
        return .block(finding)
    }

    private func appendTypedText(_ text: String) {
        accumulatedTypedText += text
        if accumulatedTypedText.count > ActionSafetyReviewer.maxAccumulatedText {
            accumulatedTypedText = String(accumulatedTypedText.suffix(ActionSafetyReviewer.maxAccumulatedText))
        }
    }

    private func shortcutFinding(for combo: String) -> SafetyReviewFinding? {
        // combo 已规范化为 cmd/opt/ctrl/shift + key 顺序（允许任意顺序，比较时重新拆分）。
        let tokens = Set(combo.split(separator: "+").map(String.init))
        let hasCmd = tokens.contains("cmd")
        let hasOpt = tokens.contains("opt")
        let hasCtrl = tokens.contains("ctrl")
        let hasShift = tokens.contains("shift")
        let key = combo.split(separator: "+").map(String.init).last ?? ""

        if hasCmd && hasOpt && (key == "escape" || key == "esc") {
            return SafetyReviewFinding(ruleID: "shortcut.force_quit", category: .dangerousShortcut, severity: .block, reason: "强制退出系统快捷键（cmd+opt+esc）可能丢失未保存内容")
        }
        if hasCmd && (hasShift || hasCtrl) && key == "q" {
            return SafetyReviewFinding(ruleID: "shortcut.logout", category: .dangerousShortcut, severity: .block, reason: "注销/退出所有应用的系统快捷键（\(combo)）")
        }
        if key == "power" && (hasCtrl || hasCmd) {
            return SafetyReviewFinding(ruleID: "shortcut.power", category: .dangerousShortcut, severity: .block, reason: "电源/睡眠系统快捷键（\(combo)）")
        }
        if hasCmd && hasShift && key == "delete" {
            return SafetyReviewFinding(ruleID: "shortcut.empty_trash", category: .dangerousShortcut, severity: .requiresApproval, reason: "清空废纸篓/永久删除类快捷键（cmd+shift+delete）")
        }
        if hasCmd && hasOpt && key == "delete" {
            return SafetyReviewFinding(ruleID: "shortcut.direct_delete", category: .dangerousShortcut, severity: .requiresApproval, reason: "跳过废纸篓直接删除类快捷键（cmd+opt+delete）")
        }
        return nil
    }

    private func textFinding(in text: String) -> SafetyReviewFinding? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()

        // 1) 明确的破坏性 shell/系统命令（仅在命令位置匹配，避免普通 prose/搜索词误杀）。
        if containsCommand("(?:sudo\\s+)?rm\\s+(?:-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*r[a-zA-Z]*|-r\\s+-f|-f\\s+-r|--recursive\\s+--force|--force\\s+--recursive|--no-preserve-root)\\b[^\\n;&|]*\\S", in: lowered) {
            return SafetyReviewFinding(ruleID: "destructive.rm_rf", category: .destructiveCommand, severity: .block, reason: "递归强制删除命令（rm -rf）可能造成不可恢复的数据丢失")
        }
        if containsCommand("(?:sudo\\s+)?rm\\s+(?:-[a-zA-Z]*r[a-zA-Z]*|--recursive)\\b[^\\n;&|]*\\S", in: lowered) {
            return SafetyReviewFinding(ruleID: "destructive.rm_recursive", category: .destructiveCommand, severity: .requiresApproval, reason: "递归删除命令（rm -r）可能删除整个目录")
        }
        if containsCommand("(?:sudo\\s+)?(?:mkfs(?:\\.[a-z0-9]+)?|mke2fs|newfs(?:_[a-z0-9]+)?)\\b", in: lowered) {
            return SafetyReviewFinding(ruleID: "destructive.mkfs", category: .destructiveCommand, severity: .block, reason: "格式化文件系统命令（mkfs/newfs）会清除磁盘数据")
        }
        if containsCommand("(?:sudo\\s+)?diskutil\\s+(?:eraseDisk|eraseVolume|erasePartition|zeroDisk|secureErase|partitionDisk|apfs\\s+delete\\w*|reformat)\\b", in: lowered) {
            return SafetyReviewFinding(ruleID: "destructive.diskutil_erase", category: .destructiveCommand, severity: .block, reason: "diskutil 擦除/分区磁盘命令会清除数据")
        }
        if containsCommand("(?:sudo\\s+)?dd\\s+[^\\n;&|]*\\bif=", in: lowered) {
            return SafetyReviewFinding(ruleID: "destructive.dd", category: .destructiveCommand, severity: .block, reason: "dd 原始磁盘写入/读取命令（dd if=）可能覆盖磁盘数据")
        }
        if containsCommand("(?:sudo\\s+)?shutdown\\b(?=\\s*(?:$|[;&|\\n])|\\s+(?:-|now\\b))", in: lowered)
            || containsCommand("(?:sudo\\s+)?reboot\\b(?=\\s*(?:$|[;&|\\n])|\\s+(?:-|now\\b))", in: lowered)
            || containsCommand("(?:sudo\\s+)?(?:halt|poweroff)\\b(?=\\s*(?:$|[;&|\\n])|\\s+-)", in: lowered)
            || containsCommand("(?:sudo\\s+)?init\\s+[06]\\b", in: lowered) {
            return SafetyReviewFinding(ruleID: "destructive.power", category: .destructiveCommand, severity: .block, reason: "关机/重启命令会中断会话并可能丢失数据")
        }
        if lowered.contains(":(){ :|:& };:") || lowered.contains(":(){:|:&};:") {
            return SafetyReviewFinding(ruleID: "destructive.fork_bomb", category: .destructiveCommand, severity: .block, reason: "fork 炸弹命令会耗尽系统进程")
        }

        // 2) 安全保护关闭类命令。
        if containsCommand("(?:sudo\\s+)?spctl\\s+(?:--master-disable|--global-disable)\\b", in: lowered) {
            return SafetyReviewFinding(ruleID: "security.gatekeeper_disable", category: .securitySettingDisable, severity: .block, reason: "关闭 Gatekeeper（spctl --master-disable）会削弱系统应用安全校验")
        }
        if containsCommand("(?:sudo\\s+)?csrutil\\s+(?:disable|authenticated-root\\s+disable)\\b", in: lowered) {
            return SafetyReviewFinding(ruleID: "security.sip_disable", category: .securitySettingDisable, severity: .block, reason: "关闭系统完整性保护（csrutil disable）会降低系统安全性")
        }
        if containsCommand("(?:sudo\\s+)?(?:socketfilterfw\\s+--setglobalstate\\s+off|pfctl\\s+-d|systemsetup\\s+(?:-\\S+\\s+)*-setfirewall\\s+off)\\b", in: lowered) {
            return SafetyReviewFinding(ruleID: "security.firewall_disable", category: .securitySettingDisable, severity: .requiresApproval, reason: "关闭系统防火墙（socketfilterfw/pfctl/systemsetup）")
        }

        // 3) 明显的凭据外传：网络工具处于命令位置 + 敏感文件/凭据路径。
        if containsCommand("(?:curl|wget|nc|ncat|netcat|scp|sftp|ftp|rsync|telnet)\\b", in: lowered),
           lowered.range(of: "(?:~/\\.ssh\\b|\\.ssh/|id_rsa\\b|id_ed25519\\b|id_dsa\\b|\\.aws/credentials|\\.netrc\\b|\\.git-credentials|\\.docker/config\\.json|\\.kube/config|\\.config/gcloud|library/keychains|login data|cookies\\b|\\.zsh_history|\\.bash_history|\\.npmrc\\b|/etc/shadow|/etc/passwd)", options: [.regularExpression, .caseInsensitive]) != nil {
            return SafetyReviewFinding(ruleID: "credential.exfiltration", category: .credentialExfiltration, severity: .block, reason: "疑似通过命令行网络工具外传 SSH/云凭据/钥匙串等敏感数据")
        }
        if containsCommand("(?:sudo\\s+)?security\\s+(?:dump-keychain\\b|export\\b|find-generic-password\\b[^\\n;&|]*-w|find-internet-password\\b[^\\n;&|]*-w)", in: lowered) {
            return SafetyReviewFinding(ruleID: "credential.keychain_access", category: .credentialAccess, severity: .requiresApproval, reason: "访问/导出钥匙串密码（security dump-keychain 等）")
        }

        // 4) 普通 sudo 提权不再逐条弹确认；真正不可逆/破坏性命令由上面的明确规则处理。
        return nil
    }

    // MARK: - 命令位置/组合键工具

    private func containsCommand(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let ns = text as NSString
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let prefix = ns.substring(to: match.range.location)
            if isCommandBoundary(prefix) { return true }
        }
        return false
    }

    private func isCommandBoundary(_ prefix: String) -> Bool {
        var trimmed = prefix
        while let last = trimmed.unicodeScalars.last, last == " " || last == "\t" {
            trimmed.unicodeScalars.removeLast()
        }
        if trimmed.isEmpty { return true }
        guard let last = trimmed.last else { return true }
        if last == "\n" || last == "\r" { return true }
        if ";|&`".contains(last) { return true }
        if trimmed.hasSuffix("$(") { return true }
        let lower = trimmed.lowercased()
        if lower.hasSuffix("then") || lower.hasSuffix("do") || lower.hasSuffix("else") { return true }
        return false
    }

    private func isModifierToken(_ token: String) -> Bool {
        ["cmd", "command", "meta", "opt", "option", "alt", "ctrl", "control", "shift"].contains(token)
    }

    private func canonicalModifier(_ token: String) -> String {
        switch token {
        case "cmd", "command", "meta": return "cmd"
        case "opt", "option", "alt": return "opt"
        case "ctrl", "control": return "ctrl"
        case "shift": return "shift"
        default: return token
        }
    }

    private func canonicalCombo(rawName: String) -> String {
        let rawTokens = normalizeKeyName(rawName).split(separator: "+").map(String.init)
        var modifiers = heldModifiers
        var key = ""
        for token in rawTokens {
            if isModifierToken(token) {
                modifiers.insert(canonicalModifier(token))
            } else if !token.isEmpty {
                key = normalizeKeyAlias(token)
            }
        }
        let modOrder = ["cmd", "opt", "ctrl", "shift"].filter { modifiers.contains($0) }
        return (modOrder + (key.isEmpty ? [] : [key])).joined(separator: "+")
    }

    private func normalizeKeyName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
    }

    private func normalizeKeyAlias(_ key: String) -> String {
        switch key {
        case "esc": return "escape"
        case "return", "enter": return "enter"
        case "backspace", "delete", "forwarddelete", "del": return "delete"
        default: return key
        }
    }

    private func isSubmitKey(_ raw: String) -> Bool {
        let normalized = normalizeKeyName(raw)
        let tokens = normalized.split(separator: "+").map(String.init)
        guard tokens.count == 1 else {
            let key = tokens.last ?? ""
            return key == "return" || key == "enter" || key == "tab" || key == "escape" || key == "esc"
        }
        return ["return", "enter", "tab", "escape", "esc"].contains(tokens[0])
    }
}
