import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import SkydiveRECore
import Darwin

struct CLIArgs {
    var command: String = "help"
    var positionals: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []
}

let valueOptions: Set<String> = [
    "--out", "--image", "--max-edge", "--quality", "--max-steps", "--delay",
    "--save-dir", "--log", "--config", "--model", "--api-base", "--timeout",
    "--max-actions", "--max-wait-ms", "--max-type-length",
    "--change-timeout", "--poll-interval", "--change-threshold", "--confirm-timeout",
    "--seconds", "--interval", "--out-dir", "--file", "--ws",
    "--asr-base", "--asr-model", "--input", "--speed", "--display",
    "--fps", "--resolution", "--codec", "--audio", "--audio-mode",
    "--mic-gain", "--system-gain", "--rotation", "--trailing",
    "--title", "--body", "--text", "--id", "--task", "--extend",
    "--notes-dir", "--workspace-file", "--checkpoint",
    "--query", "--role", "--label", "--value", "--identifier",
    "--limit", "--max-nodes", "--max-depth", "--timeout-ms", "--max-chars",
    "--say", "--policy", "--rate", "--volume", "--voice", "--origin", "--event",
    "--name", "--step"
]

let flagOptions: Set<String> = [
    "--dry-run", "--request-permission", "--json", "--help", "-h", "--request", "--version",
    "--check", "--asr-batch-fallback", "--no-cursor", "--separate-tracks",
    "--include-context", "--no-include-context", "--list",
    "--exact", "--case-sensitive", "--no-menus", "--voices",
    "--status", "--reset"
]

func parseCLI(_ raw: [String]) throws -> CLIArgs {
    var args = CLIArgs()
    var index = 0
    var positionalStarted = false
    while index < raw.count {
        let token = raw[index]
        if token == "--" {
            args.positionals.append(contentsOf: raw[(index + 1)...])
            break
        }
        if token.hasPrefix("--") || token == "-h" {
            var name = token
            var inlineValue: String?
            if let eq = token.firstIndex(of: "=") {
                name = String(token[..<eq])
                inlineValue = String(token[token.index(after: eq)...])
            }
            if flagOptions.contains(name) {
                if let inlineValue {
                    throw CLIError.message("选项 \(name) 不接受值: \(inlineValue)")
                }
                args.flags.insert(name)
                index += 1
                continue
            }
            if valueOptions.contains(name) {
                if let inlineValue {
                    args.options[name] = inlineValue
                    index += 1
                } else {
                    guard index + 1 < raw.count else {
                        throw CLIError.message("选项 \(name) 缺少参数值")
                    }
                    args.options[name] = raw[index + 1]
                    index += 2
                }
                continue
            }
            if !positionalStarted {
                throw CLIError.message("未知选项: \(token)")
            }
        }
        if !positionalStarted {
            args.command = token
            positionalStarted = true
        } else {
            args.positionals.append(token)
        }
        index += 1
    }
    return args
}

enum CLIError: Error, LocalizedError {
    case message(String)
    case exitCode(Int, String)

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .exitCode(_, let m): return m
        }
    }
}

func printUsage() {
    print("""
    skydive-re — macOS 15 clean-room 屏幕代理（连接用户配置的 OpenAI 兼容模型服务）

    用法:
      skydive-re permissions [--request]           查看/请求屏幕录制、辅助功能、事件注入、麦克风权限，并显示 Full Disk Access 手动指引
      skydive-re onboarding [--status] [--reset]   查看/重置首次引导完成标记（仅 settings.json，不重置 macOS TCC 权限）
      skydive-re ink list|show|save|delete|clear|replay [args]
                                                    笔迹回放库（默认 ~/.local/share/skydive-re/ink/；SKYDIVE_INK_DIR 可隔离）：
                                                    list 列出会话；show <id> 查看摘要；save --file ink.json [--name 名称] 保存；
                                                    delete <id> 删除；clear 清空；replay <id> [--step N] 离线打印逐步回放
      skydive-re displays                          列出所有在线显示器（id/UUID/全局范围/像素/缩放/主屏）与当前光标所在屏
      skydive-re capture [--out FILE] [--max-edge 1280] [--quality 0.7] [--request-permission]
                          [--display mouse|main|<displayUUID>|<displayID>] [--no-cursor]
                          [--stream] [--fps 3]
                                                    抓取选中显示器一帧（默认跟随设置：跟随鼠标），缩放并保存 JPEG；
                                                    --stream 一次性验证常驻 SCStream（取一帧后立即停止，不循环），失败回退单帧
      skydive-re ax [--query TEXT] [--role ROLE] [--title TEXT] [--label TEXT] [--value TEXT]
                     [--identifier TEXT] [--exact] [--case-sensitive] [--limit N] [--id ELEMENT_ID]
                     [--max-nodes 200] [--max-depth 10] [--timeout-ms 1200] [--max-chars 3000]
                     [--no-menus] [--json]
                                                    只读查询前台应用 AX 元素树（一次即退，不循环/不注入/不弹权限框；
                                                     查询条件为空时输出紧凑界面快照；--id 查看单个元素与可用动作）
      skydive-re ask "任务" [--image FILE] [--dry-run]
                                                    抓屏/读图 -> 请求模型 -> 打印回答与解析的动作（不执行）
      skydive-re run "任务" [--dry-run] [--max-steps N] [--delay 0.6] [--save-dir DIR]
                           [--image FILE] [--max-edge 1280] [--quality 0.7] [--request-permission]
                           [--display mouse|main|<displayUUID>|<displayID>] [--no-cursor]
                           [--change-timeout 2.0] [--poll-interval 0.25] [--change-threshold 6]
                                                    多步闭环（默认 LIVE 不限轮数直到完成；dry-run 默认 1 轮，可用 --max-steps 覆盖）
                                                    每轮后等待画面变化门控（16x16 亮度指纹，不因无变化暂停），新画面 + 执行结果再喂模型，直到 done/停止
      skydive-re watch [--seconds 5] [--interval 0.25] [--change-threshold 6] [--out-dir DIR]
                                                    连续屏幕感知/变化门控（默认 4fps 截屏轮询 + 16x16 亮度指纹）
      skydive-re voice [--check] [--seconds 3] [--file WAV] [--speed 1] [--input DEVICE]
                        [--say TEXT [--policy off|voice_only|always] [--rate 0.5] [--volume 1.0]
                         [--voice ID] [--origin voice|text] [--event final_answer|clarification|blocked|safety_review|error]
                         [--max-chars 400] [--voices] [--json]]
        （自动模式：系统默认蓝牙输入时应用内改用内置麦克风；--input / SKYDIVE_AUDIO_INPUT 可显式覆盖）
                        [--asr-batch-fallback] [--ws WS_URL]
                                                    语音输入测试/检查（默认本地流式 ASR；
                                                    不可达时回退本地批量 ASR 整段转写；
                                                    --file 用构造 WAV 走完整 VAD/流式链路，不占用麦克风；
                                                    --say 仅离线清洗/策略/voice 参数检查，不播放音频、不抓麦；
                                                    --input 或 SKYDIVE_AUDIO_INPUT 指定输入设备，默认跟随系统默认）
      skydive-re speech [--say TEXT] [--policy off|voice_only|always] [--rate 0.5] [--volume 1.0]
                         [--voice ID] [--origin voice|text] [--event ...] [--max-chars 400]
                         [--voices] [--json] [--check]
                                                    离线 TTS 检查（清洗/策略/值域/系统 voice 列表），
                                                    绝不调用 AVSpeechSynthesizer 播放、不改系统音量/默认输出
      skydive-re asr --file audio.wav [--asr-base URL] [--asr-model MODEL]
                                                    批处理转写 WAV（OpenAI 兼容 /v1/audio/transcriptions）
      skydive-re record [--seconds 5] [--out-dir DIR] [--fps 15] [--quality 0.75]
                         [--resolution 720p|1080p|native] [--codec h264|hevc]
                         [--audio none|mic|system|both] [--mic-gain 1.0] [--system-gain 1.0]
                         [--separate-tracks] [--rotation MIN] [--trailing SEC]
                         [--request-permission] [--dry-run]
                                                    录制屏幕（SCStream 视频 + 可选系统音频/麦克风混音；
                                                    H.264/HEVC .mov，AAC 音轨；--dry-run 只打印配置不采集）
                                                    系统音频采集需要「屏幕录制」权限，麦克风需要「麦克风」权限
      skydive-re notes list|read|create|update|append|delete|link|unlink|dir [args]
                                                    本地 Markdown 笔记文件库操作（默认 ~/.local/share/skydive-re/notes/；
                                                    --notes-dir DIR / --workspace-file FILE 可隔离测试）
      skydive-re resume [<task-id|latest>] [--list] [--extend 5] [--dry-run] [--image FILE]
                                                    从检查点恢复任务：不重复已完成步骤、不重置 maxSteps，
                                                    恢复前重新抓取当前画面；--list 仅列出可恢复/已保存断点
      skydive-re stream-asr --file audio.wav [--ws WS_URL]
                                                    流式 WS 端点自测（默认 ws://127.0.0.1:18310/v1/streaming-asr）
      skydive-re ui                                启动悬浮 Composer（圆角玻璃面板）+ 菜单栏 + 设置/历史/笔记/权限引导/反馈/诊断
      skydive-re selftest                          离线自测（不联网、不抓屏、不注入）
      skydive-re help / --version

    配置（环境变量）:
      SKYDIVE_API_BASE   默认 http://127.0.0.1:3000/v1（任意本地/自建 OpenAI 兼容端点）
      SKYDIVE_MODEL      默认 your-model（请填写实际模型名）
      SKYDIVE_API_KEY    模型服务 API Key（仅运行时读取，不打印、不写仓库）
      SKYDIVE_TIMEOUT_SECONDS 默认 60；SKYDIVE_MAX_RETRIES 默认 2
      SKYDIVE_ASR_BASE   默认 http://127.0.0.1:18300（批量 ASR，模型 your-asr-model）
      SKYDIVE_ASR_MODEL  默认 your-asr-model；SKYDIVE_ASR_KEY 可选
      SKYDIVE_ASR_WS     覆盖流式 WS 地址（默认 ws://127.0.0.1:18310/v1/streaming-asr）
      SKYDIVE_ASR_MODE   默认 streaming（流式 WS）；batch 强制批量整段转写
      SKYDIVE_ASR_FALLBACK 默认开启：流式不可达自动回退批量 ASR；off 可关闭
      SKYDIVE_AUDIO_INPUT 指定语音输入设备（名称/UID/ID/内置）；不设置则跟随系统默认输入

    安全:
      - `run` LIVE 默认 5 轮；测试请加 --dry-run（只打印/判定，不注入）。dry-run 默认 1 轮。
      - LIVE 普通动作（点击/拖拽/输入/按键等）直接执行，不再逐次弹出 Allow once 确认；受保护应用/密码框/Secure Input/危险快捷键/越界仍由 SafetyGate 硬拦截。
      - 前台为登录/钥匙串/密码管理器、焦点在密码框（AXSecureTextField）或开启 Secure Input 时拒绝键鼠注入。
      - 全局按住说话热键：按住 Ctrl + Shift 录音，松开任意一个键结束并提交（后台/非前台可用；需要辅助功能或输入监控权限）；麦克风按钮点击仍可切换。
      - Esc 连按两次紧急停止；语音 final 后自动发最新屏幕帧给已配置的多模态模型。
      - 绝不调用 OpenAI 官方 API/账号/鉴权，不打印 API Key。
    """)
}

func loadConfig(_ args: CLIArgs) throws -> AppConfig {
    var config = try AppConfig.load(configFilePath: args.options["--config"], settings: SettingsStore().settings)
    if let base = args.options["--api-base"] {
        _ = try AppConfig.validateBaseURL(base)
        config.apiBase = AppConfig.normalizedBase(base)
    }
    if let model = args.options["--model"], !model.isEmpty {
        config.model = model
    }
    if let timeout = args.options["--timeout"].flatMap({ Double($0) }) {
        config.timeoutSeconds = timeout
    }
    return config
}

