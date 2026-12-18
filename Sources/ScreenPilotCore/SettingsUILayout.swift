import Foundation

/// 设置窗口的可测试布局契约：模型配置必须位于首屏内容第一项，打开设置即可看到。
public enum SettingsUILayout {
    public static let panelWidth: Double = 740
    public static let panelHeight: Double = 720
    public static let minimumPanelHeight: Double = 480

    public static let modelSectionTitle = "模型配置"
    public static let modelMenuTitle = "模型配置…"
    public static let asrSectionTitle = "语音识别（ASR）"

    /// 实际 buildUI 的前置分区顺序（离线断言用，避免模型/ASR 配置被藏到长滚动区下方）。
    public static let leadingSectionTitles: [String] = [
        modelSectionTitle,
        asrSectionTitle,
        "自定义指令"
    ]

    public static var modelSectionIndex: Int {
        leadingSectionTitles.firstIndex(of: modelSectionTitle) ?? -1
    }

    public static var modelSectionIsFirst: Bool {
        modelSectionIndex == 0
    }
}
