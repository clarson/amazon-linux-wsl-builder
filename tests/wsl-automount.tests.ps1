$ErrorActionPreference = "Stop"
$path = Join-Path $PSScriptRoot "wsl-automount.ps1"
$source = Get-Content -LiteralPath $path -Raw
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw "Cannot parse integration test: $parseErrors" }
$function = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq "Invoke-Wsl"
}, $true)
$mock = @'
function Invoke-Wsl {
    param([string[]]$Arguments)
    switch ($Arguments[0]) {
        "--list" {
            if ($Arguments -contains "--verbose") {
                return "  $script:mockName Stopped $script:mockVersion"
            }
            return $script:mockName
        }
        "--import" {
            $script:mockRoots.Add((Split-Path $Arguments[2] -Parent))
            $script:mockName = $Arguments[1]
            $script:mockVersion = [int]$Arguments[-1]
        }
        "--distribution" {
            $cpuError = "Fatal glibc error: This version of Amazon Linux requires a newer ARM64 processor"
            $startup = $Arguments[-1] -eq "true"
            if ($script:mockVersion -eq 1) {
                if ($script:scenario -eq "cpu" -and $startup) { throw $cpuError }
                if ($script:scenario -eq "other" -and $startup) { throw "Unrelated startup error" }
                if ($script:scenario -eq "setup" -and -not $startup) { throw $cpuError }
            }
            if ($script:scenario -eq "wsl2" -and $script:mockVersion -eq 2) { throw $cpuError }
        }
        "--terminate" {}
        "--unregister" {
            $script:cleanupCount++
            $script:mockName = ""
            if ($script:scenario -eq "cleanup") { throw "Simulated cleanup failure" }
        }
        default { throw "Unexpected WSL arguments: $Arguments" }
    }
}
'@
$test = [scriptblock]::Create($source.Remove(
    $function.Extent.StartOffset, $function.Extent.EndOffset - $function.Extent.StartOffset
).Insert($function.Extent.StartOffset, $mock))
$originalArchitecture = $env:PROCESSOR_ARCHITECTURE
$fixture = [System.IO.Path]::GetTempFileName()
$script:mockRoots = [System.Collections.Generic.List[string]]::new()

try {
    foreach ($case in @(
        @{ Scenario = "cpu"; Architecture = "ARM64"; Fails = $false; Warning = "EXPECTED FAILURE:" },
        @{ Scenario = "pass"; Architecture = "ARM64"; Fails = $false; Warning = "issue may be resolved" },
        @{ Scenario = "cpu"; Architecture = "AMD64"; Fails = $true },
        @{ Scenario = "other"; Architecture = "ARM64"; Fails = $true },
        @{ Scenario = "setup"; Architecture = "ARM64"; Fails = $true },
        @{ Scenario = "wsl2"; Architecture = "ARM64"; Fails = $true },
        @{ Scenario = "cleanup"; Architecture = "ARM64"; Fails = $true }
    )) {
        $env:PROCESSOR_ARCHITECTURE = $case.Architecture
        $script:scenario = $case.Scenario
        $script:mockName = ""
        $script:cleanupCount = 0
        $caught = $null
        $records = [System.Collections.Generic.List[object]]::new()
        try {
            & $test -Al2023Image $fixture -Al2027Image $fixture 3>&1 |
                ForEach-Object { $records.Add($_) }
        }
        catch { $caught = $_ }
        if (($null -ne $caught) -ne $case.Fails) {
            throw "Unexpected result for $($case.Architecture)/$($case.Scenario): $caught"
        }
        if ($case.Warning -and @($records | Where-Object {
            $_ -is [System.Management.Automation.WarningRecord] -and "$_" -like "*$($case.Warning)*"
        }).Count -ne 2) {
            throw "Expected a warning for each distro: $($case.Warning)"
        }
        if ($script:cleanupCount -ne 4) { throw "Not all matrix entries were cleaned up" }
    }
    Write-Host "WSL automount result-handling tests passed"
}
finally {
    $env:PROCESSOR_ARCHITECTURE = $originalArchitecture
    Remove-Item -LiteralPath $fixture -Force
    foreach ($root in ($script:mockRoots | Select-Object -Unique)) {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}