/// CLI 侧 WorkspaceStore 解析：显式 --notes-dir / 环境变量 / 默认设置目录；不写 settings.json。
func makeCLIWorkspace(_ args: CLIArgs, markRunningInterrupted: Bool = false) -> WorkspaceStore {
    let env = ProcessInfo.processInfo.environment
    let explicitNotes = args.options["--notes-dir"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let envNotes = (env["SKYDIVE_NOTES_DIR"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let workspaceFile = args.options["--workspace-file"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let checkpointFile = args.options["--checkpoint"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    let notesDir: String
    if !explicitNotes.isEmpty {
        notesDir = (explicitNotes as NSString).expandingTildeInPath
    } else if !envNotes.isEmpty {
        notesDir = (envNotes as NSString).expandingTildeInPath
    } else if let workspaceFile, !workspaceFile.isEmpty {
        notesDir = ((workspaceFile as NSString).deletingLastPathComponent) + "/notes"
    } else {
        notesDir = SettingsStore().settings.effectiveNotesDirectory
    }
    return WorkspaceStore(
        path: (workspaceFile?.isEmpty == false) ? workspaceFile : nil,
        notesDirectory: notesDir,
        checkpointPath: (checkpointFile?.isEmpty == false) ? checkpointFile : nil,
        markRunningInterruptedOnLoad: markRunningInterrupted
    )
}

struct Paths {
    static func ensureParentDirectory(of filePath: String) throws {
        let dir = (filePath as NSString).deletingLastPathComponent
        if !dir.isEmpty && dir != "." {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
    }

    static func uniqueTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

func outcomeText(_ outcome: ExecutionOutcome) -> String {
    switch outcome {
    case .dryRun(let detail): return "[DRY-RUN] \(detail)"
    case .executed(let detail): return "[EXECUTED] \(detail)"
    case .blocked(let reason): return "[BLOCKED] \(reason)"
    case .stopped(let reason): return "[STOPPED] \(reason)"
    case .done(let message): return "[DONE] \(message)"
    case .failed(let reason): return "[FAILED] \(reason)"
    }
}

func loadImageFile(_ path: String) throws -> (data: Data, width: Int, height: Int) {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard let dims = ScreenCaptureService.imageDimensions(of: data) else {
        throw CLIError.message("无法读取图片尺寸（需要 JPEG/PNG）: \(path)")
    }
    return (data, dims.width, dims.height)
}

func writeJPEG(_ data: Data, to path: String) throws {
    try Paths.ensureParentDirectory(of: path)
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
}

func printRecord(_ record: ExecutionRecord, index: Int, total: Int) {
    print("  [\(index + 1)/\(total)] \(record.action.summary) -> \(outcomeText(record.outcome))")
}

/// 终端确认：原始模式读单键 y（允许一次）或用 Esc/n/任意其它键取消；非 TTY 自动取消；倒计时超时取消。
final class CLIConfirmationProvider: ConfirmationProviding {
    private let stop: StopController?

    init(stop: StopController?) {
        self.stop = stop
    }

    func confirm(action: Action, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        confirm(action: action, title: "Guardian 安全复核", reason: reason, timeoutSeconds: timeoutSeconds)
    }

    func confirm(action: Action, title: String, reason: String, timeoutSeconds: TimeInterval) -> ConfirmationResult {
        guard isatty(STDIN_FILENO) != 0 else {
            return .cancel("非交互终端（无 TTY），安全取消")
        }
        let seconds = max(1, timeoutSeconds)
        print("")
        print("⚠️  \(title)：\(action.summary)")
        print("原因：\(reason)")
        print("按 y 允许一次；按 Esc/n 或其他键取消；\(Int(seconds))s 超时自动取消...", terminator: " ")
        fflush(stdout)

        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0 else {
            return .cancel("无法读取终端状态")
        }
        var raw = original
        raw.c_lflag &= ~(UInt(ECHO) | UInt(ICANON))
        withUnsafeMutablePointer(to: &raw.c_cc) { ptr in
            ptr.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                cc[Int(VMIN)] = 0
                cc[Int(VTIME)] = 1 // 100ms
            }
        }
        guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else {
            return .cancel("无法切换终端原始模式")
        }
        defer {
            tcsetattr(STDIN_FILENO, TCSANOW, &original)
            print("")
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if stop?.shouldStop == true {
                print("已收到停止请求，取消。")
                return .cancel("已请求停止")
            }
            var ch: UInt8 = 0
            let n = read(STDIN_FILENO, &ch, 1)
            if n > 0 {
                let scalar = UnicodeScalar(ch)
                if scalar == "y" || scalar == "Y" {
                    print("允许一次")
                    return .allowOnce
                }
                if ch == 27 {
                    print("Esc 取消")
                    return .cancel("用户按 Esc 取消")
                }
                if ch == 10 || ch == 13 {
                    continue
                }
                print("已取消")
                return .cancel("用户取消")
            }
            if Date() >= deadline { break }
        }
        print("确认超时")
        return .cancel("确认超时（\(Int(seconds))s）")
    }
}

struct CLIFrame {
    let data: Data
    let width: Int
    let height: Int
    let bounds: CGRect
    let fingerprint: FrameFingerprint?
    var displayContext: ScreenshotContext? = nil
    var capturedAt: Date? = nil
}

/// 从 CLI 参数构造显示器选择请求：--display mouse|main|<uuid|id>，--no-cursor 关闭光标合成。
func displaySelectionRequest(from args: CLIArgs, settings: SkydiveRESettings) -> DisplaySelectionRequest {
    var request = DisplaySelectionRequest.fromSettings(settings)
    if let raw = args.options["--display"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
        let lower = raw.lowercased()
        if ["mouse", "follow", "follow_mouse", "auto"].contains(lower) {
            request.mode = .followMouse
            request.displayUUID = ""
        } else if lower == "main" {
            request.mode = .main
            request.displayUUID = ""
        } else {
            request.mode = .specific
            request.displayUUID = raw
        }
    }
    if args.flags.contains("--no-cursor") {
        request.showsCursor = false
    }
    return request
}

/// 把录制 CLI 参数合并到设置副本（不写用户 settings.json）；非法枚举/数字直接报错。
func recordingSettings(from args: CLIArgs, base: SkydiveRESettings) throws -> SkydiveRESettings {
    var settings = base
    settings.saveTaskRecordings = true
    if let outDir = args.options["--out-dir"], !outDir.isEmpty {
        settings.recordingsDirectory = outDir
    }
    if let raw = args.options["--fps"] {
        guard let fps = Int(raw) else { throw CLIError.message("--fps 需要整数（1-60），收到: \(raw)") }
        settings.recordFPS = fps
    }
    if let raw = args.options["--quality"] {
        guard let quality = Double(raw), quality.isFinite else { throw CLIError.message("--quality 需要 0.1-1.0 数字，收到: \(raw)") }
        settings.recordQuality = quality
    }
    if let raw = args.options["--resolution"] {
        switch raw.lowercased() {
        case "720p", "720", "p720", "hd": settings.recordingResolution = .p720
        case "1080p", "1080", "p1080", "fhd": settings.recordingResolution = .p1080
        case "native", "original", "off", "原始": settings.recordingResolution = .native
        default: throw CLIError.message("--resolution 仅支持 720p/1080p/native，收到: \(raw)")
        }
    }
    if let raw = args.options["--codec"] {
        switch raw.lowercased() {
        case "h264", "h.264", "avc": settings.recordingCodec = .h264
        case "hevc", "h265", "h.265": settings.recordingCodec = .hevc
        default: throw CLIError.message("--codec 仅支持 h264/hevc，收到: \(raw)")
        }
    }
    if let raw = args.options["--audio"] ?? args.options["--audio-mode"] {
        switch raw.lowercased() {
        case "none", "off": settings.recordingAudioMode = .none
        case "mic", "microphone": settings.recordingAudioMode = .mic
        case "system", "sys", "audio": settings.recordingAudioMode = .system
        case "both", "all", "mic+system", "system+mic": settings.recordingAudioMode = .both
        default: throw CLIError.message("--audio 仅支持 none/mic/system/both，收到: \(raw)")
        }
    }
    if let raw = args.options["--mic-gain"] {
        guard let value = Double(raw), value.isFinite else { throw CLIError.message("--mic-gain 需要 0-2 数字，收到: \(raw)") }
        settings.recordingMicGain = value
    }
    if let raw = args.options["--system-gain"] {
        guard let value = Double(raw), value.isFinite else { throw CLIError.message("--system-gain 需要 0-2 数字，收到: \(raw)") }
        settings.recordingSystemGain = value
    }
    if args.flags.contains("--separate-tracks") {
        settings.recordingMixToSingleTrack = false
    }
    if let raw = args.options["--rotation"] {
        guard let value = Int(raw) else { throw CLIError.message("--rotation 需要整数分钟，收到: \(raw)") }
        settings.recordingRotationMinutes = value
    }
    if let raw = args.options["--trailing"] {
        guard let value = Int(raw) else { throw CLIError.message("--trailing 需要整数秒，收到: \(raw)") }
        settings.recordingTrailingSeconds = value
    }
    settings.normalize()
    return settings
}

@main
struct SkydiveREMain {
    static func main() async {
        do {
            // 首次启动时把旧版本配置/数据目录复制到新目录（只复制缺失项，不删除旧数据）。
            LegacyDataMigration.migrateIfNeeded()
            // Finder/LaunchServices 双击启动（无参数）时进入图形界面，而不是打印 CLI 帮助。
            // 注意：UI 必须在主线程直接进入 NSApplication.run，不能包在 MainActor.run 里——
            // 否则 Swift async main 的 MainActor 任务会占住主线程，导致 DispatchQueue.main.async 永远不执行。
            if CommandLine.arguments.count == 1 && Bundle.main.bundlePath.hasSuffix(".app") {
                try commandUI()
                return
            }
            let args = try parseCLI(Array(CommandLine.arguments.dropFirst()))
            if args.flags.contains("--help") || args.flags.contains("-h") {
                printUsage()
                return
            }
            if args.flags.contains("--version") || args.command == "version" {
                print("skydive-re 0.5.0 (macOS 15.6.1 clean-room, swiftc build)")
                return
            }
            if args.command == "ui" {
                try commandUI()
                return
            }
            try await dispatch(args)
        } catch let error as CLIError {
            fputs("错误: \(error.localizedDescription)\n", stderr)
            exit(error.exitCodeForCLI)
        } catch let error as CaptureError {
            fputs("错误: \(error.localizedDescription)\n", stderr)
            if case .permissionDenied = error {
                fputs("提示: 可在 Skydive RE 应用内经 LaunchServices 运行或运行 `skydive-re permissions --request` 触发授权，然后到 系统设置 → 隐私与安全性 → 屏幕录制 勾选 SkydiveRE.app。\n", stderr)
                exit(2)
            }
            exit(1)
        } catch {
            fputs("错误: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func dispatch(_ args: CLIArgs) async throws {
        switch args.command {
        case "help", "--help":
            printUsage()
        case "permissions":
            try await commandPermissions(args)
        case "onboarding":
            try commandOnboarding(args)
        case "ink":
            try commandInk(args)
        case "displays":
            commandDisplays(args)
        case "capture":
            try await commandCapture(args)
        case "ax":
            try commandAX(args)
        case "ask":
            try await commandAsk(args)
        case "run":
            try await commandRun(args)
        case "resume":
            try await commandResume(args)
        case "notes":
            try commandNotes(args)
        case "watch":
            try await commandWatch(args)
        case "record":
            try await commandRecord(args)
        case "voice":
            try await commandVoice(args)
        case "speech":
            try commandSpeech(args)
        case "asr":
            try await commandASR(args)
        case "stream-asr":
            try await commandStreamASR(args)
        case "ui":
            try commandUI()
        case "selftest":
            let ok = await SelfTest.runAll()
            exit(ok ? 0 : 1)
        default:
            throw CLIError.message("未知命令: \(args.command)（用 `skydive-re help` 查看用法）")
        }
    }

    static func commandOnboarding(_ args: CLIArgs) throws {
        let store = SettingsStore()
        if args.flags.contains("--reset") {
            _ = OnboardingState.reset(store: store)
            print("已重置 Onboarding 完成标记（仅 settings.json；未修改任何 TCC/系统权限）。")
        }
        print(OnboardingState.statusText(store.settings, settingsPath: store.path))
    }

    static func commandInk(_ args: CLIArgs) throws {
        let library = InkLibrary()
        let sub = args.positionals.first?.lowercased() ?? "list"
        func resolveSession(_ raw: String) throws -> InkSession {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let uuid = UUID(uuidString: trimmed), let exact = library.load(id: uuid) { return exact }
            let matches = library.list().filter { $0.id.uuidString.lowercased().hasPrefix(trimmed.lowercased()) || $0.name.lowercased() == trimmed.lowercased() }
            if matches.count == 1, let first = matches.first { return first }
            if matches.isEmpty { throw CLIError.message("未找到笔迹会话: \(raw)") }
            throw CLIError.message("笔迹会话标识不唯一（\(matches.count) 个匹配），请使用完整 UUID")
        }
        switch sub {
        case "list":
            let sessions = library.list()
            print("笔迹会话库: \(library.directory)（\(sessions.count) 个）")
            for session in sessions {
                let formatter = ISO8601DateFormatter()
                let updated = formatter.string(from: Date(timeIntervalSince1970: session.updatedAt))
                print("  \(session.id.uuidString)  name=\(session.name)  strokes=\(session.strokeCount)  points=\(session.pointCount)  duration=\(String(format: "%.2f", session.duration))s  updated=\(updated)")
            }
        case "show":
            guard let raw = args.positionals.dropFirst().first else { throw CLIError.message("用法: skydive-re ink show <id>") }
            let session = try resolveSession(raw)
            print("id=\(session.id.uuidString) name=\(session.name) strokes=\(session.strokeCount) points=\(session.pointCount) timelineSteps=\(session.document.timelineStepCount) duration=\(String(format: "%.2f", session.duration))s")
        case "save":
            guard let file = args.options["--file"], !file.isEmpty else { throw CLIError.message("用法: skydive-re ink save --file <ink.json> [--name 名称]") }
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(InkDocument.self, from: data)
            guard let session = library.save(document: document, name: args.options["--name"]) else {
                throw CLIError.message("保存笔迹会话失败: \(library.directory)")
            }
            print("已保存笔迹会话: \(session.id.uuidString) name=\(session.name) strokes=\(session.strokeCount) points=\(session.pointCount)")
        case "delete":
            guard let raw = args.positionals.dropFirst().first else { throw CLIError.message("用法: skydive-re ink delete <id>") }
            let session = try resolveSession(raw)
            guard library.delete(id: session.id) else { throw CLIError.message("删除失败: \(session.id.uuidString)") }
            print("已删除笔迹会话: \(session.id.uuidString)")
        case "clear":
            let removed = library.clear()
            print("已清空笔迹会话库: 删除 \(removed) 个会话（\(library.directory)）")
        case "replay":
            guard let raw = args.positionals.dropFirst().first else { throw CLIError.message("用法: skydive-re ink replay <id> [--step N]") }
            let session = try resolveSession(raw)
            let total = session.document.timelineStepCount
            if let rawStep = args.options["--step"] {
                guard let step = Int(rawStep) else { throw CLIError.message("--step 需要整数") }
                let clamped = max(0, min(total, step))
                let visible = session.document.strokes(atStep: clamped).count
                let progress = session.document.replayProgress(atStep: clamped)
                print("step=\(clamped)/\(total) progress=\(String(format: "%.3f", progress)) strokes=\(visible)/\(session.strokeCount)")
            } else {
                for step in 0...total {
                    let visible = session.document.strokes(atStep: step).count
                    let progress = session.document.replayProgress(atStep: step)
                    print("step=\(step)/\(total) progress=\(String(format: "%.3f", progress)) strokes=\(visible)/\(session.strokeCount)")
                }
            }
        default:
            throw CLIError.message("未知 ink 子命令: \(sub)（支持 list/show/save/delete/clear/replay）")
        }
    }

    static func commandPermissions(_ args: CLIArgs) async throws {
        if args.flags.contains("--request") {
            print("正在请求屏幕录制权限（可能弹一次系统提示）...")
            _ = PermissionService.requestScreenRecording()
            print("正在请求辅助功能权限（可能弹一次系统提示）...")
            _ = PermissionService.requestAccessibility()
            print("正在请求麦克风权限（可能弹一次系统提示）...")
            _ = await PermissionService.requestMicrophone()
            print("正在请求 Input Monitoring 权限（Ctrl + Shift 全局热键与物理输入监听，可能弹一次系统提示）...")
            _ = PhysicalInputPermission.requestListeningAccess()
            print("")
        }
        print(PermissionService.formattedStatus())
        print(PermissionGuide.manualFullDiskAccessCLILine())
        print("Input Monitoring（Ctrl + Shift 全局热键 / 物理输入接管）: \(PhysicalInputPermission.isListeningAuthorized ? "已授权" : "未授权")")
        if !PhysicalInputPermission.isListeningAuthorized {
            print("提示: 请在 系统设置 → 隐私与安全性 → 输入监控 勾选 SkydiveRE.app，然后退出并重新打开 app（Ctrl + Shift 的轮询后端仍可工作）。")
        }
        let transport = voiceTransport(from: args, settings: SettingsStore().settings)
        print("")
        print("语音转写通道: \(transport.summary)")
        print("语音就绪: \(VoicePermissionEvaluator.readiness(micStatus: AVCaptureDevice.authorizationStatus(for: .audio), transport: transport).message)")
    }

    static func commandDisplays(_ args: CLIArgs) {
        let displays = ScreenCaptureService.onlineDisplays()
        let pointer = ScreenCaptureService.pointerLocation()
        let cursorID = DisplaySelector.displayID(containing: pointer, in: displays)
        let selected = ScreenCaptureService.resolveDisplay()
        print("在线显示器: \(displays.count) 块；光标全局位置=(\(ScreenshotContext.fmt(pointer.x)), \(ScreenshotContext.fmt(pointer.y))) 所在屏=\(cursorID.map(String.init) ?? "无")")
        if displays.isEmpty {
            print("未检测到在线显示器（可能无屏幕录制权限或 headless 会话）")
            return
        }
        for (index, display) in displays.enumerated() {
            let b = display.bounds
            let marks = [
                display.isMain ? "MAIN" : nil,
                display.displayID == cursorID ? "CURSOR" : nil,
                display.displayID == selected?.displayID ? "SELECTED" : nil
            ].compactMap { $0 }.joined(separator: ",")
            print("  [\(index + 1)] displayID=\(display.displayID) uuid=\(display.uuid) origin=(\(ScreenshotContext.fmt(b.minX)),\(ScreenshotContext.fmt(b.minY))) size=\(ScreenshotContext.fmt(b.width))x\(ScreenshotContext.fmt(b.height)) pt pixel=\(display.pixelWidth)x\(display.pixelHeight) scale=\(ScreenshotContext.fmt(display.scale))x \(marks)")
        }
    }

    static func commandCapture(_ args: CLIArgs) async throws {
        let maxEdge = args.options["--max-edge"].flatMap { Int($0) } ?? 1280
        let quality = args.options["--quality"].flatMap { Double($0) } ?? 0.7
        let request = args.flags.contains("--request-permission")
        let out = args.options["--out"] ?? ("/tmp/skydive-re-capture-\(Paths.uniqueTimestamp()).jpg")
        let selection = displaySelectionRequest(from: args, settings: SettingsStore().settings)
        if args.flags.contains("--stream") {
            let fps = args.options["--fps"].flatMap { Int($0) } ?? 3
            let config = ContinuousCaptureConfig(fps: fps, maxLongEdge: maxEdge, jpegQuality: quality)
            if request && !ScreenCaptureService.preflightPermission() {
                _ = ScreenCaptureService.requestPermission()
            }
            let source = ContinuousScreenCapture()
            let sampler = TaskFrameSampler(source: source, request: selection, config: config)
            let started = await sampler.startContinuous()
            if started {
                print("SCStream 连续采集已启动（一次性验证）: fps=\(config.fps) 最长边=\(config.maxLongEdge) 质量=\(String(format: "%.2f", config.jpegQuality)) 光标=\(selection.showsCursor)")
            } else {
                let reason = await sampler.streamFailureReason ?? "未知原因"
                print("SCStream 不可用，回退单帧抓屏：\(reason)")
            }
            let acquired: AcquiredFrame
            do {
                acquired = try await sampler.acquireInitialFrame(maxAge: 1.0, timeout: 1.5)
            } catch {
                await sampler.stop()
                throw error
            }
            await sampler.stop()
            let image = acquired.image
            try writeJPEG(image.jpegData, to: out)
            print("屏幕抓取成功: 原始 \(image.originalWidth)x\(image.originalHeight) -> JPEG \(image.pixelWidth)x\(image.pixelHeight)，\(image.jpegData.count) 字节 · 来源=\(acquired.source.rawValue) seq=\(acquired.sequence) changed=\(acquired.changed)")
            print("显示范围(CG 坐标): \(image.displayBounds)，displayID=\(image.displayID)，uuid=\(image.displayUUID)，scale=\(ScreenshotContext.fmt(image.displayScale))x")
            print("显示器原生像素: \(image.displayPixelWidth)x\(image.displayPixelHeight)；光标=\(image.cursorLocation.map { "(\(ScreenshotContext.fmt($0.x)),\(ScreenshotContext.fmt($0.y)))" } ?? "未知") onSelected=\(image.cursorOnSelectedDisplay)")
            print("已保存: \(out)（流已停止）")
            return
        }
        let image = try await ScreenCaptureService.captureJPEG(
            maxLongEdge: maxEdge,
            jpegQuality: quality,
            requestPermissionIfNeeded: request,
            request: selection
        )
        try writeJPEG(image.jpegData, to: out)
        print("屏幕抓取成功: 原始 \(image.originalWidth)x\(image.originalHeight) -> JPEG \(image.pixelWidth)x\(image.pixelHeight)，\(image.jpegData.count) 字节")
        print("显示范围(CG 坐标): \(image.displayBounds)，displayID=\(image.displayID)，uuid=\(image.displayUUID)，scale=\(ScreenshotContext.fmt(image.displayScale))x")
        print("显示器原生像素: \(image.displayPixelWidth)x\(image.displayPixelHeight)；光标=\(image.cursorLocation.map { "(\(ScreenshotContext.fmt($0.x)),\(ScreenshotContext.fmt($0.y)))" } ?? "未知") onSelected=\(image.cursorOnSelectedDisplay)")
        print("已保存: \(out)")
    }

    static func commandRecord(_ args: CLIArgs) async throws {
        let base = SettingsStore().settings
        let settings = try recordingSettings(from: args, base: base)
        let display = ScreenCaptureService.resolveDisplay()
        let nativeWidth = display?.pixelWidth ?? 1920
        let nativeHeight = display?.pixelHeight ?? 1080
        let plan = RecordingPlan(
            settings: settings,
            nativePixelWidth: nativeWidth,
            nativePixelHeight: nativeHeight
        )
        let secondsRaw = args.options["--seconds"].flatMap { Double($0) } ?? 5
        guard secondsRaw.isFinite, secondsRaw > 0, secondsRaw <= 3600 else {
            throw CLIError.message("--seconds 需要在 0-3600 秒之间")
        }
        if args.flags.contains("--dry-run") {
            print("录制配置（--dry-run，不抓屏/不录音/不触发 TCC）:")
            print("  输出目录: \(plan.sessionDirectory.path)")
            print("  视频: \(plan.audioSummary)，容器=.\(plan.videoSpec.fileExtension)")
            print("  音频源: \(plan.audioMode.displayName)（系统音频需要 Screen Recording；麦克风需要 Microphone 权限）")
            print("  分片: \(settings.splitLongRecordings ? "每 \(settings.recordingRotationMinutes) 分钟" : "关闭")；trailing=\(settings.recordingTrailingSeconds)s；时长=\(String(format: "%.1f", secondsRaw))s")
            print("  说明: 不写入用户 settings.json；真实录制不会自动修改系统设置")
            return
        }
        if args.flags.contains("--request-permission") {
            _ = PermissionService.requestScreenRecording()
            if settings.recordingAudioMode.includesMicrophone {
                _ = await PermissionService.requestMicrophone()
            }
        }
        let recorder = ScreenRecorder()
        recorder.onLog = { line in
            print("[recording] \(line)")
        }
        guard let directory = recorder.start(settings: settings) else {
            throw CLIError.message("录制启动失败（请检查 Save task recordings / 录制目录权限 / 屏幕录制权限）")
        }
        print("录制中（\(String(format: "%.1f", secondsRaw))s）：\(plan.audioSummary) -> \(directory.path)")
        try await Task.sleep(nanoseconds: UInt64(secondsRaw * 1_000_000_000))
        recorder.stopNow()
        print("录制完成: \(directory.path)")
    }

    static func cliAXContext(settings: SkydiveRESettings) -> (payload: AXContextPayload?, error: String?) {
        guard settings.accessibilityContextEnabled, settings.accessibilityContextMaxChars > 0 else {
            return (nil, nil)
        }
        return AccessibilityService.shared.contextPayload(maxChars: settings.accessibilityContextMaxChars)
    }

    static func axNodeJSON(_ node: AXNodeSnapshot, includeChildren: Bool = true) -> [String: Any] {
        var obj: [String: Any] = ["id": node.id, "path": node.path, "role": node.role]
        if let v = node.subrole { obj["subrole"] = v }
        if let v = node.title { obj["title"] = v }
        if let v = node.description { obj["description"] = v }
        if let v = node.value { obj["value"] = v }
        if let v = node.identifier { obj["identifier"] = v }
        if let v = node.help { obj["help"] = v }
        if let v = node.roleDescription { obj["role_description"] = v }
        if let v = node.enabled { obj["enabled"] = v }
        if let v = node.focused { obj["focused"] = v }
        if let v = node.selected { obj["selected"] = v }
        if let frame = node.frame { obj["frame"] = ["x": frame.origin.x, "y": frame.origin.y, "w": frame.size.width, "h": frame.size.height] }
        if let center = node.center { obj["center"] = ["x": center.x, "y": center.y] }
        obj["actions"] = node.actions
        if node.isSensitive { obj["sensitive"] = true }
        if includeChildren { obj["children"] = node.children.map { axNodeJSON($0, includeChildren: true) } }
        return obj
    }

    static func printAXJSON(_ object: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        print(String(data: data, encoding: .utf8) ?? "{}")
    }

    static func commandAX(_ args: CLIArgs) throws {
        let defaults = SettingsStore().settings
        let query = args.options["--query"] ?? args.options["--text"]
        let role = args.options["--role"]
        let title = args.options["--title"]
        let label = args.options["--label"]
        let value = args.options["--value"]
        let identifier = args.options["--identifier"]
        let exact = args.flags.contains("--exact")
        let caseSensitive = args.flags.contains("--case-sensitive")
        let limit = max(1, min(50, Int(args.options["--limit"] ?? "") ?? 20))
        let maxNodes = max(1, min(200, Int(args.options["--max-nodes"] ?? "") ?? 200))
        let maxDepth = max(1, min(16, Int(args.options["--max-depth"] ?? "") ?? 10))
        let timeoutMs = max(100, min(5000, Int(args.options["--timeout-ms"] ?? "") ?? 1200))
        let includeMenus = !args.flags.contains("--no-menus")
        let maxCharsRaw = args.options["--max-chars"].flatMap { Int($0) } ?? (defaults.accessibilityContextMaxChars > 0 ? defaults.accessibilityContextMaxChars : 3000)
        let maxChars = max(1, min(20000, maxCharsRaw))
        let spec = AXQuerySpec(
            role: role,
            title: title,
            label: label,
            value: value,
            identifier: identifier,
            text: query,
            exact: exact,
            caseSensitive: caseSensitive,
            limit: limit
        )
        let options = AXCaptureOptions(
            maxNodes: maxNodes,
            maxDepth: maxDepth,
            timeoutMilliseconds: timeoutMs,
            includeMenuBar: includeMenus
        )
        let service = AccessibilityService.shared
        guard service.isTrusted else {
            throw CLIError.exitCode(2, AXPermission.deniedMessage + "\n系统设置: \(AXPermission.settingsURLString)")
        }
        let snapshot = service.captureSnapshot(options: options)
        if let error = snapshot.errorMessage {
            throw CLIError.exitCode(snapshot.permissionDenied ? 2 : 1, error)
        }
        guard let root = snapshot.root else {
            throw CLIError.exitCode(1, "界面树为空")
        }
        if let rawID = args.options["--id"], !rawID.isEmpty {
            guard let id = Int(rawID), let node = root.node(id: id) else {
                throw CLIError.exitCode(1, "未找到元素 id=\(rawID)")
            }
            let actionsText = node.actions.isEmpty ? "[]" : "[\(node.actions.joined(separator: ","))]"
            if args.flags.contains("--json") {
                var obj = axNodeJSON(node, includeChildren: false)
                obj["actions_text"] = actionsText
                obj["app"] = snapshot.appName ?? ""
                obj["window"] = snapshot.windowTitle ?? ""
                try printAXJSON(obj)
            } else {
                print("app=\(snapshot.appName ?? "?") window=\(snapshot.windowTitle ?? "?") nodes=\(snapshot.nodeCount) truncated=\(snapshot.truncated) redacted=\(snapshot.redactedCount)")
                print(AXContextRenderer.line(for: node, indent: false))
                print("actions=\(actionsText)")
                print("path=\(node.path) depth=\(node.depth)")
            }
            return
        }
        if !spec.isEmpty {
            let matches = AXSnapshotQuery.search(root, spec: spec)
            if args.flags.contains("--json") {
                let obj: [String: Any] = [
                    "action": "ax_query",
                    "query": spec.summary,
                    "app": snapshot.appName ?? "",
                    "window": snapshot.windowTitle ?? "",
                    "total_nodes": snapshot.nodeCount,
                    "truncated": snapshot.truncated,
                    "redacted": snapshot.redactedCount,
                    "matches": matches.map { axNodeJSON($0, includeChildren: false) }
                ]
                try printAXJSON(obj)
            } else {
                print("app=\(snapshot.appName ?? "?") window=\(snapshot.windowTitle ?? "?") nodes=\(snapshot.nodeCount) truncated=\(snapshot.truncated) redacted=\(snapshot.redactedCount)")
                print("query: \(spec.summary) -> 匹配 \(matches.count) 个元素")
                print(AXContextRenderer.formatQueryResults(matches, maxChars: maxChars))
            }
            return
        }
        if args.flags.contains("--json") {
            let obj: [String: Any] = [
                "action": "ax_snapshot",
                "app": snapshot.appName ?? "",
                "window": snapshot.windowTitle ?? "",
                "nodes": snapshot.nodeCount,
                "truncated": snapshot.truncated,
                "redacted": snapshot.redactedCount,
                "root": axNodeJSON(root, includeChildren: true)
            ]
            try printAXJSON(obj)
            return
        }
        guard let payload = AXContextRenderer.render(result: snapshot, maxChars: maxChars) else {
            print("无可显示的界面元素（窗口为空或不存在）")
            return
        }
        print("app=\(snapshot.appName ?? "?") window=\(snapshot.windowTitle ?? "?") nodes=\(snapshot.nodeCount) truncated=\(snapshot.truncated) redacted=\(snapshot.redactedCount) maxChars=\(maxChars)")
        print(AXContextRenderer.section(for: payload))
    }

    static func printModelReplyDiagnostics(_ reply: ModelReply) {
        if let visibleAnswer = reply.visibleAnswer {
            print("可见回答:")
            print(visibleAnswer.isEmpty ? "（空）" : visibleAnswer)
        }
        if let preview = reply.unexecutedPreview {
            print("未执行原文预览（仅展示，不会执行，也不会当作回答；原因: \(preview.reason.rawValue)，第 \(preview.step) 步，\(preview.rawLineCount) 行）:")
            print(preview.text.isEmpty ? "（空）" : preview.text)
        }
        if !reply.parseErrors.isEmpty {
            print("解析错误:")
            for error in reply.parseErrors {
                print("  - \(error)")
            }
        }
    }

    static func cliActionPlan(for reply: ModelReply) throws -> [Action] {
        var actions = reply.actions
        if let visibleAnswer = reply.visibleAnswer {
            actions.append(.done(message: visibleAnswer))
        }
        guard !actions.isEmpty else {
            if let preview = reply.unexecutedPreview {
                throw ModelError.actionParse(.invalidAction("模型输出为未执行原文预览：\(preview.reason.rawValue)"))
            }
            if let firstError = reply.parseErrors.first {
                throw ModelError.actionParse(.invalidAction("模型输出无法解析：\(firstError)"))
            }
            throw ModelError.actionParse(.invalidAction("模型输出未包含可执行命令或显式 done"))
        }
        return actions
    }

    static func commandAsk(_ args: CLIArgs) async throws {
        let task = args.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else {
            throw CLIError.message("用法: skydive-re ask \"任务\" [--image FILE]")
        }
        let config = try loadConfig(args)
        print("配置: \(config.redactedSummary)")

        var imageJPEG: Data
        var width: Int
        var height: Int
        var displayContext: ScreenshotContext?
        var capturedAt: Date?
        if let imagePath = args.options["--image"] {
            let loaded = try loadImageFile(imagePath)
            imageJPEG = loaded.data
            width = loaded.width
            height = loaded.height
            print("使用本地图片: \(imagePath) (\(width)x\(height))")
        } else {
            let maxEdge = args.options["--max-edge"].flatMap { Int($0) } ?? 1280
            let quality = args.options["--quality"].flatMap { Double($0) } ?? 0.7
            let preferences = SettingsStore().settings
            let selection = displaySelectionRequest(from: args, settings: preferences)
            let captured = try await ScreenCaptureService.captureJPEG(
                maxLongEdge: maxEdge,
                jpegQuality: quality,
                requestPermissionIfNeeded: args.flags.contains("--request-permission"),
                request: selection
            )
            imageJPEG = captured.jpegData
            width = captured.pixelWidth
            height = captured.pixelHeight
            displayContext = ScreenshotContext(captured: captured, displays: ScreenCaptureService.onlineDisplays())
            capturedAt = captured.capturedAt
            if let out = args.options["--out"] {
                try writeJPEG(captured.jpegData, to: out)
                print("截图已保存: \(out)")
            }
            print("屏幕抓取成功: \(width)x\(height) JPEG，\(imageJPEG.count) 字节 · \(captured.displayLabel)")
        }

        let client = ModelClient(config: config)
        let preferences = SettingsStore().settings
        let axContext = cliAXContext(settings: preferences)
        if let error = axContext.error {
            print("AX 上下文未注入: \(error)")
        } else if let payload = axContext.payload {
            print("AX 上下文已注入: \(payload.includedNodes)/\(payload.totalNodes) 元素，\(payload.charCount) 字符，truncated=\(payload.truncated)")
        }
        let askFrameContext = OfficialFrameContext.live(
            frameCapturedAt: capturedAt,
            heldModifiers: HeldModifierSnapshot.currentSystemModifiers(),
            customInstructions: preferences.customInstructions
        )
        let reply = try await client.send(
            task: task,
            imageJPEG: imageJPEG,
            imageWidth: width,
            imageHeight: height,
            step: 1,
            maxSteps: 1,
            history: [],
            customInstructions: preferences.customInstructions,
            modelSpeed: preferences.modelSpeed,
            displayContext: displayContext,
            accessibilityContext: axContext.payload,
            frameContext: askFrameContext
        )
        print("模型返回 HTTP \(reply.httpStatus)，耗时 \(String(format: "%.2f", reply.elapsed))s")
        print("模型原始输出:")
        print(reply.content)
        printModelReplyDiagnostics(reply)
        print("解析到的动作:")
        for (index, action) in reply.actions.enumerated() {
            print("  [\(index + 1)/\(reply.actions.count)] \(action.summary)")
        }
        if args.flags.contains("--dry-run") {
            print("(--dry-run: ask 不执行动作)")
        }
    }

    static func commandRun(_ args: CLIArgs) async throws {
        let task = args.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else {
            throw CLIError.message("用法: skydive-re run \"任务\" [--dry-run] [--max-steps N]")
        }
        let config = try loadConfig(args)
        let dryRun = args.flags.contains("--dry-run")
        let explicitMaxSteps = args.options["--max-steps"].flatMap { Int($0) }
        let maxSteps: Int
        if let explicitMaxSteps {
            maxSteps = max(1, explicitMaxSteps)
        } else {
            maxSteps = dryRun ? 1 : TaskStepBudget.unlimited
        }
        let delay = max(0, min(30, args.options["--delay"].flatMap { Double($0) } ?? 0.6))
        let maxEdge = args.options["--max-edge"].flatMap { Int($0) } ?? 1280
        let quality = args.options["--quality"].flatMap { Double($0) } ?? 0.7
        let saveDir = args.options["--save-dir"]
        let requestPermission = args.flags.contains("--request-permission")
        let changeTimeout = max(0.1, min(15, args.options["--change-timeout"].flatMap { Double($0) } ?? 2.0))
        let pollInterval = max(0.05, min(5, args.options["--poll-interval"].flatMap { Double($0) } ?? 0.25))
        let changeThreshold = max(0, min(100, args.options["--change-threshold"].flatMap { Double($0) } ?? 6.0))

        var gate = SafetyGate()
        if let n = args.options["--max-actions"].flatMap({ Int($0) }) { gate.maxActionsPerStep = max(1, n) }
        if let n = args.options["--max-wait-ms"].flatMap({ Int($0) }) { gate.maxWaitMs = max(0, n) }
        if let n = args.options["--max-type-length"].flatMap({ Int($0) }) { gate.maxTypeLength = max(0, n) }

        print("Skydive RE 闭环启动")
        print("配置: \(config.redactedSummary)")
        print("模式: \(dryRun ? "DRY-RUN（只判定/打印，不注入键鼠）" : "LIVE（会通过 CGEventPost 注入；普通动作直接执行，安全闸门保留）")")
        print("任务: \(task)")
        let maxStepsText = maxSteps == TaskStepBudget.unlimited ? "不限" : "\(maxSteps)"
        print("最多 \(maxStepsText) 轮，每轮延迟 \(delay)s，变化门控 timeout=\(changeTimeout)s interval=\(pollInterval)s threshold=\(changeThreshold)")
        if let explicitMaxSteps, dryRun, explicitMaxSteps > 1 {
            print("(提示: dry-run 指定了多轮，会复用/重新抓取画面，不执行注入)")
        }

        if let saveDir {
            try FileManager.default.createDirectory(atPath: saveDir, withIntermediateDirectories: true)
        }

        let client = ModelClient(config: config)
        let preferences = SettingsStore().settings
        let selectionRequest = displaySelectionRequest(from: args, settings: preferences)
        let workspace = makeCLIWorkspace(args, markRunningInterrupted: false)
        let workspaceRecord = workspace.addTask(TaskRecord(
            task: task,
            status: "running",
            dryRun: dryRun,
            steps: 0,
            maxSteps: maxSteps,
            summary: ""
        ))
        var checkpoint = TaskCheckpoint(
            prompt: task,
            step: 0,
            totalSteps: maxSteps,
            history: [],
            taskID: workspaceRecord.id,
            nextStep: 1,
            linkedNoteIDs: [],
            dryRun: dryRun,
            autoSafetyReviewEnabled: preferences.autoSafetyReviewEnabled,
            safetyReviewStrictness: preferences.safetyReviewStrictness.rawValue,
            confirmationTimeoutSeconds: preferences.confirmationTimeoutSeconds,
            status: TaskCheckpoint.statusRunning
        )
        workspace.checkpointStore.save(checkpoint)
        workspace.appendAudit(kind: "task", message: "CLI 开始任务 dryRun=\(dryRun) maxSteps=\(maxSteps): \(task)")
        var taskStatus = "completed"
        var stepsDone = 0
        let stop = StopController()
        stop.installMonitors()
        defer { stop.removeMonitors() }
        let physicalMonitor = PhysicalInputMonitor()
        let quietPeriodsEnabled = preferences.clickQuietPeriodMs > 0 || preferences.pointerQuietPeriodMs > 0 || preferences.keyboardQuietPeriodMs > 0
        if quietPeriodsEnabled { _ = physicalMonitor.start() }
        defer { physicalMonitor.stop() }
        // 任务级执行器/复核器/安全门：跨轮保留 held 键鼠与复核状态，任务结束统一释放并清空。
        let cliConfirmation = CLIConfirmationProvider(stop: stop)
        let cliSafetyReviewer = ActionSafetyReviewer(
            config: SafetyReviewConfig(
                enabled: preferences.autoSafetyReviewEnabled,
                strictness: preferences.safetyReviewStrictness
            ),
            modelReviewer: preferences.autoSafetyReviewEnabled ? ModelSafetyReviewAdapter(config: config) : nil
        )
        let executor = InputExecutor(
            dryRun: dryRun,
            safetyGate: gate,
            mapper: CoordinateMapper(
                imageWidth: 1,
                imageHeight: 1,
                screenBounds: CGRect(x: 0, y: 0, width: 1, height: 1)
            ),
            confirmationProvider: cliConfirmation,
            confirmationTimeout: preferences.confirmationTimeoutSeconds,
            config: InputExecutionConfig(settings: preferences),
            environment: InputExecutorEnvironment(
                lastPhysicalInputProvider: { physicalMonitor.lastPhysicalInputTimestamp() },
                cancelProvider: { stop.shouldStop },
                auditLog: { line in print(line) },
                lastExternalTargetPIDProvider: { ExternalApplicationTracker.shared.lastPID() },
                targetPIDAtPointProvider: { point in
                    WindowTargetResolver.ownerPID(at: point, excluding: Int32(getpid()))
                },
                externalTargetObserver: { pid in ExternalApplicationTracker.shared.record(pid) }
            ),
            safetyReviewer: cliSafetyReviewer,
            notesHandler: WorkspaceNotesActionHandler(workspace: workspace, taskID: workspaceRecord.id)
        )
        defer {
            _ = executor.releaseAllHeldInputs()
            executor.resetTaskState()
            cliSafetyReviewer.reset()
        }

        var history = SessionHistory()
        var axErrorPrinted = false
        var overrideFrame: CLIFrame?
        if let imagePath = args.options["--image"] {
            let loaded = try loadImageFile(imagePath)
            overrideFrame = CLIFrame(
                data: loaded.data,
                width: loaded.width,
                height: loaded.height,
                bounds: ScreenCaptureService.unionDisplayBounds(),
                fingerprint: ScreenCaptureService.fingerprint(ofImageData: loaded.data)
            )
            print("首轮使用本地图片: \(imagePath) (\(loaded.width)x\(loaded.height))")
        }

        let sessionStarted = Date()
        var pendingFrame: CLIFrame?
        var consecutiveUnchangedRounds = 0
        var consecutiveProgressWaitRounds = 0
        var progressWaitActive = false
        var endReason = "达到最大轮数"

        do {
        for step in 1...maxSteps {
            progressWaitActive = false
            if stop.shouldStop {
                print("已停止（连续两次 Esc 或停止请求）")
                endReason = "用户停止"
                taskStatus = TaskCheckpoint.statusStopped
                break
            }
            print("")
            print("=== 第 \(step)/\(maxSteps) 轮 ===")

            var frame: CLIFrame
            if let pending = pendingFrame {
                frame = pending
                pendingFrame = nil
            } else if step == 1, let overrideFrame {
                frame = overrideFrame
            } else {
                let captured = try await ScreenCaptureService.captureJPEG(
                    maxLongEdge: maxEdge,
                    jpegQuality: quality,
                    requestPermissionIfNeeded: requestPermission,
                    request: selectionRequest
                )
                frame = CLIFrame(
                    data: captured.jpegData,
                    width: captured.pixelWidth,
                    height: captured.pixelHeight,
                    bounds: captured.displayBounds,
                    fingerprint: captured.fingerprint,
                    displayContext: ScreenshotContext(captured: captured, displays: ScreenCaptureService.onlineDisplays()),
                    capturedAt: captured.capturedAt
                )
                print("抓屏: 原始 \(captured.originalWidth)x\(captured.originalHeight) -> \(frame.width)x\(frame.height)，\(frame.data.count) 字节 · \(captured.displayLabel) cursorOnSelected=\(captured.cursorOnSelectedDisplay)")
            }
            if let saveDir {
                let path = "\(saveDir)/step-\(step)-before.jpg"
                try writeJPEG(frame.data, to: path)
                print("保存截图: \(path)")
            }

            if stop.shouldStop {
                print("已停止（连续两次 Esc 或停止请求）")
                endReason = "用户停止"
                taskStatus = TaskCheckpoint.statusStopped
                break
            }

            let notesPayload: NotesContextPayload? = (preferences.notesContextEnabled && preferences.notesContextMaxChars > 0)
                ? workspace.notesContextPayload(
                    taskID: workspaceRecord.id,
                    maxChars: preferences.notesContextMaxChars,
                    includeRecent: preferences.notesContextIncludeRecent
                )
                : nil
            let axContext = cliAXContext(settings: preferences)
            if let error = axContext.error, !axErrorPrinted {
                axErrorPrinted = true
                print("AX 上下文未注入: \(error)")
            } else if let payload = axContext.payload {
                print("AX 上下文: \(payload.includedNodes)/\(payload.totalNodes) 元素，\(payload.charCount) 字符，truncated=\(payload.truncated)")
            }
            let reply: ModelReply
            do {
                let cliFrameContext = OfficialFrameContext.live(
                    frameCapturedAt: frame.capturedAt,
                    heldModifiers: HeldModifierSnapshot.currentSystemModifiers(),
                    customInstructions: preferences.customInstructions
                )
                reply = try await client.send(
                    task: task,
                    imageJPEG: frame.data,
                    imageWidth: frame.width,
                    imageHeight: frame.height,
                    step: step,
                    maxSteps: maxSteps,
                    history: history.entries,
                    customInstructions: preferences.customInstructions,
                    modelSpeed: preferences.modelSpeed,
                    displayContext: frame.displayContext,
                    notesContext: notesPayload,
                    accessibilityContext: axContext.payload,
                    frameContext: cliFrameContext
                )
            } catch let error as ModelError {
                fputs("模型请求失败: \(error.localizedDescription)\n", stderr)
                throw error
            }
            printModelReplyDiagnostics(reply)
            let actions = try cliActionPlan(for: reply)
            print("模型: HTTP \(reply.httpStatus)，\(String(format: "%.2f", reply.elapsed))s，返回 \(actions.count) 个动作")

            let mapper = CoordinateMapper(
                imageWidth: Double(frame.width),
                imageHeight: Double(frame.height),
                screenBounds: frame.bounds
            )
            // 任务级执行器跨轮复用；每轮只更新坐标映射器。
            executor.mapper = mapper

            var stopRound = false
            var roundEndReason: String?
            var roundExecutedActions: [Action] = []
            for (index, action) in actions.enumerated() {
                if stop.shouldStop {
                    print("已停止（连续两次 Esc 或停止请求）")
                    stopRound = true
                    roundEndReason = "用户停止"
                    break
                }
                if gate.wouldExceedActionLimit(action, index: index) {
                    // 安全软截断：与 UI 会话一致，只截断本轮剩余命令，下一轮带新截图继续，不把任务判成阻断。
                    let line = "第\(step)轮动作过多（超过极端防失控软上限 \(gate.maxActionsPerStep)）：剩余动作留到下一轮继续，不影响任务"
                    print(line)
                    history.append(line)
                    checkpoint.history = Array(history.entries.suffix(40))
                    checkpoint.lastActionSummary = line
                    checkpoint.updatedAt = Date()
                    workspace.checkpointStore.save(checkpoint)
                    workspace.appendAudit(kind: "execution", message: line)
                    break
                }
                let context = ActionExecutionContext(
                    commandID: "r\(step)-c\(index + 1)",
                    round: step,
                    streamSeq: UInt64(index + 1),
                    frameToken: nil
                )
                let record = executor.execute(action, index: index, total: actions.count, context: context)
                printRecord(record, index: index, total: actions.count)
                history.append("第\(step)轮 \(action.summary) -> \(outcomeText(record.outcome))")
                if step > 1 { checkpoint.step = max(checkpoint.step, step - 1) }
                checkpoint.nextStep = checkpoint.step + 1
                checkpoint.history = Array(history.entries.suffix(40))
                checkpoint.lastActionSummary = action.summary
                checkpoint.linkedNoteIDs = workspace.taskNoteIDs(taskID: workspaceRecord.id)
                checkpoint.status = TaskCheckpoint.statusRunning
                checkpoint.updatedAt = Date()
                workspace.checkpointStore.save(checkpoint)
                switch record.outcome {
                case .stopped(let reason):
                    stopRound = true
                    roundEndReason = "安全停止：\(reason)"
                case .done(let message):
                    let previousProgressRounds = TaskLoopPolicy.isProgressMessage(message, task: task)
                        ? consecutiveProgressWaitRounds : 0
                    let decision = TaskLoopPolicy.doneDecision(
                        priorActions: roundExecutedActions,
                        message: message,
                        task: task,
                        consecutiveProgressRounds: previousProgressRounds
                    )
                    switch decision {
                    case .deferUntilVerified(let progress):
                        let progressText = (progress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let isProgress = TaskLoopPolicy.isProgressMessage(message, task: task)
                        if isProgress { consecutiveProgressWaitRounds += 1 } else { consecutiveProgressWaitRounds = 0 }
                        let prefix = TaskLoopPolicy.hasInterfaceAction(roundExecutedActions) ? "界面动作后输出 done" : "输出加载/等待进度 done"
                        let line = "第\(step)轮\(prefix)「\(progressText.isEmpty ? "(无文本)" : progressText)」：仅作为进度提示，不结束任务；继续下一轮抓新截图确认"
                        print(line)
                        history.append(line)
                        checkpoint.lastActionSummary = line
                        progressWaitActive = isProgress
                    case .waitForUser(let reason):
                        let waitMessage = TaskLoopPolicy.waitForUserDisplayMessage(for: reason)
                        let line = "第\(step)轮模型请求用户处理「\(reason)」：暂停并保存原任务「\(task)」断点，不标记完成"
                        print(line)
                        print(waitMessage)
                        history.append(line)
                        checkpoint.waitingForUserReason = reason
                        checkpoint.lastActionSummary = line
                        stopRound = true
                        roundEndReason = "等待用户处理"
                        progressWaitActive = false
                    case .complete:
                        stopRound = true
                        roundEndReason = "模型 done"
                        progressWaitActive = false
                    }
                case .blocked(let reason):
                    print("安全闸门/权限阻断，停止后续动作: \(reason)")
                    stopRound = true
                    roundEndReason = "安全阻断"
                case .failed(let reason):
                    print("动作失败，停止后续动作: \(reason)")
                    stopRound = true
                    roundEndReason = "动作失败"
                default:
                    break
                }
                roundExecutedActions.append(action)
                if stopRound { break }
            }

            stepsDone = step
            checkpoint.step = step
            checkpoint.nextStep = step + 1
            checkpoint.history = Array(history.entries.suffix(40))
            checkpoint.linkedNoteIDs = workspace.taskNoteIDs(taskID: workspaceRecord.id)
            checkpoint.updatedAt = Date()
            workspace.checkpointStore.save(checkpoint)
            if stopRound {
                if let roundEndReason {
                    endReason = roundEndReason
                    switch roundEndReason {
                    case "模型 done": taskStatus = "completed"
                    case "等待用户处理": taskStatus = TaskCheckpoint.statusPaused
                    case "安全阻断": taskStatus = TaskCheckpoint.statusBlocked
                    case "动作失败": taskStatus = TaskCheckpoint.statusFailed
                    default: taskStatus = TaskCheckpoint.statusStopped
                    }
                }
                break
            }
            if step >= maxSteps {
                endReason = "达到最大轮数"
                taskStatus = TaskCheckpoint.statusMaxSteps
                break
            }
            if stop.shouldStop {
                print("已停止（连续两次 Esc 或停止请求）")
                endReason = "用户停止"
                taskStatus = TaskCheckpoint.statusStopped
                break
            }

            if dryRun {
                // dry-run 不注入，不会改变画面；如需多轮则复用本地图片或重新抓屏，跳过变化门控等待。
                if let overrideFrame {
                    pendingFrame = overrideFrame
                } else if !stop.shouldStop {
                    let captured = try await ScreenCaptureService.captureJPEG(
                        maxLongEdge: maxEdge,
                        jpegQuality: quality,
                        requestPermissionIfNeeded: false,
                        request: selectionRequest
                    )
                    pendingFrame = CLIFrame(
                        data: captured.jpegData,
                        width: captured.pixelWidth,
                        height: captured.pixelHeight,
                        bounds: captured.displayBounds,
                        fingerprint: captured.fingerprint,
                        displayContext: ScreenshotContext(captured: captured, displays: ScreenCaptureService.onlineDisplays()),
                        capturedAt: captured.capturedAt
                    )
                }
                continue
            }

            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if stop.shouldStop {
                print("已停止（连续两次 Esc 或停止请求）")
                endReason = "用户停止"
                taskStatus = TaskCheckpoint.statusStopped
                break
            }

            if let saveDir {
                if let after = try? await ScreenCaptureService.captureJPEG(
                    maxLongEdge: maxEdge,
                    jpegQuality: quality,
                    requestPermissionIfNeeded: false,
                    request: selectionRequest
                ) {
                    let path = "\(saveDir)/step-\(step)-after.jpg"
                    try? writeJPEG(after.jpegData, to: path)
                    print("执行后截图: \(path) (\(after.pixelWidth)x\(after.pixelHeight)) · \(after.displayLabel)")
                }
            }

            guard let reference = frame.fingerprint else {
                // 本地图片可能无指纹；退化为直接抓新帧
                if let captured = try? await ScreenCaptureService.captureJPEG(
                    maxLongEdge: maxEdge,
                    jpegQuality: quality,
                    requestPermissionIfNeeded: false,
                    request: selectionRequest
                ) {
                    pendingFrame = CLIFrame(
                        data: captured.jpegData,
                        width: captured.pixelWidth,
                        height: captured.pixelHeight,
                        bounds: captured.displayBounds,
                        fingerprint: captured.fingerprint,
                        displayContext: ScreenshotContext(captured: captured, displays: ScreenCaptureService.onlineDisplays()),
                        capturedAt: captured.capturedAt
                    )
                }
                continue
            }

            print("变化门控: 等待画面变化（timeout=\(changeTimeout)s interval=\(pollInterval)s threshold=\(changeThreshold)）...")
            if let change = await ScreenPerception.waitForChange(
                reference: reference,
                timeout: changeTimeout,
                interval: pollInterval,
                maxLongEdge: maxEdge,
                jpegQuality: quality,
                threshold: changeThreshold,
                request: selectionRequest
            ) {
                consecutiveUnchangedRounds = 0
                print("画面变化: 指纹差异 \(String(format: "%.2f", change.diff)) > 阈值 \(changeThreshold)，采用新画面")
                pendingFrame = CLIFrame(
                    data: change.image.jpegData,
                    width: change.image.pixelWidth,
                    height: change.image.pixelHeight,
                    bounds: change.image.displayBounds,
                    fingerprint: change.image.fingerprint,
                    displayContext: ScreenshotContext(captured: change.image, displays: ScreenCaptureService.onlineDisplays()),
                    capturedAt: change.image.capturedAt
                )
            } else {
                consecutiveUnchangedRounds += 1
                let reason = progressWaitActive ? "加载/等待进度中，画面暂未变化" : "画面暂时无变化"
                print("画面在 \(changeTimeout)s 内\(reason)（连续 \(consecutiveUnchangedRounds) 轮，阈值 \(changeThreshold)），继续下一轮观察。")
                continue
            }
        }
        } catch {
            endReason = "出错: \(error.localizedDescription)"
            taskStatus = TaskCheckpoint.statusFailed
            print("执行出错: \(error.localizedDescription)")
        }

        workspace.updateTask(id: workspaceRecord.id) { taskRecord in
            taskRecord.status = taskStatus
            taskRecord.steps = stepsDone
            taskRecord.maxSteps = maxSteps
            taskRecord.summary = endReason
        }
        if taskStatus == TaskCheckpoint.statusCompleted {
            workspace.checkpointStore.remove(forTaskID: workspaceRecord.id)
        } else {
            checkpoint.step = max(0, stepsDone)
            checkpoint.nextStep = checkpoint.step + 1
            checkpoint.totalSteps = maxSteps
            checkpoint.history = Array(history.entries.suffix(40))
            checkpoint.linkedNoteIDs = workspace.taskNoteIDs(taskID: workspaceRecord.id)
            checkpoint.status = taskStatus
            checkpoint.wasPaused = taskStatus == TaskCheckpoint.statusPaused
            checkpoint.updatedAt = Date()
            workspace.checkpointStore.save(checkpoint)
        }
        workspace.appendAudit(kind: "task", message: "CLI 结束（\(endReason)）status=\(taskStatus)")

        let elapsed = Date().timeIntervalSince(sessionStarted)
        print("")
        print("闭环结束（\(endReason)），总耗时 \(String(format: "%.2f", elapsed))s，累积记录 \(history.count) 条（会话历史已裁剪，最多 \(history.maxEntries) 条/\(history.maxTotalChars) 字符）。")
    }

    static func commandNotes(_ args: CLIArgs) throws {
        let workspace = makeCLIWorkspace(args, markRunningInterrupted: false)
        let sub = (args.positionals.first ?? "list").lowercased()
        let rest = Array(args.positionals.dropFirst())
        let fmt = ISO8601DateFormatter()

        func printNote(_ note: NoteRecord, fullBody: Bool) {
            let task = note.taskID?.uuidString ?? "-"
            print("\(note.id.uuidString)  \(note.title)  file=\(note.fileName ?? "-")  task=\(task)  context=\(note.includeInContext ? "true" : "false")  updated=\(fmt.string(from: note.updatedAt))")
            if fullBody {
                if let path = workspace.noteFilePath(id: note.id) { print("路径: \(path)") }
                print("---")
                print(note.body)
                print("---")
            }
        }

        switch sub {
        case "list", "ls":
            let query = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let all = workspace.notes()
            let filtered = query.isEmpty ? all : all.filter { $0.title.lowercased().contains(query) || $0.body.lowercased().contains(query) }
            print("笔记目录: \(workspace.notesDirectory)（\(filtered.count)/\(all.count) 条）")
            for note in filtered { printNote(note, fullBody: false) }
        case "read", "show":
            guard let ref = rest.first ?? args.options["--id"] else {
                throw CLIError.message("用法: skydive-re notes read <id|文件名|标题>")
            }
            guard let note = workspace.findNote(reference: ref) else { throw CLIError.message("未找到笔记: \(ref)") }
            printNote(note, fullBody: true)
        case "create", "new", "add":
            let title = (args.options["--title"] ?? rest.first ?? "Untitled Note").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = args.options["--body"] ?? (rest.count > 1 ? rest.dropFirst().joined(separator: " ") : "")
            let include = args.flags.contains("--include-context")
            guard let note = workspace.createNote(title: title, body: body, includeInContext: include) else {
                throw CLIError.message("创建笔记失败")
            }
            print("已创建: \(note.id.uuidString) \(note.fileName ?? "")")
            print("路径: \(workspace.noteFilePath(id: note.id) ?? "-")")
        case "update", "edit":
            guard let ref = rest.first ?? args.options["--id"], let note = workspace.findNote(reference: ref) else {
                throw CLIError.message("用法: skydive-re notes update <id|文件名|标题> [--title T] [--body B]")
            }
            let title = args.options["--title"]
            let body = args.options["--body"]
            let include: Bool? = args.flags.contains("--include-context") ? true : (args.flags.contains("--no-include-context") ? false : nil)
            guard let updated = workspace.updateNote(id: note.id, title: title, body: body, includeInContext: include) else {
                throw CLIError.message("更新笔记失败: \(ref)")
            }
            print("已更新: \(updated.id.uuidString) \(updated.title)")
            print("路径: \(workspace.noteFilePath(id: updated.id) ?? "-")")
        case "append":
            guard let ref = rest.first ?? args.options["--id"], let note = workspace.findNote(reference: ref) else {
                throw CLIError.message("用法: skydive-re notes append <id|文件名|标题> <文本>")
            }
            let text = args.options["--text"] ?? rest.dropFirst().joined(separator: " ")
            guard !text.isEmpty else { throw CLIError.message("追加内容不能为空") }
            guard let updated = workspace.appendNote(id: note.id, text: text) else {
                throw CLIError.message("追加笔记失败: \(ref)")
            }
            print("已追加: \(updated.id.uuidString) \(updated.title) (+\(text.count) 字符)")
        case "delete", "rm":
            guard let ref = rest.first ?? args.options["--id"], let note = workspace.findNote(reference: ref) else {
                throw CLIError.message("用法: skydive-re notes delete <id|文件名|标题>")
            }
            workspace.deleteNote(id: note.id)
            print("已删除: \(note.id.uuidString) \(note.title)")
        case "link":
            guard let ref = rest.first ?? args.options["--id"], let note = workspace.findNote(reference: ref) else {
                throw CLIError.message("用法: skydive-re notes link <笔记> <task-id>")
            }
            guard let rawTask = rest.dropFirst().first ?? args.options["--task"], let taskID = UUID(uuidString: rawTask) else {
                throw CLIError.message("--task 需要合法任务 UUID")
            }
            guard workspace.linkNote(noteID: note.id, taskID: taskID) else {
                throw CLIError.message("关联笔记失败: \(ref)")
            }
            print("已关联: \(note.id.uuidString) -> task \(taskID.uuidString)")
        case "unlink":
            guard let ref = rest.first ?? args.options["--id"], let note = workspace.findNote(reference: ref) else {
                throw CLIError.message("用法: skydive-re notes unlink <笔记>")
            }
            _ = workspace.unlinkNote(noteID: note.id)
            print("已取消关联: \(note.id.uuidString) \(note.title)")
        case "dir", "folder":
            try? workspace.notesStore.ensureDirectory()
            print(workspace.notesDirectory)
        default:
            throw CLIError.message("未知 notes 子命令: \(sub)（支持 list/read/create/update/append/delete/link/unlink/dir）")
        }
    }

    static func commandResume(_ args: CLIArgs) async throws {
        let workspace = makeCLIWorkspace(args, markRunningInterrupted: false)
        let store = workspace.checkpointStore
        let fmt = ISO8601DateFormatter()
        if args.flags.contains("--list") {
            let all = store.all()
            if all.isEmpty {
                print("没有已保存的检查点（\(store.path)）")
                return
            }
            print("检查点文件: \(store.path)")
            for cp in all {
                let taskShort = cp.taskID?.uuidString.prefix(8) ?? "-"
                let recoverable = cp.isRecoverable ? "可恢复" : "已完成"
                print("\(cp.id) task=\(taskShort) status=\(cp.statusDisplayName)/\(cp.status) step=\(cp.step)/\(cp.totalSteps) next=\(cp.nextStep) \(recoverable) updated=\(fmt.string(from: cp.updatedAt)) prompt=\(cp.prompt.prefix(60))")
            }
            return
        }
        let target = args.positionals.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "latest"
        let base: TaskCheckpoint?
        if target.lowercased() == "latest" {
            base = store.load()
        } else if let cp = store.load(id: target) {
            base = cp
        } else if let taskID = UUID(uuidString: target), let cp = store.load(forTaskID: taskID) {
            base = cp
        } else {
            base = nil
        }
        guard let found = base, found.isRecoverable else {
            throw CLIError.message("未找到可恢复的检查点: \(target)（用 `skydive-re resume --list` 查看）")
        }
        let extend = max(1, min(50, args.options["--extend"].flatMap { Int($0) } ?? 5))
        guard var plan = store.prepareResume(id: found.id, extendSteps: extend) else {
            throw CLIError.message("检查点不可恢复: \(found.id)")
        }
        if found.isWaitingForUser {
            plan = TaskUserWaitRecovery.attachResumeContext(
                to: plan,
                userText: nil,
                screenChanged: false,
                waitingReason: found.waitingForUserReason
            )
            store.save(plan)
        }
        var maxSteps = TaskStepBudget.unlimited
        if let raw = args.options["--max-steps"], let n = Int(raw) {
            maxSteps = max(plan.step + 1, max(1, n))
        }
        let startStep = max(1, plan.step + 1)
        plan.totalSteps = maxSteps
        plan.nextStep = startStep
        store.save(plan)

        let config = try loadConfig(args)
        let preferences = SettingsStore().settings
        var runSettings = preferences
        if let enabled = plan.autoSafetyReviewEnabled { runSettings.autoSafetyReviewEnabled = enabled }
        if let strict = plan.safetyReviewStrictness, let parsed = SafetyReviewStrictness(rawValue: strict) {
            runSettings.safetyReviewStrictness = parsed
        }
        if let timeout = plan.confirmationTimeoutSeconds { runSettings.confirmationTimeoutSeconds = timeout }
        let dryRun = args.flags.contains("--dry-run") ? true : plan.dryRun
        let maxEdge = args.options["--max-edge"].flatMap { Int($0) } ?? 1280
        let quality = args.options["--quality"].flatMap { Double($0) } ?? 0.7
        let delay = max(0, min(30, args.options["--delay"].flatMap { Double($0) } ?? 0.6))
        let changeTimeout = max(0.1, min(15, args.options["--change-timeout"].flatMap { Double($0) } ?? 2.0))
        let pollInterval = max(0.05, min(5, args.options["--poll-interval"].flatMap { Double($0) } ?? 0.25))
        let changeThreshold = max(0, min(100, args.options["--change-threshold"].flatMap { Double($0) } ?? 6.0))
        let requestPermission = args.flags.contains("--request-permission")
        let saveDir = args.options["--save-dir"]
        let selectionRequest = displaySelectionRequest(from: args, settings: runSettings)

        let taskID: UUID
        if let existingID = plan.taskID, let existing = workspace.task(id: existingID) {
            taskID = existing.id
            workspace.updateTask(id: taskID) { task in
                task.status = "running"
                task.steps = plan.step
                task.maxSteps = maxSteps
                task.dryRun = dryRun
                task.summary = ""
                for noteID in plan.linkedNoteIDs where !task.noteIDs.contains(noteID) {
                    task.noteIDs.append(noteID)
                }
            }
        } else {
            let record = workspace.addTask(TaskRecord(
                task: plan.prompt,
                status: "running",
                dryRun: dryRun,
                steps: plan.step,
                maxSteps: maxSteps,
                summary: "",
                noteIDs: plan.linkedNoteIDs
            ))
            taskID = record.id
        }
        plan.taskID = taskID
        plan.dryRun = dryRun
        plan.status = TaskCheckpoint.statusRunning
        plan.wasPaused = false
        plan.nextStep = startStep
        plan.updatedAt = Date()
        store.save(plan)

        print("从检查点恢复任务 \(plan.id)（task=\(taskID.uuidString.prefix(8))）")
        print("已完成 \(plan.step) 步，从第 \(startStep)/\(maxSteps) 步继续；历史 \(plan.history.count) 条；dryRun=\(dryRun)；恢复前会重新抓取当前画面")
        if let steer = plan.pendingSteering, !steer.isEmpty {
            print("保留待注入补充指令: \(steer)")
        }
        if let saveDir { try FileManager.default.createDirectory(atPath: saveDir, withIntermediateDirectories: true) }

        let client = ModelClient(config: config)
        let stop = StopController()
        stop.installMonitors()
        defer { stop.removeMonitors() }
        let physicalMonitor = PhysicalInputMonitor()
        let quietPeriodsEnabled = runSettings.clickQuietPeriodMs > 0 || runSettings.pointerQuietPeriodMs > 0 || runSettings.keyboardQuietPeriodMs > 0
        if quietPeriodsEnabled { _ = physicalMonitor.start() }
        defer { physicalMonitor.stop() }
        // 任务级执行器/复核器/安全门：恢复任务同样跨轮保留并统一收尾。
        let safetyReviewer = ActionSafetyReviewer(
            config: SafetyReviewConfig(
                enabled: runSettings.autoSafetyReviewEnabled,
                strictness: runSettings.safetyReviewStrictness
            ),
            modelReviewer: runSettings.autoSafetyReviewEnabled ? ModelSafetyReviewAdapter(config: config) : nil
        )
        let safetyGate = SafetyGate()
        let executor = InputExecutor(
            dryRun: dryRun,
            safetyGate: safetyGate,
            mapper: CoordinateMapper(
                imageWidth: 1,
                imageHeight: 1,
                screenBounds: CGRect(x: 0, y: 0, width: 1, height: 1)
            ),
            confirmationProvider: CLIConfirmationProvider(stop: stop),
            confirmationTimeout: runSettings.confirmationTimeoutSeconds,
            config: InputExecutionConfig(settings: runSettings),
            environment: InputExecutorEnvironment(
                lastPhysicalInputProvider: { physicalMonitor.lastPhysicalInputTimestamp() },
                cancelProvider: { stop.shouldStop },
                auditLog: { line in print(line) },
                lastExternalTargetPIDProvider: { ExternalApplicationTracker.shared.lastPID() },
                targetPIDAtPointProvider: { point in
                    WindowTargetResolver.ownerPID(at: point, excluding: Int32(getpid()))
                },
                externalTargetObserver: { pid in ExternalApplicationTracker.shared.record(pid) }
            ),
            safetyReviewer: safetyReviewer,
            notesHandler: WorkspaceNotesActionHandler(workspace: workspace, taskID: taskID)
        )
        defer {
            _ = executor.releaseAllHeldInputs()
            executor.resetTaskState()
            safetyReviewer.reset()
        }

        var history = SessionHistory()
        for entry in plan.history { history.append(entry) }
        var pendingSteering = plan.pendingSteering
        var cp = plan
        var overrideFrame: CLIFrame?
        if let imagePath = args.options["--image"] {
            let loaded = try loadImageFile(imagePath)
            overrideFrame = CLIFrame(
                data: loaded.data,
                width: loaded.width,
                height: loaded.height,
                bounds: ScreenCaptureService.unionDisplayBounds(),
                fingerprint: ScreenCaptureService.fingerprint(ofImageData: loaded.data)
            )
            print("首轮使用显式 --image: \(imagePath) (\(loaded.width)x\(loaded.height))")
        }
        var pendingFrame: CLIFrame?
        var consecutiveUnchangedRounds = 0
        var consecutiveProgressWaitRounds = 0
        var progressWaitActive = false
        var endReason = "达到最大轮数"
        var taskStatus = "completed"
        var stepsDone = plan.step
        let sessionStarted = Date()

        do {
        for step in startStep...maxSteps {
            progressWaitActive = false
            if stop.shouldStop {
                endReason = "用户停止"
                taskStatus = TaskCheckpoint.statusStopped
                break
            }
            print("")
            print("=== 恢复第 \(step)/\(maxSteps) 轮 ===")
            var frame: CLIFrame
            if let pending = pendingFrame {
                frame = pending
                pendingFrame = nil
            } else if step == startStep, let firstOverride = overrideFrame {
                frame = firstOverride
                overrideFrame = nil
            } else {
                // 恢复/继续前重新抓取当前屏幕画面，避免使用过期截图。
                let captured = try await ScreenCaptureService.captureJPEG(
                    maxLongEdge: maxEdge,
                    jpegQuality: quality,
                    requestPermissionIfNeeded: requestPermission,
                    request: selectionRequest
                )
                frame = CLIFrame(
                    data: captured.jpegData,
                    width: captured.pixelWidth,
                    height: captured.pixelHeight,
                    bounds: captured.displayBounds,
                    fingerprint: captured.fingerprint,
                    displayContext: ScreenshotContext(captured: captured, displays: ScreenCaptureService.onlineDisplays()),
                    capturedAt: captured.capturedAt
                )
                print("抓屏: \(frame.width)x\(frame.height)，\(frame.data.count) 字节 · \(captured.displayLabel)")
            }
            if let saveDir {
                let path = "\(saveDir)/resume-step-\(step)-before.jpg"
                try writeJPEG(frame.data, to: path)
                print("保存截图: \(path)")
            }

            var effectivePrompt = plan.prompt
            if let steer = pendingSteering, !steer.isEmpty {
                effectivePrompt += "\n\nUser steering while running: \(steer)"
                history.append("用户补充指令：\(steer)")
                pendingSteering = nil
                cp.pendingSteering = nil
            }
            let notesPayload: NotesContextPayload? = (runSettings.notesContextEnabled && runSettings.notesContextMaxChars > 0)
                ? workspace.notesContextPayload(
                    taskID: taskID,
                    maxChars: runSettings.notesContextMaxChars,
                    includeRecent: runSettings.notesContextIncludeRecent
                )
                : nil
            let axContext = cliAXContext(settings: runSettings)
            if let error = axContext.error {
                print("AX 上下文未注入: \(error)")
            } else if let payload = axContext.payload {
                print("AX 上下文: \(payload.includedNodes)/\(payload.totalNodes) 元素，\(payload.charCount) 字符，truncated=\(payload.truncated)")
            }
            let resumeFrameContext = OfficialFrameContext.live(
                frameCapturedAt: frame.capturedAt,
                heldModifiers: HeldModifierSnapshot.currentSystemModifiers(),
                customInstructions: runSettings.customInstructions
            )
            let reply = try await client.send(
                task: effectivePrompt,
                imageJPEG: frame.data,
                imageWidth: frame.width,
                imageHeight: frame.height,
                step: step,
                maxSteps: maxSteps,
                history: history.entries,
                customInstructions: runSettings.customInstructions,
                modelSpeed: runSettings.modelSpeed,
                displayContext: frame.displayContext,
                notesContext: notesPayload,
                accessibilityContext: axContext.payload,
                frameContext: resumeFrameContext
            )
            printModelReplyDiagnostics(reply)
            let actions = try cliActionPlan(for: reply)
            print("模型: HTTP \(reply.httpStatus)，\(String(format: "%.2f", reply.elapsed))s，返回 \(actions.count) 个动作")

            let mapper = CoordinateMapper(
                imageWidth: Double(frame.width),
                imageHeight: Double(frame.height),
                screenBounds: frame.bounds
            )
            // 任务级执行器跨轮复用；每轮只更新坐标映射器。
            executor.mapper = mapper

            var stopRound = false
            var roundEndReason: String?
            var roundExecutedActions: [Action] = []
            for (index, action) in actions.enumerated() {
                if stop.shouldStop {
                    stopRound = true
                    roundEndReason = "用户停止"
                    break
                }
                if safetyGate.wouldExceedActionLimit(action, index: index) {
                    // 安全软截断：与 UI 会话一致，只截断本轮剩余命令，下一轮带新截图继续，不把任务判成阻断。
                    let line = "第\(step)轮动作过多（超过极端防失控软上限 \(safetyGate.maxActionsPerStep)）：剩余动作留到下一轮继续，不影响任务"
                    print(line)
                    history.append(line)
                    cp.history = Array(history.entries.suffix(40))
                    cp.lastActionSummary = line
                    cp.updatedAt = Date()
                    store.save(cp)
                    workspace.appendAudit(kind: "execution", message: line)
                    break
                }
                let context = ActionExecutionContext(
                    commandID: "r\(step)-c\(index + 1)",
                    round: step,
                    streamSeq: UInt64(index + 1),
                    frameToken: nil
                )
                let record = executor.execute(action, index: index, total: actions.count, context: context)
                printRecord(record, index: index, total: actions.count)
                history.append("第\(step)轮 \(action.summary) -> \(outcomeText(record.outcome))")
                if step > 1 { cp.step = max(cp.step, step - 1) }
                cp.nextStep = cp.step + 1
                cp.history = Array(history.entries.suffix(40))
                cp.lastActionSummary = action.summary
                cp.pendingSteering = pendingSteering
                cp.linkedNoteIDs = workspace.taskNoteIDs(taskID: taskID)
                cp.updatedAt = Date()
                store.save(cp)
                switch record.outcome {
                case .stopped(let reason):
                    stopRound = true
                    roundEndReason = "安全停止：\(reason)"
                case .done(let message):
                    let previousProgressRounds = TaskLoopPolicy.isProgressMessage(message, task: plan.prompt)
                        ? consecutiveProgressWaitRounds : 0
                    let decision = TaskLoopPolicy.doneDecision(
                        priorActions: roundExecutedActions,
                        message: message,
                        task: plan.prompt,
                        consecutiveProgressRounds: previousProgressRounds
                    )
                    switch decision {
                    case .deferUntilVerified(let progress):
                        let progressText = (progress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let isProgress = TaskLoopPolicy.isProgressMessage(message, task: plan.prompt)
                        if isProgress { consecutiveProgressWaitRounds += 1 } else { consecutiveProgressWaitRounds = 0 }
                        progressWaitActive = isProgress
                        let prefix = TaskLoopPolicy.hasInterfaceAction(roundExecutedActions) ? "界面动作后输出 done" : "输出加载/等待进度 done"
                        let line = "第\(step)轮\(prefix)「\(progressText.isEmpty ? "(无文本)" : progressText)」：仅作为进度提示，不结束任务；继续下一轮抓新截图确认"
                        print(line)
                        history.append(line)
                        cp.lastActionSummary = line
                    case .waitForUser(let reason):
                        let waitMessage = TaskLoopPolicy.waitForUserDisplayMessage(for: reason)
                        let line = "第\(step)轮模型请求用户处理「\(reason)」：暂停并保存原任务「\(plan.prompt)」断点，不标记完成"
                        print(line)
                        print(waitMessage)
                        history.append(line)
                        cp.waitingForUserReason = reason
                        cp.lastActionSummary = line
                        stopRound = true
                        roundEndReason = "等待用户处理"
                        progressWaitActive = false
                    case .complete:
                        stopRound = true
                        roundEndReason = "模型完成"
                        progressWaitActive = false
                    }
                case .blocked(let reason):
                    print("安全闸门/权限阻断，停止后续动作: \(reason)")
                    stopRound = true
                    roundEndReason = "安全阻断"
                case .failed(let reason):
                    print("动作失败，停止后续动作: \(reason)")
                    stopRound = true
                    roundEndReason = "动作失败"
                default:
                    break
                }
                roundExecutedActions.append(action)
                if stopRound { break }
            }
            stepsDone = step
            cp.step = step
            cp.nextStep = step + 1
            cp.history = Array(history.entries.suffix(40))
            cp.pendingSteering = pendingSteering
            cp.linkedNoteIDs = workspace.taskNoteIDs(taskID: taskID)
            cp.updatedAt = Date()
            store.save(cp)
            if stopRound {
                endReason = roundEndReason ?? "The conversation ended"
                switch endReason {
                case "模型完成": taskStatus = TaskCheckpoint.statusCompleted
                case "等待用户处理": taskStatus = TaskCheckpoint.statusPaused
                case "安全阻断": taskStatus = TaskCheckpoint.statusBlocked
                case "动作失败": taskStatus = TaskCheckpoint.statusFailed
                default: taskStatus = TaskCheckpoint.statusStopped
                }
                break
            }
            if step >= maxSteps {
                endReason = "达到最大轮数"
                taskStatus = TaskCheckpoint.statusMaxSteps
                break
            }
            if dryRun {
                continue
            }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if stop.shouldStop {
                endReason = "用户停止"
                taskStatus = TaskCheckpoint.statusStopped
                break
            }
            guard let reference = frame.fingerprint else {
                continue
            }
            print("变化门控: 等待画面变化（timeout=\(changeTimeout)s）...")
            if let change = await ScreenPerception.waitForChange(
                reference: reference,
                timeout: changeTimeout,
                interval: pollInterval,
                maxLongEdge: maxEdge,
                jpegQuality: quality,
                threshold: changeThreshold,
                request: selectionRequest
            ) {
                consecutiveUnchangedRounds = 0
                pendingFrame = CLIFrame(
                    data: change.image.jpegData,
                    width: change.image.pixelWidth,
                    height: change.image.pixelHeight,
                    bounds: change.image.displayBounds,
                    fingerprint: change.image.fingerprint,
                    displayContext: ScreenshotContext(captured: change.image, displays: ScreenCaptureService.onlineDisplays()),
                    capturedAt: change.image.capturedAt
                )
            } else {
                consecutiveUnchangedRounds += 1
                let reason = progressWaitActive ? "加载/等待进度中，画面暂未变化" : "画面暂时无变化"
                print("画面在 \(changeTimeout)s 内\(reason)（连续 \(consecutiveUnchangedRounds) 轮），继续下一轮观察。")
                continue
            }
        }
        } catch let error as CaptureError {
            endReason = "抓屏失败: \(error.localizedDescription)"
            taskStatus = TaskCheckpoint.statusFailed
            print("恢复执行出错: \(error.localizedDescription)")
        } catch {
            endReason = "出错: \(error.localizedDescription)"
            taskStatus = TaskCheckpoint.statusFailed
            print("恢复执行出错: \(error.localizedDescription)")
        }

        workspace.updateTask(id: taskID) { task in
            task.status = taskStatus
            task.steps = stepsDone
            task.maxSteps = maxSteps
            task.summary = endReason
        }
        if taskStatus == TaskCheckpoint.statusCompleted {
            store.remove(forTaskID: taskID)
        } else {
            cp.step = max(0, stepsDone)
            cp.nextStep = cp.step + 1
            cp.totalSteps = maxSteps
            cp.history = Array(history.entries.suffix(40))
            cp.pendingSteering = pendingSteering
            cp.linkedNoteIDs = workspace.taskNoteIDs(taskID: taskID)
            cp.status = taskStatus
            cp.wasPaused = taskStatus == TaskCheckpoint.statusPaused
            cp.updatedAt = Date()
            store.save(cp)
        }
        let elapsed = Date().timeIntervalSince(sessionStarted)
        print("")
        print("恢复执行结束（\(endReason)），状态=\(taskStatus)，耗时 \(String(format: "%.2f", elapsed))s；总历史 \(history.count) 条。")
        if taskStatus != TaskCheckpoint.statusCompleted {
            print("断点已保留，可再次运行 `skydive-re resume \(plan.id)` 继续。")
        }
    }

    static func commandWatch(_ args: CLIArgs) async throws {
        let seconds = max(1, min(120, args.options["--seconds"].flatMap { Double($0) } ?? 5))
        let interval = max(0.05, min(5, args.options["--interval"].flatMap { Double($0) } ?? 0.25))
        let threshold = max(0, min(100, args.options["--change-threshold"].flatMap { Double($0) } ?? 6.0))
        let maxEdge = args.options["--max-edge"].flatMap { Int($0) } ?? 1280
        let quality = args.options["--quality"].flatMap { Double($0) } ?? 0.7
        let outDir = args.options["--out-dir"]
        if let outDir {
            try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        }
        let stop = StopController()
        stop.installMonitors()
        defer { stop.removeMonitors() }
        let watchSelection = displaySelectionRequest(from: args, settings: SettingsStore().settings)

        print("连续屏幕感知启动: \(String(format: "%.2f", seconds))s，interval=\(interval)s（约 \(String(format: "%.1f", 1.0 / interval))fps），指纹阈值=\(threshold)，最长边=\(maxEdge)")
        var last: FrameFingerprint?
        var frames = 0
        var changedFrames = 0
        let started = Date()
        let deadline = started.addingTimeInterval(seconds)
        var saved = 0
        while Date() < deadline {
            if stop.shouldStop {
                print("已停止（连续两次 Esc 或停止请求）")
                break
            }
            let captured = try await ScreenCaptureService.captureJPEG(
                maxLongEdge: maxEdge,
                jpegQuality: quality,
                requestPermissionIfNeeded: false,
                request: watchSelection
            )
            frames += 1
            let diff = last.map { $0.meanAbsoluteDifference(to: captured.fingerprint) } ?? 0
            let changed = last == nil || captured.fingerprint.isChanged(comparedTo: last!, threshold: threshold) == true
            if changed {
                changedFrames += 1
                let timestamp = String(format: "%.2f", Date().timeIntervalSince(started))
                if let outDir {
                    saved += 1
                    let path = "\(outDir)/watch-\(String(format: "%04d", saved)).jpg"
                    try writeJPEG(captured.jpegData, to: path)
                    print("[\(timestamp)s] 帧 \(frames) 变化 diff=\(String(format: "%.2f", diff)) -> 保存 \(path)")
                } else {
                    print("[\(timestamp)s] 帧 \(frames) 变化 diff=\(String(format: "%.2f", diff)) (\(captured.pixelWidth)x\(captured.pixelHeight), \(captured.jpegData.count) 字节)")
                }
                last = captured.fingerprint
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            try? await Task.sleep(nanoseconds: UInt64(min(interval, remaining) * 1_000_000_000))
        }
        let elapsed = Date().timeIntervalSince(started)
        print("感知结束: 抓帧 \(frames)，变化 \(changedFrames)，跳过无变化 \(max(0, frames - changedFrames))，耗时 \(String(format: "%.2f", elapsed))s")
    }

    static func voiceTransport(
        from args: CLIArgs,
        settings: SkydiveRESettings? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> VoiceTransport {
        let effective = ASRConfigLoader.load(environment: environment, settings: settings)
        func batchOverride() -> ASRConfig {
            var batch = effective.batch
            if let base = args.options["--asr-base"], !base.isEmpty {
                batch.baseURL = ASRConfig.normalizedBase(base)
            }
            if let model = args.options["--asr-model"], !model.isEmpty {
                batch.model = model
            }
            return batch
        }
        if args.flags.contains("--asr-batch-fallback") {
            return .batchASR(batchOverride())
        }
        if let ws = args.options["--ws"], !ws.isEmpty {
            var stream = effective.streaming
            stream.wsURL = ws
            if let model = args.options["--asr-model"], !model.isEmpty {
                stream.model = model
            }
            return .streamingWS(stream)
        }
        let hasBatchOverride = args.options["--asr-base"] != nil || args.options["--asr-model"] != nil
        if hasBatchOverride {
            if effective.mode == .streamingWS, args.options["--asr-base"] == nil {
                var stream = effective.streaming
                if let model = args.options["--asr-model"], !model.isEmpty { stream.model = model }
                return .streamingWS(stream)
            }
            return .batchASR(batchOverride())
        }
        return VoiceTransport.defaultTransport(environment: environment, settings: settings)
    }

    /// 离线 TTS 检查：只做清洗/策略/配置值域校验/读取系统 voice 元数据，绝不实例化合成器或播放音频。
    static func commandSpeech(_ args: CLIArgs) throws {
        var policy = SpeechOutputPolicy.voiceOnly
        if let raw = args.options["--policy"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let parsed = SpeechOutputPolicy(rawValue: raw) else {
                throw CLIError.message("无效 --policy: \(raw)（可选 off / voice_only / always）")
            }
            policy = parsed
        }
        var rate: Float = 0.5
        if let raw = args.options["--rate"] {
            guard let value = Float(raw), value.isFinite, SpeechOutputConfiguration.rateRange.contains(value) else {
                throw CLIError.message("无效 --rate: \(raw)（范围 0.1...1.0）")
            }
            rate = value
        }
        var volume: Float = 1.0
        if let raw = args.options["--volume"] {
            guard let value = Float(raw), value.isFinite, SpeechOutputConfiguration.volumeRange.contains(value) else {
                throw CLIError.message("无效 --volume: \(raw)（范围 0...1）")
            }
            volume = value
        }
        var maxChars = SpeechTextSanitizer.defaultMaxChars
        if let raw = args.options["--max-chars"] {
            guard let value = Int(raw), SpeechTextSanitizer.maxCharsRange.contains(value) else {
                throw CLIError.message("无效 --max-chars: \(raw)（范围 40...1000）")
            }
            maxChars = value
        }
        let voiceConfig = args.options["--voice"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let origin: SpeechTaskOrigin
        if let raw = args.options["--origin"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let parsed = SpeechTaskOrigin(rawValue: raw) else {
                throw CLIError.message("无效 --origin: \(raw)（可选 voice / text）")
            }
            origin = parsed
        } else {
            origin = .voice
        }
        let event: SpeechEventKind
        if let raw = args.options["--event"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let parsed = SpeechEventKind(rawValue: raw) else {
                throw CLIError.message("无效 --event: \(raw)（可选 final_answer / clarification / blocked / safety_review / error）")
            }
            event = parsed
        } else {
            event = .finalAnswer
        }
        let config = SpeechOutputConfiguration(
            policy: policy,
            rate: rate,
            volume: volume,
            voiceIdentifier: voiceConfig.isEmpty ? nil : voiceConfig,
            maxChars: maxChars
        )
        let allVoices = SpeechVoiceCatalog.systemVoices()
        let chinese = allVoices.filter { $0.isChinese }
        let resolved = SpeechVoiceCatalog.resolveVoiceIdentifier(configured: voiceConfig, voices: allVoices)
        let say = args.options["--say"] ?? ""
        let cleaned = SpeechTextSanitizer.sanitize(say, maxChars: config.maxChars)
        let decision = SpeechOutputPolicyEvaluator.decide(policy: config.policy, origin: origin, event: event)
        let decisionText: String
        switch decision {
        case .speak: decisionText = "speak"
        case .skip(let reason): decisionText = "skip:\(reason.rawValue)"
        }
        if args.flags.contains("--json") {
            let payload: [String: Any] = [
                "playback": false,
                "policy": config.policy.rawValue,
                "origin": origin.rawValue,
                "event": event.rawValue,
                "decision": decisionText,
                "rate": Double(config.rate),
                "volume": Double(config.volume),
                "max_chars": config.maxChars,
                "voice_configured": voiceConfig,
                "voice_resolved": resolved ?? "",
                "voice_count": allVoices.count,
                "chinese_voice_count": chinese.count,
                "raw_text": say,
                "cleaned_text": cleaned,
                "cleaned_length": cleaned.count,
                "voices": allVoices.map { ["identifier": $0.identifier, "name": $0.name, "language": $0.language, "quality": $0.quality] }
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            print(String(data: data, encoding: .utf8) ?? "{}")
            return
        }
        print("TTS 离线检查（不播放音频、不抓麦、不改系统音量/默认输出）")
        print("策略: \(config.policy.rawValue)（\(config.policy.chineseDescription)） 来源: \(origin.rawValue) 事件: \(event.rawValue) 判定: \(decisionText)")
        print("语速: \(String(format: "%.2f", config.rate)) 音量: \(String(format: "%.2f", config.volume)) 最大字数: \(config.maxChars)")
        print("语音配置: \(voiceConfig.isEmpty ? "系统默认（优先中文）" : voiceConfig) -> \(resolved ?? "系统默认")")
        print("系统可用语音: \(allVoices.count) 个（中文 \(chinese.count) 个）")
        if args.flags.contains("--voices") {
            for voice in allVoices {
                let tag = voice.isChinese ? "zh" : "other"
                print("  [\(tag)] \(voice.identifier) | \(voice.name) | \(voice.language) | quality=\(voice.quality)")
            }
        }
        if !say.isEmpty {
            print("原文长度: \(say.count) 清洗后长度: \(cleaned.count)")
            print("清洗后文本: \(cleaned.isEmpty ? "（空，跳过播报）" : cleaned)")
        } else if !args.flags.contains("--voices") && !args.flags.contains("--check") {
            print("提示: 加 --say TEXT 查看清洗结果，或 --voices 列出系统语音；本命令不会播放。")
        }
    }

    static func commandVoice(_ args: CLIArgs) async throws {
        // voice --say / --voices 作为离线 TTS 检查入口，不触碰麦克风与 ASR。
        if args.options["--say"] != nil || args.flags.contains("--voices") {
            try commandSpeech(args)
            return
        }
        let settings = SettingsStore().settings
        var env = ProcessInfo.processInfo.environment
        if let input = args.options["--input"], !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            env["SKYDIVE_AUDIO_INPUT"] = input
        }
        let transport = voiceTransport(from: args, settings: settings)
        let readiness = VoicePermissionEvaluator.readiness(
            micStatus: AVCaptureDevice.authorizationStatus(for: .audio),
            transport: transport
        )
        let defaultDevice = AudioInputDeviceInfo.defaultInputDeviceInfo()
        let allInputs = AudioInputDeviceInfo.allInputDevices()
        print("语音转写通道: \(transport.summary)")
        print("系统默认输入: \(defaultDevice?.summary ?? "未检测到")")
        print("可用输入设备: \(allInputs.isEmpty ? "无" : allInputs.map { $0.summary }.joined(separator: "、"))")
        print("语音输入设备: \(AudioInputDeviceInfo.effectiveInputSummary(environment: env))")
        switch AudioInputDeviceInfo.selectInputDevice(environment: env) {
        case .configured(let device):
            if device.isBluetooth {
                print("提示: 指定的是蓝牙输入设备（\(device.name)），若无声请改用自动（优先内置）或 SKYDIVE_AUDIO_INPUT=内置。")
            }
        case .systemDefault(let device):
            if AudioInputDeviceInfo.isBluetoothAutoFallback(selected: device, systemDefault: defaultDevice), let device, let defaultDevice {
                print("自动回退: 系统默认 \(defaultDevice.summary) 是蓝牙输入（可能无信号），应用内自动改用内置麦克风 \(device.summary)（不改系统设置）。")
            } else if device?.isBluetooth == true {
                print("提示: 当前系统默认是蓝牙输入且没有可用的内置麦克风可回退；请连接内置麦克风或松开蓝牙后重试。")
            }
        case .notFound(let requested, _):
            print("提示: 找不到指定输入设备 \(requested)，请检查 SKYDIVE_AUDIO_INPUT 或设为 default/auto。")
        }
        print("就绪状态: \(readiness.message)")
        if args.flags.contains("--check") {
            return
        }

        // 构造 WAV 走完整语音链路（VAD/流式/回退），不占用真实麦克风。
        if let file = args.options["--file"], !file.isEmpty {
            let wav = try Data(contentsOf: URL(fileURLWithPath: file))
            guard let parsed = WAVBuilder.parsePCM(from: wav), parsed.bitsPerSample == 16 else {
                throw CLIError.message("需要 16bit PCM WAV（say -v Tingting -o /tmp/t.wav --data-format=LEI16@16000 \"...\"）")
            }
            let expectedRate: Int
            let expectedChannels: Int
            let vadSilence: Double
            switch transport {
            case .streamingWS(let config):
                expectedRate = config.sampleRate
                expectedChannels = config.channels
                vadSilence = config.vadSilenceSeconds
            case .batchASR:
                expectedRate = WAVBuilder.sampleRate
                expectedChannels = WAVBuilder.channels
                vadSilence = 0
            case .systemSpeech:
                expectedRate = WAVBuilder.sampleRate
                expectedChannels = WAVBuilder.channels
                vadSilence = 0
            case .off:
                throw CLIError.message("未配置语音识别（ASR）：请在 设置 → 语音识别（ASR） 选择模式并填写配置，或直接使用文字输入。")
            }
            guard parsed.sampleRate == expectedRate, parsed.channels == expectedChannels else {
                throw CLIError.message("需要 \(expectedRate)Hz / \(expectedChannels)ch / 16bit PCM WAV（当前 \(parsed.sampleRate)Hz / \(parsed.channels)ch）")
            }
            let speed = max(0.1, args.options["--speed"].flatMap { Double($0) } ?? 1.0)
            let duration = Double(parsed.pcm.count) / Double(expectedRate * expectedChannels * 2)
            let peak = VoiceSignalTracker.peakWindowRMS(parsed.pcm)
            print("模拟音频: \(file) 时长 \(String(format: "%.2f", duration))s 倍速 \(speed) 峰值RMS \(String(format: "%.4f", peak))")
            let controller = VoiceInputController(transport: transport, environment: env, settings: settings)
            controller.onNotice = { message in
                fputs("notice: \(message)\n", stderr)
            }
            let lock = NSLock()
            var partial = ""
            var finalText = ""
            var errorText = ""
            var finished = false
            controller.onPartial = { text in
                lock.lock()
                partial = text
                lock.unlock()
                print("partial: \(text)")
            }
            controller.onFinal = { text in
                lock.lock()
                finalText = text
                finished = true
                lock.unlock()
                print("final: \(text)")
            }
            controller.onError = { message in
                lock.lock()
                errorText = message
                finished = true
                lock.unlock()
                print("error: \(message)")
            }
            controller.onStateChange = { newState in
                print("state: \(newState.label)")
            }
            let maxDuration = min(60, max(5, (duration + vadSilence + 2.0) / speed + 4.0))
            print("开始模拟回放（maxDuration \(String(format: "%.1f", maxDuration))s；静音 \(vadSilence)s 后自动结束）...")
            controller.startSimulatedPCM(parsed.pcm, sampleRate: parsed.sampleRate, channels: parsed.channels, maxDuration: maxDuration, speed: speed)
            let deadline = Date().addingTimeInterval(maxDuration + transportTimeout(transport) + (VoiceTransport.fallbackBatchConfig(environment: env, settings: settings)?.timeoutSeconds ?? 0) + 5)
            while Date() < deadline {
                lock.lock()
                let done = finished
                lock.unlock()
                if done { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            lock.lock()
            let done = finished
            let resultError = errorText
            let resultFinal = finalText
            let resultPartial = partial
            lock.unlock()
            if !done {
                controller.cancel()
                throw CLIError.message("模拟语音转写等待超时，已取消；可改用文字输入。")
            }
            if !resultError.isEmpty {
                throw CLIError.message(resultError)
            }
            if resultFinal.isEmpty {
                throw CLIError.message("语音未返回文本（partial=\(resultPartial)），请重试或使用文字输入。")
            }
            print("转写完成: \(resultFinal)")
            return
        }

        let seconds = max(1, min(30, args.options["--seconds"].flatMap { Double($0) } ?? 3))
        let controller = VoiceInputController(transport: transport, environment: env, settings: settings)
        controller.onNotice = { message in
            fputs("notice: \(message)\n", stderr)
        }
        let lock = NSLock()
        var partial = ""
        var finalText = ""
        var errorText = ""
        var state: VoiceEngineState = .idle
        var finished = false
        controller.onPartial = { text in
            lock.lock()
            partial = text
            lock.unlock()
            print("partial: \(text)")
        }
        controller.onFinal = { text in
            lock.lock()
            finalText = text
            finished = true
            lock.unlock()
            print("final: \(text)")
        }
        controller.onError = { message in
            lock.lock()
            errorText = message
            finished = true
            lock.unlock()
            print("error: \(message)")
        }
        controller.onStateChange = { newState in
            lock.lock()
            state = newState
            lock.unlock()
            print("state: \(newState.label)")
        }
        print("开始录音 \(String(format: "%.1f", seconds))s（通道：\(transport.shortLabel)；macOS 可能首次请求麦克风/语音识别权限）...")
        controller.start(maxDuration: seconds + 2)
        let stopAt = Date().addingTimeInterval(seconds)
        while Date() < stopAt {
            lock.lock()
            let done = finished
            lock.unlock()
            if done { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        lock.lock()
        let alreadyDone = finished
        lock.unlock()
        if !alreadyDone {
            print("停止录音，等待转写...")
            controller.stop()
            let deadline = Date().addingTimeInterval(max(20, transportTimeout(transport) + (VoiceTransport.fallbackBatchConfig(environment: env, settings: settings)?.timeoutSeconds ?? 0) + 5))
            while Date() < deadline {
                lock.lock()
                let done = finished
                lock.unlock()
                if done { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            lock.lock()
            let done = finished
            lock.unlock()
            if !done {
                controller.cancel()
                throw CLIError.message("语音转写等待超时，已取消；可改用文字输入。")
            }
        }
        lock.lock()
        let resultError = errorText
        let resultFinal = finalText
        let resultPartial = partial
        lock.unlock()
        if !resultError.isEmpty {
            throw CLIError.message(resultError)
        }
        if resultFinal.isEmpty {
            throw CLIError.message("语音未返回文本（partial=\(resultPartial)），请重试或使用文字输入。")
        }
        print("转写完成: \(resultFinal)")
    }

    static func transportTimeout(_ transport: VoiceTransport) -> Double {
        switch transport {
        case .off: return SkydiveRESettings.defaultASRTimeoutSeconds
        case .systemSpeech: return SkydiveRESettings.defaultASRTimeoutSeconds
        case .batchASR(let config): return config.timeoutSeconds
        case .streamingWS(let config): return config.timeoutSeconds
        }
    }

    static func commandASR(_ args: CLIArgs) async throws {
        guard let file = args.options["--file"] else {
            throw CLIError.message("用法: skydive-re asr --file audio.wav [--asr-base URL] [--asr-model MODEL]")
        }
        let wav = try Data(contentsOf: URL(fileURLWithPath: file))
        let env = ProcessInfo.processInfo.environment
        let settings = SettingsStore().settings
        let effective = ASRConfigLoader.load(environment: env, settings: settings)
        var config = effective.batch
        if config.baseURL.isEmpty { config.baseURL = ASRConfig.defaultBase }
        if let base = args.options["--asr-base"] { config.baseURL = ASRConfig.normalizedBase(base) }
        if let model = args.options["--asr-model"], !model.isEmpty { config.model = model }
        print("批处理 ASR: \(config.summary)，音频 \(wav.count) 字节")
        let started = Date()
        let result = try await ASRClient(config: config).transcribe(wavData: wav)
        print("文本: \(result.text)")
        print("模型=\(result.model ?? config.model) duration=\(result.duration.map { String(format: "%.2f", $0) } ?? "?")s elapsed=\(result.elapsed.map { String(format: "%.3f", $0) } ?? "?")s rtf=\(result.rtf.map { String(format: "%.3f", $0) } ?? "?") 总耗时 \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
    }

    static func commandStreamASR(_ args: CLIArgs) async throws {
        guard let file = args.options["--file"] else {
            throw CLIError.message("用法: skydive-re stream-asr --file audio.wav [--ws WS_URL]（默认 ws://127.0.0.1:18310/v1/streaming-asr，可用 SKYDIVE_ASR_WS 覆盖）")
        }
        let wav = try Data(contentsOf: URL(fileURLWithPath: file))
        let env = ProcessInfo.processInfo.environment
        let effective = ASRConfigLoader.load(environment: env, settings: SettingsStore().settings)
        let config: StreamingASRConfig
        if let ws = args.options["--ws"], !ws.isEmpty {
            config = StreamingASRConfig(wsURL: ws, model: effective.streaming.model)
        } else if !effective.streaming.wsURL.isEmpty {
            config = effective.streaming
        } else {
            config = StreamingASRConfig.load(environment: env)
        }
        guard let parsed = WAVBuilder.parsePCM(from: wav),
              parsed.bitsPerSample == 16,
              parsed.channels == config.channels,
              parsed.sampleRate == config.sampleRate else {
            throw CLIError.message("需要 \(config.sampleRate)Hz / \(config.channels)ch / 16bit PCM WAV（say -v Tingting -o /tmp/t.wav --data-format=LEI16@16000 \"...\"）")
        }
        let session = try StreamingASRSession(config: config)
        defer { session.close() }
        print("流式 WS: \(session.url.absoluteString)")
        let lock = NSLock()
        var finished = false
        var finalText = ""
        var errorText = ""
        let receiveTask = Task.detached {
            while !Task.isCancelled {
                do {
                    guard let event = try await session.receiveEvent() else { break }
                    lock.lock()
                    switch event {
                    case .ready(let model):
                        print("ready: model=\(model ?? "?")")
                    case .partial(let text, let seq):
                        print("partial[\(seq ?? 0)]: \(text)")
                    case .final(let text, let seq):
                        print("final[\(seq ?? 0)]: \(text)")
                        finalText = text
                        finished = true
                    case .error(let message):
                        errorText = message
                        finished = true
                    case .unknown(let type):
                        print("unknown: \(type)")
                    }
                    let stopLoop = finished
                    lock.unlock()
                    if stopLoop { break }
                } catch {
                    lock.lock()
                    errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    finished = true
                    lock.unlock()
                    break
                }
            }
        }

        let chunkBytes = max(320, (config.sampleRate / 10) * config.channels * 2)
        var offset = 0
        var sentChunks = 0
        while offset < parsed.pcm.count {
            let end = min(parsed.pcm.count, offset + chunkBytes)
            let chunk = parsed.pcm.subdata(in: offset..<end)
            try await session.sendAudio(pcm: chunk)
            sentChunks += 1
            offset = end
        }
        try await session.sendEnd()
        print("已发送 \(sentChunks) 个 ~100ms 音频分片 + end，等待 final...")

        let deadline = Date().addingTimeInterval(config.timeoutSeconds + 5)
        while Date() < deadline {
            lock.lock()
            let done = finished
            lock.unlock()
            if done { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        receiveTask.cancel()
        lock.lock()
        let done = finished
        let resultError = errorText
        let resultFinal = finalText
        lock.unlock()
        if !resultError.isEmpty {
            throw CLIError.message("流式 ASR 失败: \(resultError)")
        }
        if !done || resultFinal.isEmpty {
            throw CLIError.message("流式 ASR 未在超时内返回 final，可插拔端点可能不可用；已退出。")
        }
        print("流式转写完成: \(resultFinal)")
    }

    static func commandUI() throws {
        let app = NSApplication.shared
        let controller = OverlayController()
        overlayController = controller
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

extension CLIError {
    var exitCodeForCLI: Int32 {
        switch self {
        case .exitCode(let code, _): return Int32(code)
        default: return 1
        }
    }
}

var overlayController: OverlayController?
