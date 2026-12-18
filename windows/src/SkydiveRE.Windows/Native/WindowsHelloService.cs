using SkydiveRE.Core;
using Windows.Security.Credentials.UI;

namespace SkydiveRE.Windows.Native;

/// <summary>
/// Windows Hello 可选验证（公开 UserConsentVerifier API）。任何异常/不可用都返回失败并交由普通确认回退，
/// 不绕过安全桌面/UAC/凭据界面策略。
/// </summary>
public static class WindowsHelloService
{
    public static async Task<WindowsHelloAvailability> CheckAvailabilityAsync()
    {
        try
        {
            var availability = await UserConsentVerifier.CheckAvailabilityAsync();
            return WindowsHelloPolicy.FromAvailabilityResult((int)availability);
        }
        catch
        {
            return WindowsHelloAvailability.Unavailable;
        }
    }

    public static async Task<(bool Verified, string Detail)> RequestVerificationAsync(string message)
    {
        try
        {
            var result = await UserConsentVerifier.RequestVerificationAsync(message);
            if (result == UserConsentVerificationResult.Verified)
                return (true, "Windows Hello 验证通过");
            var detail = result switch
            {
                UserConsentVerificationResult.DeviceNotPresent => "设备不支持或未检测到 Windows Hello 硬件",
                UserConsentVerificationResult.NotConfiguredForUser => "当前用户尚未配置 Windows Hello（PIN/指纹/人脸）",
                UserConsentVerificationResult.DisabledByPolicy => "Windows Hello 被组策略禁用",
                UserConsentVerificationResult.DeviceBusy => "Windows Hello 设备正忙",
                UserConsentVerificationResult.RetriesExhausted => "验证重试次数已用尽",
                UserConsentVerificationResult.Canceled => "用户取消了 Windows Hello 验证",
                _ => "Windows Hello 验证未通过"
            };
            return (false, detail);
        }
        catch (Exception ex)
        {
            return (false, AppConfig.SanitizeForLog(ex.Message));
        }
    }
}
