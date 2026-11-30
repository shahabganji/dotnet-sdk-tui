using DotnetSdkTui.Services;

namespace DotnetSdkTui.Tests.Services;

public class InstallChannelTests
{
    [Theory]
    [InlineData("/opt/homebrew/Cellar/dsm/1.1.0/bin/dsm")]
    [InlineData("/usr/local/Cellar/dsm/1.1.0/bin/dsm")]
    [InlineData("/home/linuxbrew/.linuxbrew/Cellar/dsm/1.1.0/bin/dsm")]
    public void Detect_CellarPath_IsHomebrew(string path) =>
        Assert.Equal(InstallChannel.Homebrew, InstallChannelDetector.Detect(path, _ => false));

    [Theory]
    [InlineData(@"C:\Users\me\AppData\Local\Microsoft\WinGet\Packages\ShahabGanji.DotnetSdkManager_Microsoft.Winget.Source_8wekyb3d8bbwe\dotnet-sdk-tui.exe")]
    [InlineData(@"C:\Program Files\WinGet\Packages\ShahabGanji.DotnetSdkManager_Microsoft.Winget.Source_8wekyb3d8bbwe\dotnet-sdk-tui.exe")]
    [InlineData("C:/users/me/appdata/local/microsoft/winget/packages/shahabganji.dotnetsdkmanager_source/dotnet-sdk-tui.exe")]
    public void Detect_WingetPackagesPath_IsWinget(string path) =>
        Assert.Equal(InstallChannel.Winget, InstallChannelDetector.Detect(path, _ => false));

    [Fact]
    public void Detect_DpkgOwnedUsrBin_IsApt() =>
        Assert.Equal(InstallChannel.Apt, InstallChannelDetector.Detect("/usr/bin/dsm", p => p == "/var/lib/dpkg/info/dsm.list"));

    [Theory]
    [InlineData("/usr/bin/dsm")]
    [InlineData("/home/me/.local/bin/dsm")]
    [InlineData(@"C:\Users\me\AppData\Local\dsm\dsm.exe")]
    [InlineData("/opt/homebrew/Cellar/other/1.0/bin/dsm")]
    [InlineData(null)]
    public void Detect_UnknownPath_IsScript(string? path) =>
        Assert.Equal(InstallChannel.Script, InstallChannelDetector.Detect(path, _ => false));

    [Theory]
    [InlineData("/opt/homebrew/Cellar/dsm/1.1.0/bin/dsm", "/opt/homebrew")]
    [InlineData("/home/linuxbrew/.linuxbrew/Cellar/dsm/1.1.0/bin/dsm", "/home/linuxbrew/.linuxbrew")]
    [InlineData(@"/opt/my 'brew'\x/Cellar/dsm/1/bin/dsm", @"/opt/my 'brew'\x")]
    [InlineData("/home/me/.local/bin/dsm", null)]
    public void HomebrewPrefix_IsPartBeforeCellar(string path, string? expected) =>
        Assert.Equal(expected, InstallChannelDetector.HomebrewPrefix(path));

    [Fact]
    public void UnixCommands_UpdateOnlyThroughOwningChannel()
    {
        Assert.Equal("'brew' update && 'brew' upgrade shahabganji/tap/dsm",
            InstallChannelDetector.UnixUpdateCommandLine(InstallChannel.Homebrew, null));
        Assert.Equal("if [ \"$(id -u)\" -eq 0 ]; then apt-get update -o APT::Update::Error-Mode=any && apt-get install --only-upgrade -y dsm; " +
                     "else sudo apt-get update -o APT::Update::Error-Mode=any && sudo apt-get install --only-upgrade -y dsm; fi",
            InstallChannelDetector.UnixUpdateCommandLine(InstallChannel.Apt, null));
        Assert.Contains("install/install.sh | bash",
            InstallChannelDetector.UnixUpdateCommandLine(InstallChannel.Script, null));
        Assert.Contains("winget upgrade --id ShahabGanji.DotnetSdkManager --exact",
            InstallChannelDetector.WindowsUpdateCommandLine(InstallChannel.Winget));
        Assert.Contains("install/install.ps1 | iex",
            InstallChannelDetector.WindowsUpdateCommandLine(InstallChannel.Script));
    }

    [Fact]
    public void BrewCommand_PreservesSpecialCharactersAndFallsBackOnlyWhenMissing()
    {
        const string prefix = @"/opt/my 'brew'\x";
        const string command = prefix + "/bin/brew";
        Assert.Equal(command, InstallChannelDetector.BrewCommand(prefix, p => p == command));
        Assert.Equal(@"'/opt/my '\''brew'\''\x/bin/brew'", InstallChannelDetector.BashQuote(command));
        Assert.Equal("brew", InstallChannelDetector.BrewCommand(prefix, _ => false));
    }

    [Fact]
    public async Task InteractiveArguments_PreserveBashQuotingAndEnvironment()
    {
        if (OperatingSystem.IsWindows())
            return;

        const string value = "space ' quote \" backslash \\ and $literal";
        int exitCode = await ProcessRunner.RunInteractiveAsync("bash",
            ["-o", "pipefail", "-c", "test \"$1\" = \"$DSM_ARG_TEST\"", "dsm-test", value],
            environment: new Dictionary<string, string> { ["DSM_ARG_TEST"] = value });
        Assert.Equal(0, exitCode);
        Assert.Equal(23, await ProcessRunner.RunInteractiveAsync("bash", ["-c", "exit 23"]));
        Assert.NotEqual(0, await ProcessRunner.RunInteractiveAsync("bash", ["-o", "pipefail", "-c", "false | true"]));
    }

    [Fact]
    public async Task HomebrewUpdate_QuotesThePrefixAndDoesNotUpgradeAfterFailedRefresh()
    {
        if (OperatingSystem.IsWindows())
            return;

        string prefix = Path.Combine(Path.GetTempPath(), $"dsm 'brew'\\test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(Path.Combine(prefix, "bin"));
        try
        {
            string brew = Path.Combine(prefix, "bin", "brew");
            string log = Path.Combine(prefix, "commands.log");
            await File.WriteAllTextAsync(brew, """
                #!/bin/sh
                printf '%s\n' "$*" >> "$DSM_BREW_TEST_LOG"
                if [ "$1" = update ]; then exit "$DSM_BREW_TEST_STATUS"; fi
                """);
            File.SetUnixFileMode(brew, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            string command = InstallChannelDetector.UnixUpdateCommandLine(InstallChannel.Homebrew, prefix);
            var environment = new Dictionary<string, string>
            {
                ["DSM_BREW_TEST_LOG"] = log,
                ["DSM_BREW_TEST_STATUS"] = "0",
            };
            Assert.Equal(0, await ProcessRunner.RunInteractiveAsync("bash", ["-c", command], environment: environment));
            Assert.Equal(["update", "upgrade shahabganji/tap/dsm"], await File.ReadAllLinesAsync(log));

            File.Delete(log);
            environment["DSM_BREW_TEST_STATUS"] = "17";
            Assert.Equal(17, await ProcessRunner.RunInteractiveAsync("bash", ["-c", command], environment: environment));
            Assert.Equal(["update"], await File.ReadAllLinesAsync(log));
        }
        finally
        {
            Directory.Delete(prefix, recursive: true);
        }
    }
}
