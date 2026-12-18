using System.ComponentModel;
using System.Security.Cryptography;
using System.Text;
using SkydiveRE.Core;

namespace SkydiveRE.Windows.Native;

/// <summary>Windows DPAPI 本机加密（当前用户作用域），仅用于本机设置中的 API Key。</summary>
public sealed class DpapiSecretProtector : ISecretProtector
{
    private const string Prefix = "dpapi:";
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("SkydiveRE.local.v1");

    public string ProtectorName => "Windows DPAPI (CurrentUser)";

    public string Protect(string plaintext)
    {
        if (string.IsNullOrEmpty(plaintext)) return "";
        try
        {
            var bytes = Encoding.UTF8.GetBytes(plaintext);
            var protectedBytes = ProtectedData.Protect(bytes, Entropy, DataProtectionScope.CurrentUser);
            return Prefix + Convert.ToBase64String(protectedBytes);
        }
        catch (CryptographicException ex)
        {
            throw new SecretProtectionException("无法用 Windows DPAPI 加密密钥：" + ex.Message);
        }
    }

    public string Unprotect(string protectedValue)
    {
        if (string.IsNullOrEmpty(protectedValue)) return "";
        try
        {
            if (protectedValue.StartsWith(Prefix, StringComparison.Ordinal))
            {
                var data = Convert.FromBase64String(protectedValue[Prefix.Length..]);
                var bytes = ProtectedData.Unprotect(data, Entropy, DataProtectionScope.CurrentUser);
                return Encoding.UTF8.GetString(bytes);
            }
            if (protectedValue.StartsWith("b64:", StringComparison.Ordinal) || protectedValue.StartsWith("plain:", StringComparison.Ordinal))
                return new Base64SecretProtector().Unprotect(protectedValue);
            return protectedValue;
        }
        catch (Exception ex) when (ex is CryptographicException or FormatException)
        {
            throw new SecretProtectionException("无法用 Windows DPAPI 解密密钥（可能来自其他 Windows 账户或机器）");
        }
    }
}
