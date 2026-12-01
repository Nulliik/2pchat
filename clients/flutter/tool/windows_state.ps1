# Lists running twopchat_preview processes with their top-level windows:
# visibility, minimized state and screen rectangle. -StopAll ends them all.
param([switch]$StopAll)

Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class W {
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr p);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  public struct RECT { public int L, T, R, B; }
}
'@

$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$report = Join-Path $root ("logs\windows-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
$procs = Get-CimInstance Win32_Process -Filter "Name = 'twopchat_preview.exe'"
$lines = @("processes: $($procs.Count)")
foreach ($p in $procs) {
    $lines += "pid $($p.ProcessId) started $($p.CreationDate) cmd: $($p.CommandLine)"
    $target = [uint32]$p.ProcessId
    $script:found = @()
    [W]::EnumWindows({ param($h, $x)
        $owner = 0; [void][W]::GetWindowThreadProcessId($h, [ref]$owner)
        if ($owner -eq $target) { $script:found += $h }
        return $true }, [IntPtr]::Zero) | Out-Null
    foreach ($h in $script:found) {
        $t = New-Object Text.StringBuilder 256; [void][W]::GetWindowText($h, $t, 256)
        $c = New-Object Text.StringBuilder 256; [void][W]::GetClassName($h, $c, 256)
        $r = New-Object W+RECT; [void][W]::GetWindowRect($h, [ref]$r)
        $lines += ("  hwnd {0} class={1} title='{2}' visible={3} minimized={4} rect=({5},{6})-({7},{8})" -f `
            $h, $c, $t, [W]::IsWindowVisible($h), [W]::IsIconic($h), $r.L, $r.T, $r.R, $r.B)
    }
}
if ($StopAll) { $procs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; $lines += 'stopped all' }
$lines | Set-Content -Encoding utf8 $report
$lines | Write-Host
Write-Host "report: $report"
