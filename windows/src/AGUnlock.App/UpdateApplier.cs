using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using AGUnlock.Core;

namespace AGUnlock.App;

public static class UpdateApplier
{
    public static async Task DownloadAndStageUpdateAsync(UpdateInfo info, CancellationToken ct = default)
    {
        if (!AppUpdater.IsAllowedDownloadUrl(info.AssetDownloadUrl))
        {
            throw new EngineException("Недопустимый URL обновления");
        }

        var workDir = Path.Combine(Path.GetTempPath(), $"ag-unlock-update-{Guid.NewGuid():N}");
        Directory.CreateDirectory(workDir);
        var assetPath = Path.Combine(workDir, info.AssetName);
        var extractDir = Path.Combine(workDir, "extracted");

        using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(3) };
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("AG-unlock", AppUpdater.CurrentVersion));

        var assetBytes = await client.GetByteArrayAsync(info.AssetDownloadUrl, ct).ConfigureAwait(false);
        await File.WriteAllBytesAsync(assetPath, assetBytes, ct).ConfigureAwait(false);

        if (!string.IsNullOrWhiteSpace(info.ChecksumsUrl) && AppUpdater.IsAllowedDownloadUrl(info.ChecksumsUrl))
        {
            var checksumsText = await client.GetStringAsync(info.ChecksumsUrl, ct).ConfigureAwait(false);
            if (!AppUpdater.VerifySha256(assetPath, info.AssetName, checksumsText))
            {
                try { Directory.Delete(workDir, recursive: true); } catch { }
                throw new EngineException("Контрольная сумма SHA-256 обновления не совпала");
            }
        }

        if (info.AssetName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            var targetDirInfo = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            bool needElevation = !string.IsNullOrWhiteSpace(programFiles) &&
                targetDirInfo.StartsWith(programFiles, StringComparison.OrdinalIgnoreCase);

            var psi = new ProcessStartInfo
            {
                FileName = assetPath,
                Arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /RESTARTAPPLICATIONS",
                UseShellExecute = true,
            };
            if (needElevation)
            {
                psi.Verb = "runas";
            }
            Process.Start(psi);
            return;
        }

        ZipFile.ExtractToDirectory(assetPath, extractDir, overwriteFiles: true);
        var newApp = Path.Combine(extractDir, "AGUnlock.App.exe");
        var newHelper = Path.Combine(extractDir, "AGUnlock.HostsHelper.exe");
        if (!File.Exists(newApp) || !File.Exists(newHelper))
        {
            try { Directory.Delete(workDir, recursive: true); } catch { }
            throw new EngineException("В архиве обновления отсутствуют исполняемые файлы AG unlock");
        }

        var targetDir = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        var scriptPath = Path.Combine(workDir, "apply_update.ps1");
        var currentPid = Environment.ProcessId;

        var script = $$"""
            $ErrorActionPreference = 'Stop'
            $pidToWait = {{currentPid}}
            $deadline = (Get-Date).AddSeconds(20)
            while ((Get-Date) -lt $deadline) {
                if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }
                Start-Sleep -Milliseconds 200
            }
            Start-Sleep -Milliseconds 300
            $src = '{{EscapePs(extractDir)}}'
            $dst = '{{EscapePs(targetDir)}}'
            Copy-Item -Path (Join-Path $src 'AGUnlock.App.exe') -Destination (Join-Path $dst 'AGUnlock.App.exe') -Force
            Copy-Item -Path (Join-Path $src 'AGUnlock.HostsHelper.exe') -Destination (Join-Path $dst 'AGUnlock.HostsHelper.exe') -Force
            $readme = Join-Path $src 'README.md'
            if (Test-Path $readme) {
                Copy-Item -Path $readme -Destination (Join-Path $dst 'README.md') -Force
            }
            Start-Process -FilePath (Join-Path $dst 'AGUnlock.App.exe') -WorkingDirectory $dst
            try { Remove-Item -Path '{{EscapePs(workDir)}}' -Recurse -Force } catch {}
            """;

        await File.WriteAllTextAsync(scriptPath, script, Encoding.UTF8, ct).ConfigureAwait(false);

        Process.Start(new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = $"-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{scriptPath}\"",
            UseShellExecute = false,
            CreateNoWindow = true,
        });
    }

    private static string EscapePs(string s) => s.Replace("'", "''");
}
