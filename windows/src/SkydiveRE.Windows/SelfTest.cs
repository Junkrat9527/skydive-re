using System.Runtime.InteropServices;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;

namespace SkydiveRE.Windows;

/// <summary>
/// 不依赖交互桌面的 CLI 自检：校验核心纯逻辑、DPAPI、Media Foundation MP4 实际写入，以及报告 WGC/WinRT/Hello 可用性。
/// 用于 Windows CI smoke（不会抓屏、不会弹出权限或 Hello 对话框）。
/// </summary>
internal static class SelfTest
{
    [DllImport("kernel32.dll")] private static extern bool AttachConsole(int processId);

    public static int Run(string[] args)
    {
        try { AttachConsole(-1); } catch { }
        var log = new List<string>();
        var failures = new List<string>();
        void Check(string name, System.Action body)
        {
            try
            {
                body();
                log.Add("PASS " + name);
            }
            catch (Exception ex)
            {
                failures.Add(name + ": " + ex.Message);
                log.Add("FAIL " + name + ": " + ex.Message);
            }
        }

        Check("core.nv12", () =>
        {
            var bgra = new byte[4 * 4 * 4];
            Array.Fill(bgra, (byte)255);
            var nv12 = Nv12Converter.BgraToNv12(bgra, 4, 4);
            if (nv12.Length != 24 || nv12[0] == 0 || nv12[16] != 128) throw new Exception("NV12 输出异常");
        });
        Check("core.recordingplan", () =>
        {
            var plan = RecordingPlan.Create("/tmp", DateTimeOffset.Parse("2026-01-02T03:04:05+00:00"), 30, 0.75,
                RecordingResolution.P1080, RecordingCodec.H264, RecordingAudioMode.Both, 1, 1, true, 1920, 1080);
            if (!plan.Mp4Path(1).EndsWith("recording-001.mp4") || plan.OutputWidth != 1920 || plan.OutputHeight != 1080)
                throw new Exception("录制计划异常：" + plan.Mp4Path(1));
            if (!RecordingCodecPolicy.Resolve(RecordingCodec.Hevc, false).FallbackUsed) throw new Exception("HEVC 回退策略异常");
        });
        Check("core.hotkey", () =>
        {
            if (!HotkeySpec.TryParse("Ctrl+Alt+Space", out var spec, out var err) || spec.Vk != 0x20 || spec.Modifiers != (HotkeySpec.ModControl | HotkeySpec.ModAlt))
                throw new Exception("热键解析异常：" + err);
            if (HotkeySpec.TryParse("A", out _, out _)) throw new Exception("无修饰键字母热键不应通过");
        });
        Check("security.dpapi", () =>
        {
            var protector = new DpapiSecretProtector();
            var protectedValue = protector.Protect("selftest-secret");
            if (!protectedValue.StartsWith("dpapi:") || protectedValue.Contains("selftest-secret"))
                throw new Exception("DPAPI 未加密");
            if (protector.Unprotect(protectedValue) != "selftest-secret") throw new Exception("DPAPI 解密不一致");
        });
        Check("record.mp4.h264_aac", () => RunMp4Smoke(RecordingCodec.H264, log));
        Check("record.mp4.hevc_or_fallback", () => RunMp4Smoke(RecordingCodec.Hevc, log));

        try { log.Add("INFO WGC supported=" + WgcCaptureService.IsSupported()); }
        catch (Exception ex) { log.Add("INFO WGC probe error=" + ex.Message); }
        try { log.Add("INFO WinRT speech=" + WinRtSpeechSupport.DescribeAvailability("zh-CN")); }
        catch (Exception ex) { log.Add("INFO WinRT speech probe error=" + ex.Message); }
        try
        {
            var availability = WindowsHelloService.CheckAvailabilityAsync().GetAwaiter().GetResult();
            log.Add("INFO WindowsHello availability=" + availability);
        }
        catch (Exception ex) { log.Add("INFO WindowsHello probe error=" + ex.Message); }

        log.Add(failures.Count == 0 ? "SELFTEST OK" : "SELFTEST FAILED: " + string.Join(" | ", failures));
        var outPath = args.SkipWhile(a => !a.Equals("--selftest", StringComparison.OrdinalIgnoreCase))
            .Skip(1)
            .FirstOrDefault(a => !a.StartsWith("--", StringComparison.Ordinal));
        if (string.IsNullOrWhiteSpace(outPath))
            outPath = Path.Combine(Path.GetTempPath(), "skydive-selftest.log");
        try { File.WriteAllLines(outPath, log); } catch { }
        foreach (var line in log)
        {
            try { Console.WriteLine(line); } catch { }
        }
        try { Console.WriteLine("selftest log: " + outPath); } catch { }
        return failures.Count == 0 ? 0 : 1;
    }

    private static void RunMp4Smoke(RecordingCodec requestedCodec, List<string> log)
    {
        var path = Path.Combine(Path.GetTempPath(), $"skydive-selftest-{Guid.NewGuid():N}.mp4");
        try
        {
            const int width = 320, height = 240, fps = 10;
            if (!Mp4SinkWriter.TryCreate(
                    _ => path, width, height, fps, 0.75, requestedCodec,
                    new[] { Mp4AudioTrackKind.Mixed },
                    out var writer, out var actualCodec, out var codecFallback, out var error) || writer is null)
            {
                throw new Exception("MP4 创建失败：" + error);
            }
            try
            {
                var nv12 = new byte[width * height * 3 / 2];
                Array.Fill(nv12, (byte)128);
                long frameDuration = 10_000_000L / fps;
                for (var i = 0; i < 10; i++) writer.WriteVideo(nv12, i * frameDuration, frameDuration);
                var pcm = new byte[1600]; // 800 samples / 50ms
                for (var i = 0; i < 20; i++) writer.WriteAudio(Mp4AudioTrackKind.Mixed, pcm, i * 500_000L, 500_000L);
                if (!writer.Complete(out var closeError))
                    throw new Exception("MP4 收尾失败：" + closeError);
                var info = new FileInfo(path);
                if (!info.Exists || info.Length < 1024)
                    throw new Exception("MP4 文件为空或过小：" + (info.Exists ? info.Length : 0));
                log.Add($"INFO MP4 {requestedCodec}→{actualCodec} size={info.Length} fallback={codecFallback}" +
                        (codecFallback ? " msg=" + writer.CodecFallbackMessage : ""));
                if (requestedCodec == RecordingCodec.Hevc && actualCodec == RecordingCodec.H264 && string.IsNullOrWhiteSpace(writer.CodecFallbackMessage))
                    throw new Exception("HEVC 回退缺少明确提示");
            }
            finally
            {
                writer.Dispose();
            }
        }
        finally
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { }
        }
    }
}
