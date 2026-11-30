namespace DotnetSdkTui.Services;

internal enum InstallChannel
{
    Script,
    Homebrew,
    Winget,
    Apt,
}

internal static class InstallChannelDetector
{
    public const string HomebrewFormula = "shahabganji/tap/dsm";
    public const string WingetPackageId = "ShahabGanji.DotnetSdkManager";
    public const string AptPackage = "dsm";

    private static readonly Lazy<string?> ExecutablePath = new(ResolveExecutablePath);
    private static readonly Lazy<InstallChannel> CurrentChannel = new(() => Detect(ExecutablePath.Value, File.Exists));

    public static InstallChannel Current => CurrentChannel.Value;
    internal static string? CurrentHomebrewPrefix => HomebrewPrefix(ExecutablePath.Value);

    internal static InstallChannel Detect(string? executablePath, Func<string, bool> fileExists)
    {
        if (string.IsNullOrEmpty(executablePath))
            return InstallChannel.Script;

        if (executablePath.Contains("/Cellar/dsm/", StringComparison.Ordinal))
            return InstallChannel.Homebrew;

        // Backslashes are valid Unix filename characters; normalize only the Windows check.
        if (executablePath.Replace('\\', '/').Contains($"/WinGet/Packages/{WingetPackageId}_", StringComparison.OrdinalIgnoreCase))
            return InstallChannel.Winget;

        if (executablePath == "/usr/bin/dsm" && fileExists($"/var/lib/dpkg/info/{AptPackage}.list"))
            return InstallChannel.Apt;

        return InstallChannel.Script;
    }

    internal static string? HomebrewPrefix(string? executablePath)
    {
        if (string.IsNullOrEmpty(executablePath))
            return null;

        int index = executablePath.IndexOf("/Cellar/dsm/", StringComparison.Ordinal);
        return index > 0 ? executablePath[..index] : null;
    }

    internal static string UnixUpdateCommandLine(InstallChannel channel, string? homebrewPrefix) => channel switch
    {
        InstallChannel.Homebrew =>
            $"{BashQuote(BrewCommand(homebrewPrefix))} update && {BashQuote(BrewCommand(homebrewPrefix))} upgrade {HomebrewFormula}",
        InstallChannel.Apt =>
            "if [ \"$(id -u)\" -eq 0 ]; then " +
            $"apt-get update -o APT::Update::Error-Mode=any && apt-get install --only-upgrade -y {AptPackage}; " +
            $"else sudo apt-get update -o APT::Update::Error-Mode=any && sudo apt-get install --only-upgrade -y {AptPackage}; fi",
        _ => "curl -fsSL https://raw.githubusercontent.com/shahabganji/dotnet-sdk-tui/main/install/install.sh | bash",
    };

    internal static string WindowsUpdateCommandLine(InstallChannel channel) => channel switch
    {
        InstallChannel.Winget =>
            $"winget upgrade --id {WingetPackageId} --exact --accept-source-agreements --accept-package-agreements",
        _ => "powershell.exe -ExecutionPolicy Bypass -Command \"irm -UseBasicParsing https://raw.githubusercontent.com/shahabganji/dotnet-sdk-tui/main/install/install.ps1 | iex\"",
    };

    internal static string Describe(InstallChannel channel) => channel switch
    {
        InstallChannel.Homebrew => "Homebrew",
        InstallChannel.Winget => "winget",
        InstallChannel.Apt => "apt",
        _ => "the install script",
    };

    internal static string BashQuote(string value) =>
        "'" + value.Replace("'", "'\\''", StringComparison.Ordinal) + "'";

    internal static string BrewCommand(string? homebrewPrefix, Func<string, bool>? fileExists = null)
    {
        if (homebrewPrefix is null)
            return "brew";

        string candidate = $"{homebrewPrefix}/bin/brew";
        return (fileExists ?? File.Exists)(candidate) ? candidate : "brew";
    }

    private static string? ResolveExecutablePath()
    {
        string? path = Environment.ProcessPath;
        if (string.IsNullOrEmpty(path))
            return null;

        try
        {
            return File.ResolveLinkTarget(path, returnFinalTarget: true)?.FullName ?? Path.GetFullPath(path);
        }
        catch (IOException ex)
        {
            Console.Error.WriteLine($"Could not resolve dsm's install path: {ex.Message}");
            return path;
        }
        catch (UnauthorizedAccessException ex)
        {
            Console.Error.WriteLine($"Could not resolve dsm's install path: {ex.Message}");
            return path;
        }
    }
}
