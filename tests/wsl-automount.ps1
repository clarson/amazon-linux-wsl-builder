param (
    [Parameter(Mandatory = $true)]
    [string]$Al2023Image,
    [Parameter(Mandatory = $true)]
    [string]$Al2027Image,
    [ValidateSet(1, 2)]
    [int[]]$WslVersion = @(1, 2)
)

$ErrorActionPreference = "Stop"
if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw "This test requires PowerShell 7 (pwsh)."
}

$images = @{
    AL2023 = (Resolve-Path -LiteralPath $Al2023Image).ProviderPath
    AL2027 = (Resolve-Path -LiteralPath $Al2027Image).ProviderPath
}
$windowsExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
if (-not (Test-Path -LiteralPath $windowsExe -PathType Leaf) -or $windowsExe -notmatch '^[A-Za-z]:\\') {
    throw "Cannot find cmd.exe on a local Windows drive."
}
$drive = $windowsExe.Substring(0, 1).ToLowerInvariant()
$mount = "/mnt/$drive"
$marker = "$mount/" + $windowsExe.Substring(3).Replace('\', '/')
$encodedMarker = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($marker))

function Invoke-Wsl {
    param([string[]]$Arguments)

    $description = ($Arguments | ForEach-Object {
        if ($_.Length -gt 200) { "<guest test script>" } else { $_ }
    }) -join " "
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = "wsl.exe"
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    foreach ($argument in $Arguments) {
        [void]$start.ArgumentList.Add($argument)
    }

    $process = [System.Diagnostics.Process]::Start($start)
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(600000)) {
        Stop-Process -Id $process.Id -ErrorAction SilentlyContinue
        $process.WaitForExit()
        throw "WSL command timed out: $description"
    }
    $stdout = $stdoutTask.GetAwaiter().GetResult().Replace("`0", "")
    $stderr = $stderrTask.GetAwaiter().GetResult().Replace("`0", "")
    if ($process.ExitCode -ne 0) {
        throw "WSL command failed (exit $($process.ExitCode)): $description`n$stderr`n$stdout"
    }
    if ($stderr) {
        [Console]::Error.Write($stderr)
    }
    return $stdout
}

