# run_uxp.ps1 - Execute a UXP (.psjs) generation script in Photoshop
# Prerequisites:
#   - Adobe Photoshop 2026 installed and running
#   - Fonts: Roboto-Regular, Roboto-Bold, Roboto-Italic
#   - "WarnRunningScripts 0" in PSUserConfig.txt (Photoshop settings folder),
#     otherwise Photoshop asks for confirmation each time a script is loaded
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File run_uxp.ps1 -Script gen_modern1.psjs
#   powershell -ExecutionPolicy Bypass -File run_uxp.ps1 -Script gen_modern1.psjs -Only fill/gradient_interp_smooth
#   powershell -ExecutionPolicy Bypass -File run_uxp.ps1 -Script gen_modern2.psjs -Only 'text/list_*'

param(
    [Parameter(Mandatory = $true)][string]$Script,
    [string]$Only = '',   # run a single case, or several with a * wildcard
    [string]$Photoshop = 'C:\Program Files\Adobe\Adobe Photoshop 2026\Photoshop.exe',
    [int]$TimeoutSec = 300
)

$scriptPath = Join-Path $PSScriptRoot $Script
if (-not (Test-Path $scriptPath)) { Write-Host "ERROR: Script not found: $scriptPath" -ForegroundColor Red; exit 1 }
$base = ((Split-Path $PSScriptRoot -Parent) -replace '\\', '/') + '/'
$result = Join-Path $PSScriptRoot ([IO.Path]::GetFileNameWithoutExtension($Script) + '.result.json')

# UXP scripts cannot discover their own location, so substitute the repository path into a temporary copy.
$tmp = Join-Path $env:TEMP ("psd-zoo-" + [IO.Path]::GetFileName($Script))
$utf8 = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText($tmp, [IO.File]::ReadAllText($scriptPath).Replace('__PSD_ZOO_BASE__', $base).Replace('__PSD_ZOO_ONLY__', $Only), $utf8)

# Error dialogs raised by failed commands would block the script; dismiss the ones that only offer OK.
Add-Type @'
using System; using System.Runtime.InteropServices;
public class PsdZooWin { [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l); }
'@
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$A = [System.Windows.Automation.AutomationElement]; $T = [System.Windows.Automation.TreeScope]
$mainCond = New-Object System.Windows.Automation.PropertyCondition($A::ClassNameProperty, 'Photoshop')
$dlgCond = New-Object System.Windows.Automation.PropertyCondition($A::ClassNameProperty, 'PSDialogBox')

Remove-Item $result -ErrorAction SilentlyContinue
Write-Host "Running $Script ..." -ForegroundColor Cyan
Start-Process $Photoshop -ArgumentList "`"$tmp`""

$sw = [Diagnostics.Stopwatch]::StartNew()
$done = $false
while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
    Start-Sleep -Milliseconds 700
    if (Test-Path $result) {
        try { $json = Get-Content $result -Raw | ConvertFrom-Json; if ($json.done) { $done = $true; break } } catch {}
    }
    $main = $A::RootElement.FindFirst($T::Children, $mainCond)
    if (-not $main) { continue }
    $dlg = $main.FindFirst($T::Descendants, $dlgCond)
    if ($dlg) {
        $els = $dlg.FindAll($T::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
        $text = (@($els | ForEach-Object { $_.Current.Name } | Where-Object { $_ }) -join ' / ')
        $buttons = @($els | Where-Object { $_.Current.ClassName -eq 'Button' })
        $ok = $buttons | Where-Object { $_.Current.Name -eq 'OK' } | Select-Object -First 1
        $other = @($buttons | Where-Object { $_.Current.Name -notin 'OK', 'Learn how to fix' })
        Write-Host "  [dialog] $text" -ForegroundColor DarkYellow
        if ($ok -and $other.Count -eq 0) {
            [void][PsdZooWin]::PostMessage([IntPtr]$ok.Current.NativeWindowHandle, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)
        } else {
            Write-Host "ERROR: Photoshop is showing a dialog that needs a decision. Answer it in Photoshop and re-run." -ForegroundColor Red
            exit 2
        }
    }
}
Remove-Item $tmp -ErrorAction SilentlyContinue

if (-not $done) { Write-Host "ERROR: Timed out waiting for $result" -ForegroundColor Red; exit 1 }
$json = Get-Content $result -Raw | ConvertFrom-Json
foreach ($p in $json.results.PSObject.Properties) {
    if ("$($p.Value)" -like 'FAIL*') { Write-Host "  $($p.Name): $($p.Value)" -ForegroundColor Red }
    elseif ($Only) {
        # Single-case runs print what Photoshop reports back for the layer, for checking by eye
        $note = if ($null -ne $p.Value.note) { $p.Value.note | ConvertTo-Json -Depth 8 -Compress } else { $p.Value }
        Write-Host "  $($p.Name): $note"
    }
}
Write-Host "Result: $($json.ok) ok, $($json.fail) fail" -ForegroundColor Green
