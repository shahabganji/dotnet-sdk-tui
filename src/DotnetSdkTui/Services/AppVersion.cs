using System.Diagnostics;
using System.Reflection;
using System.Text.Json;

namespace DotnetSdkTui.Services;

/// <summary>
/// Provides the current app version and checks GitHub for newer releases.
/// </summary>
internal static class AppVersion
{
    private const string GitHubApiUrl = "https://api.github.com/repos/shahabganji/dotnet-sdk-tui/releases/latest";
    private static readonly HttpClient Http = new();

    /// <summary>Gets the current version from the assembly.</summary>
    public static string Current { get; } = GetCurrentVersion();

    /// <summary>Latest available version, null if not yet checked or no update.</summary>
    public static string? LatestAvailable { get; private set; }

    /// <summary>True if a newer version is available on GitHub.</summary>
    public static bool UpdateAvailable => LatestAvailable is not null
        && !string.Equals(LatestAvailable, Current, StringComparison.OrdinalIgnoreCase);

    /// <summary>True while the update check is still in flight.</summary>
    public static bool CheckInProgress { get; private set; }


    /// <summary>
    /// Checks GitHub for the latest release. Non-blocking, swallows errors silently.
    /// </summary>
    public static async Task CheckForUpdateAsync()
    {
        CheckInProgress = true;
        try
        {
            Http.DefaultRequestHeaders.UserAgent.TryParseAdd("dsm");
            string json = await Http.GetStringAsync(GitHubApiUrl);
            using var doc = JsonDocument.Parse(json);
            string? tagName = doc.RootElement.GetProperty("tag_name").GetString();
            if (tagName is null) return;

            // Strip leading 'v' from tag (e.g. "v0.2.0" -> "0.2.0")
            string remoteVersion = tagName.StartsWith('v') ? tagName[1..] : tagName;

            if (!string.Equals(remoteVersion, Current, StringComparison.OrdinalIgnoreCase))
                LatestAvailable = remoteVersion;
        }
        catch { /* Network errors, rate limits — silently ignore */ }
        finally { CheckInProgress = false; }
    }

    /// <summary>
    /// Updates through the package manager that installed dsm, or the install script.
    /// </summary>
    public static Task<int> SelfUpdateAsync()
    {
        InstallChannel channel = InstallChannelDetector.Current;
        if (OperatingSystem.IsWindows())
        {
            // Write a temp script that waits for dsm to exit (file lock released),
            // then runs the install script to replace the binary.
            var pid = Environment.ProcessId;
            var scriptPath = Path.Combine(Path.GetTempPath(), $"dsm-update-{pid}-{Guid.NewGuid():N}.cmd");
            var script = $"""
                @echo off
                echo Waiting for dsm to exit...
                :wait
                tasklist /FI "PID eq {pid}" 2>NUL | find /I "{pid}" >NUL
                if not errorlevel 1 (
                    timeout /t 1 /nobreak >NUL
                    goto wait
                )
                echo Installing update...
                {InstallChannelDetector.WindowsUpdateCommandLine(channel)}
                set "status=%ERRORLEVEL%"
                if not "%status%"=="0" (
                    echo Update did not complete. Exit code: %status%
                    pause
                )
                (
                    del "%~f0"
                    exit /b %status%
                )
                """;
            File.WriteAllText(scriptPath, script);

            // Launch the script detached and exit dsm
            using Process? updater = Process.Start(new ProcessStartInfo
            {
                FileName = scriptPath,
                UseShellExecute = true,
                WindowStyle = ProcessWindowStyle.Normal
            });

            return Task.FromResult(updater is null ? -1 : 0);
        }

        // ArgumentList preserves bash quoting even for Homebrew prefixes containing spaces or apostrophes.
        string commandLine = InstallChannelDetector.UnixUpdateCommandLine(channel, InstallChannelDetector.CurrentHomebrewPrefix);
        Dictionary<string, string>? environment = channel == InstallChannel.Homebrew
            ? new() { ["HOMEBREW_NO_ASK"] = "1" }
            : null;
        return ProcessRunner.RunInteractiveAsync("bash",
            ["-o", "pipefail", "-c", commandLine], environment: environment);
    }

    private static string GetCurrentVersion()
    {
        var version = typeof(AppVersion).Assembly.GetName().Version;
        return version?.ToString(3) ?? "0.1.0";
    }
}