function Get-WslNames {
    $names = Invoke-Wsl @("--list", "--quiet")
    return @($names -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Invoke-GuestScript {
    param([string]$Name, [string]$Script)

    $scriptText = $Script.Replace("`r`n", "`n")
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($scriptText))
    $command = "echo $encoded | base64 -d | /bin/bash"
    Invoke-Wsl @("--distribution", $Name, "--exec", "/bin/bash", "-c", $command)
}

$setupScript = @'
set -eu
grep -qx 'DISTRO=__DISTRO__' /usr/lib/wsl/amazon-linux-build-info
command -v rpm >/dev/null
rpm -q util-linux-core shadow-utils sudo >/dev/null
test -x /usr/bin/mount
test -x /usr/bin/sudo
if ! grep -qs ' __MOUNT__ ' /proc/mounts; then
  echo 'Windows drive was not mounted before first-run setup' >&2
  exit 1
fi
if rpm -q autofs >/dev/null 2>&1; then
  echo 'autofs is already installed in the image' >&2
  exit 1
fi
printf 'wsltest\ny\n' | /bin/bash /etc/oobe.sh
grep -qx 'default=wsltest' /etc/wsl.conf
grep -qx 'LANG=__LOCALE__' /etc/locale.conf
test -x /usr/bin/mount
if grep -qx 'enabled=false' /etc/wsl.conf; then
  echo 'Automount was not enabled' >&2
  exit 1
fi
if rpm -q autofs >/dev/null 2>&1; then
  echo 'First-run setup installed autofs' >&2
  exit 1
fi
'@

$verifyScript = @'
set -eu
test "$(id -u)" = 1000
test "$LANG" = '__LOCALE__'
test "$(locale charmap)" = UTF-8
grep -q ' __MOUNT__ ' /proc/mounts
marker=$(printf '%s' __MARKER__ | base64 -d)
test -f "$marker"
command -v rpm >/dev/null
if rpm -q autofs >/dev/null 2>&1; then
  echo 'autofs is installed after restart' >&2
  exit 1
fi
echo 'Windows drive is mounted without autofs'
'@

$runId = [guid]::NewGuid().ToString("N")
$windowsLocale = [System.Globalization.CultureInfo]::CurrentCulture.Name
if ($windowsLocale -cnotmatch '^([a-z]{2,3})-([A-Z]{2})$') {
    throw "Unsupported Windows locale for this test: $windowsLocale"
}
$linuxLocale = "$($Matches[1])_$($Matches[2]).UTF-8"
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "amazon-linux-wsl-test-$runId"
if (Test-Path -LiteralPath $testRoot) {
    throw "Test directory already exists: $testRoot"
}
[void][System.IO.Directory]::CreateDirectory($testRoot)
$failures = [System.Collections.Generic.List[string]]::new()
$retainDirectory = $false
$isArm64 = $env:PROCESSOR_ARCHITECTURE -eq "ARM64"

try {
    foreach ($distro in @("AL2023", "AL2027")) {
        foreach ($version in $WslVersion) {
            $name = "alwsl-test-$runId-$distro-$version"
            $location = Join-Path $testRoot $name
            $attemptedImport = $false
            $checkingStartup = $false
            Write-Host "Testing $distro on WSL $version..."
            try {
                if ((Get-WslNames) -contains $name) {
                    throw "A distribution named $name already exists."
                }
                [void][System.IO.Directory]::CreateDirectory($location)
                $attemptedImport = $true
                Invoke-Wsl @("--import", $name, $location, $images[$distro], "--version", "$version") | Out-Host
                $listing = Invoke-Wsl @("--list", "--verbose")
                if ($listing -notmatch "(?m)^\s*\*?\s*$([regex]::Escape($name))\s+.*\s+$version\s*$") {
                    throw "Imported distribution is not listed as WSL $version."
                }
                $checkingStartup = $true
                $null = Invoke-Wsl @("--distribution", $name, "--exec", "/bin/bash", "-c", "true")
                $checkingStartup = $false
                $setup = $setupScript.Replace("__DISTRO__", $distro).Replace("__MOUNT__", $mount).Replace("__LOCALE__", $linuxLocale)
                $null = Invoke-GuestScript $name $setup
                Invoke-Wsl @("--terminate", $name) | Out-Host
                $verify = $verifyScript.Replace("__MOUNT__", $mount).Replace("__MARKER__", $encodedMarker).Replace("__LOCALE__", $linuxLocale)
                Invoke-GuestScript $name $verify | Out-Host
                Write-Host "PASS: $distro on WSL $version"
                if ($isArm64 -and $version -eq 1) {
                    Write-Warning "$distro passed on ARM64 WSL 1. The WSL 1 CPU-feature issue may be resolved; revisit the WSL 2 recommendation and installer compatibility warning."
                }
            }
            catch {
                $message = "${distro} on WSL ${version}: $($_.Exception.Message)"
                if ($isArm64 -and $version -eq 1 -and $checkingStartup -and
                    $_.Exception.Message.Contains("Fatal glibc error: This version of Amazon Linux requires a newer ARM64 processor")) {
                    Write-Warning "EXPECTED FAILURE: $message"
                }
                else {
                    $failures.Add($message)
                    Write-Warning $message
                }
            }
            finally {
                if ($attemptedImport) {
                    try {
                        if ((Get-WslNames) -contains $name) {
                            Invoke-Wsl @("--unregister", $name) | Out-Host
                        }
                    }
                    catch {
                        $retainDirectory = $true
                        $message = "Could not clean up ${name}: $($_.Exception.Message)"
                        $failures.Add($message)
                        Write-Warning $message
                    }
                }
            }
        }
    }
}
finally {
    if ($retainDirectory) {
        Write-Warning "Test files were retained at $testRoot because cleanup failed."
    }
    else {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}

if ($failures.Count -gt 0) {
    throw "$($failures.Count) WSL test or cleanup failure(s). See the warnings above."
}
