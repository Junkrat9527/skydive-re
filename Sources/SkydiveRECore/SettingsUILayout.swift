import Foundation

/// 设置窗口的可测试布局契约：模型配置必须位于首屏内容第一项，打开设置即可看到。
public enum SettingsUILayout {
    public static let panelWidth: Double = 740
    public static let panelHeight: Double = 720
    public static let minimumPanelHeight: Double = 480

    public static let modelSectionTitle = "模型配置"
    public static let modelMenuTitle = "模型配置…"
    public static let asrSectionTitle = "语音识别（ASR）"

    /// 实际 buildUI 的分区顺序（极简设置只保留模型配置 + 可选语音识别模型）。
    public static let leadingSectionTitles: [String] = [
        modelSectionTitle,
        asrSectionTitle
    ]

    public static var modelSectionIndex: Int {
        leadingSectionTitles.firstIndex(of: modelSectionTitle) ?? -1
    }

    public static var modelSectionIsFirst: Bool {
        modelSectionIndex == 0
    }
}
