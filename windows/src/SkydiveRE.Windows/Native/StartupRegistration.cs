using Microsoft.Win32;
using SkydiveRE.Core;

namespace SkydiveRE.Windows.Native;

/// <summary>开机启动：只写当前用户 HKCU Run（不需要管理员权限，不触碰系统级项）。</summary>
public static class StartupRegistration
{
    public static void Apply(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(WindowsPermissionGuide.StartupRegistryKey, writable: true)
                            ?? Registry.CurrentUser.CreateSubKey(WindowsPermissionGuide.StartupRegistryKey);
            if (key is null) return;
            if (enabled)
            {
                var exe = Environment.ProcessPath;
                if (string.IsNullOrWhiteSpace(exe)) return;
                key.SetValue(WindowsPermissionGuide.StartupValueName, "\"" + exe + "\"");
            }
            else
            {
                key.DeleteValue(WindowsPermissionGuide.StartupValueName, throwOnMissingValue: false);
            }
        }
        catch
        {
            // 注册表不可写/被策略限制时静默忽略，设置页仍保存用户偏好并给出说明
        }
    }

    public static bool IsEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(WindowsPermissionGuide.StartupRegistryKey, writable: false);
            return key?.GetValue(WindowsPermissionGuide.StartupValueName) is string value && value.Length > 0;
        }
        catch { return false; }
    }
}
