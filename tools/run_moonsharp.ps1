# Runs the offline tests on MoonSharp, the Lua interpreter LuaCs uses in the game, instead of reference Lua.
# From the repo root (PowerShell 7):
#   pwsh -NoProfile -File tools/run_moonsharp.ps1 [-Dll <path to MoonSharp.Interpreter.dll>] [-Parts <n>]
# Without -Dll it uses the copy inside the installed "Lua For Barotrauma" Workshop item (id 2559634234).
# -Parts n (4 by default) runs the tests in n parts one after another, each in a process of its own (QM_PART=i/n: every
# n-th test), since one process running them all grows past 7 GB (each test loads the mod again and MoonSharp frees
# little); it ends with the total. -Parts 1 runs them all in this process.
# Exit code: 0 when every test passes, 1 when a test fails or the script raises, 2 when the DLL is missing.
param(
    [string]$Dll,
    [string]$Script = "tests/run_tests.lua",
    [int]$Parts = 4
)
$ErrorActionPreference = "Stop"

if ($Parts -gt 1) {
    $passed, $failed, $code = 0, 0, 0
    try {
        for ($i = 1; $i -le $Parts; $i++) {
            $env:QM_PART = "$i/$Parts"
            $summary = $null
            $childArgs = @("-NoProfile", "-File", $PSCommandPath, "-Script", $Script, "-Parts", "1")
            if ($Dll) { $childArgs += @("-Dll", $Dll) }
            & pwsh @childArgs 2>&1 | ForEach-Object {
                $line = "$_"
                if ($line -match '^Quartermaster tests: (\d+) passed, (\d+) failed') { $summary = $Matches }
                [Console]::Out.WriteLine($line)
            }
            $childCode = $LASTEXITCODE
            if ($childCode -eq 2) { exit 2 }
            if ($null -eq $summary) {
                [Console]::Error.WriteLine("Part $i of $Parts ended with no summary (exit code $childCode).")
                $code = 1
            } else {
                $passed += [int]$summary[1]
                $failed += [int]$summary[2]
            }
            if ($childCode -ne 0) { $code = 1 }
        }
    }
    finally {
        Remove-Item Env:QM_PART -ErrorAction SilentlyContinue
    }
    [Console]::Out.WriteLine("Quartermaster tests, $Parts parts: $passed passed, $failed failed")
    if ($failed -gt 0) { $code = 1 }
    exit $code
}

function Find-MoonSharpDll {
    $roots = @()
    $steam = (Get-ItemProperty -Path "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
    if ($steam) {
        $roots += $steam
        $vdf = Join-Path $steam "steamapps/libraryfolders.vdf"
        if (Test-Path $vdf) {
            foreach ($line in Get-Content $vdf) {
                if ($line -match '"path"\s+"(.+)"') { $roots += $Matches[1].Replace("\\", "\") }
            }
        }
    }
    foreach ($root in $roots) {
        $candidate = Join-Path $root "steamapps/workshop/content/602960/2559634234/Windows/Client/MoonSharp.Interpreter.dll"
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

if (-not $Dll) { $Dll = Find-MoonSharpDll }
if (-not $Dll -or -not (Test-Path $Dll)) {
    Write-Error "MoonSharp.Interpreter.dll not found. Install Lua For Barotrauma, or pass -Dll <path>." -ErrorAction Continue
    exit 2
}

Add-Type -Path $Dll
$scriptPath = (Resolve-Path $Script).Path.Replace("\", "/")

$lua = [MoonSharp.Interpreter.Script]::new([MoonSharp.Interpreter.CoreModules]::Preset_Complete)
$lua.Options.DebugPrint = [Action[string]] { param($text) [Console]::Out.WriteLine($text) }

# The tests read arg[0] to find the mod, and end with os.exit(1) on a failure.
$argTable = [MoonSharp.Interpreter.Table]::new($lua)
$argTable.Set([MoonSharp.Interpreter.DynValue]::NewNumber(0), [MoonSharp.Interpreter.DynValue]::NewString($scriptPath))
$lua.Globals.Set("arg", [MoonSharp.Interpreter.DynValue]::NewTable($argTable))
$script:exitCode = 0
$osTable = $lua.Globals.Get("os").Table
$osTable.Set("exit", [MoonSharp.Interpreter.DynValue]::NewCallback(
    [Func[MoonSharp.Interpreter.ScriptExecutionContext, MoonSharp.Interpreter.CallbackArguments, MoonSharp.Interpreter.DynValue]] {
        param($context, $arguments)
        $value = $arguments.RawGet(0, $true)
        $script:exitCode = if ($null -ne $value -and $value.Type -eq [MoonSharp.Interpreter.DataType]::Number) { [int]$value.Number } else { 0 }
        throw [System.OperationCanceledException]::new("os.exit")
    }))

try {
    [void]$lua.DoFile($scriptPath)
}
catch {
    $inner = $_.Exception
    while ($inner.InnerException) { $inner = $inner.InnerException }
    if ($inner -isnot [System.OperationCanceledException]) {
        $message = if ($inner.PSObject.Properties["DecoratedMessage"] -and $inner.DecoratedMessage) { $inner.DecoratedMessage } else { $inner.Message }
        [Console]::Error.WriteLine("MoonSharp error: $message")
        exit 1
    }
}
exit $script:exitCode
