import Foundation
import LocalAuthentication

/// Touch ID / 设备密码确认（公开 LocalAuthentication API，macOS 14/15 可用）。
public enum TouchIDAuthorizer {
    public static func availability() -> (available: Bool, reason: String) {
        let context = LAContext()
        var error: NSError?
        let can = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        if can {
            var biometryError: NSError?
            let bio = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &biometryError)
            return (true, bio ? "Touch ID 可用" : "设备密码可用（Touch ID 不可用）")
        }
        return (false, error?.localizedDescription ?? "设备未配置 Touch ID/密码")
    }

    public static func authenticate(reason: String, completion: @escaping (Bool, String) -> Void) {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        context.localizedFallbackTitle = "使用密码"
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
            DispatchQueue.main.async {
                if success {
                    completion(true, "已验证")
                } else {
                    completion(false, error?.localizedDescription ?? "验证已取消")
                }
            }
        }
    }
}
