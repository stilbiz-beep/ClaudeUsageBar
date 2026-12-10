#Requires -Version 5.1
<#
.SYNOPSIS
  Claude Usage Bar - a small meter on the Windows taskbar showing your Claude
  plan usage (5-hour session limit and weekly limit).

.DESCRIPTION
  Unofficial tool, not affiliated with or endorsed by Anthropic.

  Placement: drawn on top of the taskbar, docked beside the Windows 11 Widgets
  button (or beside the system tray when that button can't be found). Drag it
  anywhere to override; "Reset position" docks it again.

  Data sources, tried in this order (both use undocumented endpoints):
   1. Claude Code sign-in on this PC (%USERPROFILE%\.claude\.credentials.json)
      -> api.anthropic.com/api/oauth/usage. The widget never edits that file.
      When the sign-in is about to expire it runs Claude Code hidden
      ("claude auth status", then if still needed one tiny Haiku request) so
      Claude Code renews its own sign-in.
   2. The bundled Chrome extension (folder: chrome-extension), which POSTs
      usage from your signed-in browser to http://localhost:47321.

  Run:      double-click ClaudeUsageBar.vbs (no console window)
  Debug:    powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\ClaudeUsageBar.ps1
  Logs:     %APPDATA%\ClaudeUsageBar\last-run.log (this start) and debug.log (errors)
  Controls: drag to move, hover for details, double-click to refresh,
            right-click for the menu.

  Compatibility notes for maintainers:
   - Must run on Windows PowerShell 5.1 (the copy built into Windows). Avoid
     PowerShell 7-only syntax (?:, ??, &&, ||, ?.), classes and 'using'.
   - Keep this file plain ASCII. Windows PowerShell reads a UTF-8 file without a
     byte-order mark as ANSI, and some UTF-8 punctuation then turns into quote
     characters that break parsing.
   - The C# block is compiled by the .NET Framework compiler (C# 5). Only
     System, System.Drawing and System.Windows.Forms are referenced, so no
     System.Core types (HashSet, LINQ).
#>

# ======================================================================
# 0. Bootstrap: logging and a fatal-error handler that work before anything
#    else is loaded. Nothing above this point can fail.
# ======================================================================
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
$Version = '1.0.2'

$AppDir = Join-Path $env:APPDATA 'ClaudeUsageBar'
try { [void][IO.Directory]::CreateDirectory($AppDir) } catch { }
$RunLog   = Join-Path $AppDir 'last-run.log'
$DebugLog = Join-Path $AppDir 'debug.log'
$script:StartClock = [Diagnostics.Stopwatch]::StartNew()

# last-run.log: this start only (overwritten). debug.log: errors and notable events (appended).
function Write-RunLog([string]$msg) {
    try {
        $line = '{0,7:0.00}s  {1}{2}' -f $script:StartClock.Elapsed.TotalSeconds, $msg, [Environment]::NewLine
        [IO.File]::AppendAllText($RunLog, $line)
    } catch { }
}
function Write-DebugLog([string]$msg) {
    try {
        $line = '{0}  {1}{2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $msg, [Environment]::NewLine
        [IO.File]::AppendAllText($DebugLog, $line)
    } catch { }
}
function Format-ErrorRecord($err) {
    $t = ''
    try {
        $t = [string]$err
        if ($err.InvocationInfo -and $err.InvocationInfo.ScriptLineNumber) {
            $t += [Environment]::NewLine + ('At line {0}: {1}' -f $err.InvocationInfo.ScriptLineNumber, $err.InvocationInfo.Line.Trim())
        }
        if ($err.Exception -and $err.Exception.InnerException) {
            $t += [Environment]::NewLine + 'Inner: ' + $err.Exception.InnerException.Message
        }
    } catch { }
    return $t
}

# Shows the error in a message box (WinForms, or a plain Windows popup if WinForms
# itself can't load) and writes it to both logs. Never throws.
function Show-Fatal($err, [string]$where) {
    $text = Format-ErrorRecord $err
    Write-RunLog ("FATAL ($where): " + $text)
    Write-DebugLog ("FATAL ($where): " + $text)
    try { Write-DebugLog ('  Stack: ' + ($err.ScriptStackTrace -replace "`r?`n", ' | ')) } catch { }
    $msg = "Claude Usage Bar stopped while $where.`n`n$text`n`nDetails are in:`n$DebugLog"
    $shown = $false
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($msg, 'Claude Usage Bar - error', 'OK', 'Error')
        $shown = $true
    } catch { }
    if (-not $shown) {
        try { [void](New-Object -ComObject WScript.Shell).Popup($msg, 0, 'Claude Usage Bar - error', 16) } catch { }
    }
}

$script:Stage = 'starting'
trap {
    Show-Fatal $_ $script:Stage
    try { if ($script:Mutex) { $script:Mutex.ReleaseMutex() } } catch { }
    exit 1
}

try { [IO.File]::WriteAllText($RunLog, '') } catch { }
try {   # keep debug.log small
    if ((Test-Path $DebugLog) -and (Get-Item $DebugLog).Length -gt 256KB) {
        $keep = [IO.File]::ReadAllText($DebugLog)
        [IO.File]::WriteAllText($DebugLog, $keep.Substring($keep.Length - 64KB))
    }
} catch { }
Write-RunLog ("Claude Usage Bar $Version starting. PowerShell {0}, {1}, Windows build {2}, .NET CLR {3}" -f `
    $PSVersionTable.PSVersion, $PSVersionTable.PSEdition, [Environment]::OSVersion.Version.Build, [Environment]::Version)
Write-RunLog ("Script: $PSCommandPath  STA: " + ([Threading.Thread]::CurrentThread.ApartmentState -eq 'STA'))
Write-DebugLog "---- start $Version (PowerShell $($PSVersionTable.PSVersion))"

# ======================================================================
# 1. Assemblies, single instance, native helpers
# ======================================================================
$script:Stage = 'loading Windows Forms'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { Write-RunLog 'Could not enable TLS 1.2 explicitly (continuing).' }
Write-RunLog 'Windows Forms loaded.'

$script:Stage = 'checking for another running copy'
$script:Mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudeUsageBar_Mutex')
$gotMutex = $false
try { $gotMutex = $script:Mutex.WaitOne(0) } catch { $gotMutex = $true }   # AbandonedMutexException: a crashed copy left it; it is ours now
if (-not $gotMutex) {
    Write-RunLog 'Another copy is already running, so this one exits. (It hides while the Claude app is closed.)'
    $script:Mutex = $null
    exit 0
}

$script:Stage = 'compiling the native helpers'
if (-not ('CubNative' -as [type])) {
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text;
using System.Windows.Forms;
using System.Runtime.InteropServices;

public static class CubNative {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
    delegate void WinEventProc(IntPtr hook, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time);

    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool ReleaseCapture();
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint evMin, uint evMax, IntPtr mod, WinEventProc cb, uint pid, uint tid, uint flags);
    [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr hook);

    static int[] RectOf(IntPtr h) {
        RECT r;
        if (h == IntPtr.Zero || !GetWindowRect(h, out r)) return null;
        return new int[] { r.Left, r.Top, r.Right, r.Bottom };
    }

    public static IntPtr Taskbar() { return FindWindow("Shell_TrayWnd", null); }
    public static int[] TaskbarRect() { return RectOf(Taskbar()); }
    public static int[] TrayRect() {
        IntPtr tb = Taskbar();
        return tb == IntPtr.Zero ? null : RectOf(FindWindowEx(tb, IntPtr.Zero, "TrayNotifyWnd", null));
    }

    // Start a system drag of the window (as if its title bar were grabbed)
    public static void BeginDrag(IntPtr hwnd) {
        ReleaseCapture();
        SendMessage(hwnd, 0xA1, new IntPtr(2), IntPtr.Zero);   // WM_NCLBUTTONDOWN, HTCAPTION
    }

    // ---- keep the widget above the taskbar (the taskbar is topmost too and re-raises itself) ----
    static WinEventProc _cb; static IntPtr _hook; static IntPtr _target;
    public static void RaiseTop() {
        if (_target != IntPtr.Zero) SetWindowPos(_target, new IntPtr(-1), 0, 0, 0, 0, 0x0013);   // HWND_TOPMOST; NOSIZE|NOMOVE|NOACTIVATE
    }
    static void OnForeground(IntPtr hook, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time) {
        try { RaiseTop(); } catch { }
    }
    public static void KeepOnTop(IntPtr hwnd) {
        _target = hwnd;
        if (_hook != IntPtr.Zero) return;
        _cb = new WinEventProc(OnForeground);   // kept in a static field so it is never garbage-collected
        _hook = SetWinEventHook(3, 3, IntPtr.Zero, _cb, 0, 0, 0);   // EVENT_SYSTEM_FOREGROUND, out of context
    }
    public static void StopKeepOnTop() {
        if (_hook != IntPtr.Zero) { UnhookWinEvent(_hook); _hook = IntPtr.Zero; }
        _target = IntPtr.Zero;
    }

    // ---- is a full-screen app (video, game, slideshow) in front on the primary screen? ----
    public static bool ForegroundIsFullscreen() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero || h == _target) return false;
        StringBuilder sb = new StringBuilder(64);
        GetClassName(h, sb, 64);
        string c = sb.ToString();
        if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd") return false;   // desktop / taskbar
        RECT r;
        if (!GetWindowRect(h, out r)) return false;
        Screen s = Screen.FromHandle(h);
        if (!s.Primary) return false;
        System.Drawing.Rectangle b = s.Bounds;
        return r.Left <= b.Left && r.Top <= b.Top && r.Right >= b.Right && r.Bottom >= b.Bottom;
    }

    // ---- does a process with this name own a visible, titled top-level window? ----
    // (Dictionary rather than HashSet: HashSet lives in System.Core, which is not referenced.)
    static Dictionary<uint, bool> _pids = new Dictionary<uint, bool>();
    static bool _found;
    static bool OnWindow(IntPtr hwnd, IntPtr l) {
        if (IsWindowVisible(hwnd) && GetWindowTextLength(hwnd) > 0) {
            uint pid;
            GetWindowThreadProcessId(hwnd, out pid);
            if (_pids.ContainsKey(pid)) { _found = true; return false; }
        }
        return true;
    }
    static EnumProc _enumCb = new EnumProc(OnWindow);
    public static bool AppWindowOpen(string processName) {
        Process[] procs = Process.GetProcessesByName(processName);
        if (procs.Length == 0) return false;
        _pids.Clear();
        foreach (Process p in procs) { _pids[(uint)p.Id] = true; p.Dispose(); }
        _found = false;
        EnumWindows(_enumCb, IntPtr.Zero);
        return _found;
    }
}

// Borderless window that shows without taking focus and stays out of Alt+Tab
public class CubForm : Form {
    public CubForm() { this.DoubleBuffered = true; }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get { CreateParams cp = base.CreateParams; cp.ExStyle |= 0x80 | 0x8; return cp; }   // TOOLWINDOW | TOPMOST
    }
}
'@
}
Write-RunLog 'Native helpers compiled.'

[void][CubNative]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()
# Errors in event handlers are caught below; this stops any that slip through from closing the app
try { [System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException) } catch { }

# UI Automation is only used to locate the Widgets button; the widget works without it
$script:HasUia = $true
try { Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes; Add-Type -AssemblyName WindowsBase }
catch { $script:HasUia = $false; Write-RunLog 'UI Automation not available; using the default dock spot.' }

# Runs an event handler body; a failure is logged (at most once a minute per handler) instead of crashing
$script:ErrSeen = @{}
function Invoke-Safe([string]$name, [scriptblock]$body) {
    try { & $body }
    catch {
        $now = Get-Date
        if (-not $script:ErrSeen.ContainsKey($name) -or ($now - $script:ErrSeen[$name]).TotalSeconds -ge 60) {
            $script:ErrSeen[$name] = $now
            Write-DebugLog ("Error in ${name}: " + (Format-ErrorRecord $_))
        }
    }
}

# ======================================================================
# 2. Paths, constants, config
# ======================================================================
$script:Stage = 'reading settings'
$CfgFile    = Join-Path $AppDir 'config.json'
$CredFile   = Join-Path $env:USERPROFILE '.claude\.credentials.json'
$StartupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Claude Usage Bar.lnk'
$ExtDir     = Join-Path $PSScriptRoot 'chrome-extension'
$UsagePage  = 'https://claude.ai/settings/usage'
$UsageApi   = 'https://api.anthropic.com/api/oauth/usage'
$Port       = 47321
$PushFreshSec     = 180   # Chrome-extension data younger than this counts as live
$RenewCooldownMin = 15

# sign-in keys from pre-1.0 builds are no longer used; don't leave one lying around
Remove-Item (Join-Path $AppDir 'session.dat') -ErrorAction SilentlyContinue

$Cfg = @{ Dock = $true; X = $null; Y = $null; RefreshSec = 120; FollowApp = $true
          AutoRenew = $true; ShowReset = $true; HideOnFullscreen = $true }
if (Test-Path $CfgFile) {
    try {
        $saved = [IO.File]::ReadAllText($CfgFile) | ConvertFrom-Json
        foreach ($k in @($Cfg.Keys)) {
            if ($null -ne $saved.PSObject.Properties[$k]) { $Cfg[$k] = $saved.$k }
        }
    } catch { Write-RunLog 'config.json unreadable; using defaults.' }
}
function Save-Cfg {
    try { [IO.File]::WriteAllText($CfgFile, ($Cfg | ConvertTo-Json)) } catch { Write-DebugLog "Could not save settings: $_" }
}

$State = @{ Five = $null; Week = $null; Extra = @(); Error = 'Loading...'; Updated = $null; Source = $null; LastPush = $null }
$script:LastRefresh = [datetime]::MinValue
$script:LastPaint   = [datetime]::MinValue
$script:LastScan    = [datetime]::MinValue
$script:WidgetsRect = $null
$script:ListenerError = $null

# ======================================================================
# 3. Data
# ======================================================================
function Convert-Limit($l) {
    if ($null -eq $l -or $null -eq $l.utilization) { return $null }
    $reset = $null
    if ($l.resets_at) {
        if ($l.resets_at -is [datetime]) { $reset = $l.resets_at.ToLocalTime() }
        else { try { $reset = ([DateTimeOffset]::Parse([string]$l.resets_at, [Globalization.CultureInfo]::InvariantCulture)).LocalDateTime } catch { } }
    }
    return [pscustomobject]@{ Pct = [double]$l.utilization; Reset = $reset }
}

function Set-Usage($u, [string]$source) {
    $State.Five = Convert-Limit $u.five_hour
    $State.Week = Convert-Limit $u.seven_day
    $extra = @()
    foreach ($n in 'seven_day_opus', 'seven_day_sonnet', 'seven_day_oauth_apps') {
        $lim = Convert-Limit $u.$n
        if ($lim) { $extra += [pscustomobject]@{ Name = $n; Limit = $lim } }
    }
    $State.Extra   = $extra
    $State.Error   = $null
    $State.Updated = Get-Date
    if ($State.Source -ne $source) { Write-DebugLog "Now showing data from: $source" }
    $State.Source  = $source
    Update-View
}

function Test-CodeFresh {
    return ($State.Source -eq 'Claude Code sign-in' -and $State.Updated -and ((Get-Date) - $State.Updated).TotalSeconds -lt 300)
}
function Test-PushFresh {
    return ($State.Source -eq 'Chrome extension' -and $State.LastPush -and ((Get-Date) - $State.LastPush).TotalSeconds -lt $PushFreshSec)
}

# Source 1 has nothing to show: keep live extension data if there is any, otherwise say why
function Set-SourceError([string]$note) {
    if (Test-PushFresh) { return }
    if ($note) { $msg = $note }
    elseif ($script:ListenerError) { $msg = $script:ListenerError }
    else { $msg = 'No data source - right-click > Data sources' }
    if ($State.Error -ne $msg) { Write-DebugLog "Status: $msg" }
    $State.Error = $msg
    Update-View
}

# ---------- source 1: Claude Code sign-in ----------
# The request runs in the background (a .NET Task that is polled by a timer), so a slow
# network never freezes the bar. No PowerShell code runs on a background thread.
$script:UsageTask    = $null
$script:UsageReq     = $null
$script:UsageStarted = $null

function Get-CodeToken {
    if (-not (Test-Path $CredFile)) { return $null }
    try {
        $o = ([IO.File]::ReadAllText($CredFile) | ConvertFrom-Json).claudeAiOauth
        if (-not $o -or -not $o.accessToken) { return $null }
        $exp = $null
        if ($o.expiresAt) { $exp = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$o.expiresAt).LocalDateTime }
        return [pscustomobject]@{ Token = [string]$o.accessToken; Expires = $exp }
    } catch { return $null }
}

function Update-Usage {
    $script:LastRefresh = Get-Date
    if ($script:UsageTask) { return }
    $t = Get-CodeToken
    if (-not $t) { Set-SourceError $null; return }
    $now = Get-Date
    if ($t.Expires -and $t.Expires -lt $now) {
        Start-Renewal
        if ($script:Renew.Proc) { $note = 'Renewing Claude Code sign-in...' }
        elseif ($script:Renew.Failed) { $note = "Auto-renew failed - run 'claude' once in a terminal" }
        else { $note = "Claude Code sign-in expired - run 'claude' once" }
        Set-SourceError $note
        return
    }
    if ($t.Expires -and $t.Expires -lt $now.AddMinutes(10)) { Start-Renewal }   # renew ahead of time

    $req = [System.Net.HttpWebRequest][System.Net.WebRequest]::Create($UsageApi)
    $req.Method    = 'GET'
    $req.Accept    = 'application/json'
    $req.UserAgent = "ClaudeUsageBar/$Version"
    $req.Headers.Add('Authorization', 'Bearer ' + $t.Token)
    $req.Headers.Add('anthropic-beta', 'oauth-2025-04-20')
    $script:UsageReq     = $req
    $script:UsageStarted = Get-Date
    $script:UsageTask    = $req.GetResponseAsync()
}

function Receive-Usage {
    $task = $script:UsageTask
    if (-not $task) { return }
    if (-not $task.IsCompleted) {
        $age = ((Get-Date) - $script:UsageStarted).TotalSeconds
        if ($age -gt 15 -and $script:UsageReq) { try { $script:UsageReq.Abort() } catch { }; $script:UsageReq = $null }
        if ($age -gt 45) { $script:UsageTask = $null; Set-SourceError "Can't reach api.anthropic.com - retrying" }
        return
    }
    $script:UsageTask = $null
    $script:UsageReq  = $null
    $resp = $null; $code = 0
    if ($task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
        $resp = $task.Result
    } elseif ($task.Exception) {
        $ex = $task.Exception.GetBaseException()
        if ($ex -is [System.Net.WebException] -and $ex.Response) { $resp = $ex.Response }
        else { Write-DebugLog ('Usage request failed: ' + $ex.Message) }
    }
    if (-not $resp) { Set-SourceError "Can't reach api.anthropic.com - retrying"; return }
    try {
        $code = [int]$resp.StatusCode
        if ($code -ge 200 -and $code -lt 300) {
            $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
            try { $body = $sr.ReadToEnd() } finally { $sr.Dispose() }
            Set-Usage ($body | ConvertFrom-Json) 'Claude Code sign-in'
        } elseif ($code -eq 401) {
            Start-Renewal
            if ($script:Renew.Proc) { Set-SourceError 'Renewing Claude Code sign-in...' }
            else { Set-SourceError "Claude Code sign-in rejected - run 'claude' once" }
        } elseif ($code -eq 404) {
            Set-SourceError 'Usage endpoint not found - it may have changed'
        } elseif ($code -eq 429) {
            Set-SourceError 'Rate limited - retrying later'
        } else {
            Set-SourceError "Usage request failed ($code) - retrying"
        }
    } catch {
        Write-DebugLog ('Unexpected usage response: ' + (Format-ErrorRecord $_))
        Set-SourceError 'Unexpected usage response - retrying'
    } finally { try { $resp.Close() } catch { } }
}

# ---------- automatic renewal: Claude Code refreshes its own sign-in ----------
$script:Renew = @{ Proc = $null; Stage = $null; Started = $null; LastTry = $null; Failed = $false; LastOk = $null }

function Get-ClaudeExe {
    foreach ($name in 'claude.exe', 'claude.cmd') {
        $c = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) { return $c.Source }
    }
    $p = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
    if (Test-Path $p) { return $p }
    return $null
}

function Start-RenewStage([string]$stage) {
    $exe = Get-ClaudeExe
    if (-not $exe) { $script:Renew.Failed = $true; Write-DebugLog 'Auto-renew: claude.exe not found'; return }
    $psi = New-Object System.Diagnostics.ProcessStartInfo($exe)
    # 'status' makes no model request; 'ping' sends one tiny Haiku prompt (a sliver of plan usage)
    if ($stage -eq 'status') { $psi.Arguments = 'auth status' }
    else { $psi.Arguments = '-p "Reply with OK" --model haiku --max-turns 1 --no-session-persistence' }
    $psi.UseShellExecute  = $false
    $psi.CreateNoWindow   = $true
    # Give Claude Code its own pipes: empty input (so -p never waits for typing) and output
    # that is read when it exits, so nothing leaks into the bar's own console or logs.
    $psi.RedirectStandardInput  = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.WorkingDirectory = $AppDir
    try {
        $script:Renew.Proc    = [System.Diagnostics.Process]::Start($psi)
        $script:Renew.Stage   = $stage
        $script:Renew.Started = Get-Date
        try { $script:Renew.Proc.StandardInput.Close() } catch { }
        Write-DebugLog "Auto-renew: started stage '$stage'"
    } catch {
        $script:Renew.Proc = $null; $script:Renew.Failed = $true
        Write-DebugLog ("Auto-renew: could not start claude: " + $_.Exception.Message)
    }
}

function Start-Renewal([switch]$Force) {
    if (-not $Cfg.AutoRenew -and -not $Force) { return }
    if ($script:Renew.Proc) { return }
    if (-not $Force -and $script:Renew.LastTry -and ((Get-Date) - $script:Renew.LastTry).TotalMinutes -lt $RenewCooldownMin) { return }
    $script:Renew.LastTry = Get-Date
    Start-RenewStage 'status'
}

function Receive-Renewal {
    $r = $script:Renew
    if (-not $r.Proc) { return }
    if (-not $r.Proc.HasExited) {
        if (((Get-Date) - $r.Started).TotalSeconds -lt 90) { return }
        try { $r.Proc.Kill() } catch { }
        Write-DebugLog "Auto-renew: stage '$($r.Stage)' timed out"
    } else {
        # exit code only: Claude Code's own output can include the account name
        try { Write-DebugLog ("Auto-renew: stage '{0}' exited with code {1}" -f $r.Stage, $r.Proc.ExitCode) } catch { }
    }
    try { $r.Proc.Dispose() } catch { }
    $r.Proc = $null
    $t = Get-CodeToken
    if ($t -and (-not $t.Expires -or $t.Expires -gt (Get-Date).AddMinutes(5))) {
        $r.Failed = $false; $r.LastOk = Get-Date
        Write-DebugLog 'Auto-renew: sign-in renewed'
        Update-Usage
    } elseif ($r.Stage -eq 'status') {
        Start-RenewStage 'ping'
    } else {
        $r.Failed = $true
        Write-DebugLog 'Auto-renew: failed'
        Update-Usage
    }
}

# ---------- source 2: Chrome extension pushes to localhost ----------
$script:Listener = $null
$script:CtxTask  = $null

function Start-Listener {
    try {
        $l = New-Object System.Net.HttpListener
        $l.Prefixes.Add("http://localhost:$Port/")
        $l.Start()
        $script:Listener = $l
        $script:CtxTask  = $l.GetContextAsync()
    } catch {
        $script:Listener = $null
        $script:ListenerError = "Port $Port in use - Chrome extension source off"
        Write-RunLog ("Chrome extension listener not started: " + $_.Exception.Message)
    }
}

function Read-Push($ctx) {
    $req = $ctx.Request; $res = $ctx.Response
    try {
        # Only the extension sends this header; a web page can't without a CORS preflight, which gets a 404 here
        if ($req.HttpMethod -eq 'POST' -and $req.Url.AbsolutePath -eq '/usage' -and $req.Headers['X-Claude-Usage-Bar'] -eq '1') {
            $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            try { $p = $sr.ReadToEnd() | ConvertFrom-Json } finally { $sr.Dispose() }
            $State.LastPush = Get-Date
            if (-not (Test-CodeFresh)) {
                if ($p.ok -and $p.usage) { Set-Usage $p.usage 'Chrome extension' }
                else {
                    if ($p.status -eq 401 -or $p.status -eq 403) { $State.Error = 'Sign in to claude.ai in Chrome' }
                    elseif ($p.status -eq 404) { $State.Error = 'Usage endpoint not found - it may have changed' }
                    else { $State.Error = 'Chrome extension: claude.ai unreachable' }
                    Update-View
                }
            }
            $res.StatusCode = 200
        } else {
            $res.StatusCode = 404
        }
    } catch { try { $res.StatusCode = 400 } catch { } }
    finally { try { $res.Close() } catch { } }
}

function Receive-Push {
    if (-not $script:Listener) { return }
    while ($script:CtxTask -and $script:CtxTask.IsCompleted) {
        $done = $script:CtxTask
        $ctx = $null
        if ($done.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $ctx = $done.Result }
        try { $script:CtxTask = $script:Listener.GetContextAsync() } catch { $script:CtxTask = $null }
        if ($ctx) { Read-Push $ctx }
    }
}

# ======================================================================
# 4. Formatting and drawing
# ======================================================================
function Format-Reset($dt) {
    if (-not $dt) { return '' }
    $span = $dt - (Get-Date)
    if ($span.TotalSeconds -le 0) { return 'now' }
    if ($span.TotalHours -lt 1)  { return ('{0}m' -f [math]::Max(1, $span.Minutes)) }
    if ($span.TotalHours -lt 24) { return ('{0}h {1:00}m' -f [int][math]::Floor($span.TotalHours), $span.Minutes) }
    return $dt.ToString('ddd h tt')
}

function Format-Line([string]$name, $lim) {
    if (-not $lim) { return "${name}: n/a" }
    $r = ''
    if ($lim.Reset) { $r = ' - resets ' + $lim.Reset.ToString('ddd h:mm tt') }
    return ('{0}: {1:0}% used{2}' -f $name, $lim.Pct, $r)
}

function Update-View {
    $lines = @()
    if ($State.Error) { $lines += $State.Error }
    $lines += Format-Line 'Session (5-hour)' $State.Five
    $lines += Format-Line 'Weekly (all models)' $State.Week
    foreach ($x in $State.Extra) {
        switch ($x.Name) {
            'seven_day_opus'   { $nice = 'Weekly (Opus)' }
            'seven_day_sonnet' { $nice = 'Weekly (Sonnet)' }
            default            { $nice = 'Weekly (Claude Code/apps)' }
        }
        $lines += Format-Line $nice $x.Limit
    }
    if ($State.Updated) { $lines += ('Updated {0} via {1}' -f $State.Updated.ToString('h:mm tt'), $State.Source) }
    $tip.SetToolTip($form, ($lines -join "`n"))
    if ($form.Visible) { $form.Invalidate() }
    $script:LastPaint = Get-Date
}

$script:Stage = 'creating the window'
$C = @{
    Bg     = [Drawing.Color]::FromArgb(32, 32, 30)
    Border = [Drawing.Color]::FromArgb(70, 68, 64)
    Text   = [Drawing.Color]::FromArgb(236, 234, 228)
    Dim    = [Drawing.Color]::FromArgb(160, 156, 148)
    Track  = [Drawing.Color]::FromArgb(62, 60, 56)
    Ok     = [Drawing.Color]::FromArgb(217, 119, 87)
    Warn   = [Drawing.Color]::FromArgb(232, 170, 60)
    Hot    = [Drawing.Color]::FromArgb(229, 83, 75)
}
# GDI objects are created once and reused on every repaint
$B = @{}
foreach ($k in 'Text', 'Dim', 'Track', 'Ok', 'Warn', 'Hot') { $B[$k] = New-Object Drawing.SolidBrush($C[$k]) }
$B.OnFill  = New-Object Drawing.SolidBrush($C.Bg)
$PenBorder = $null   # created in Update-Layout (width depends on DPI)
$FontText  = New-Object Drawing.Font('Segoe UI', [float]8)
$FontBar   = New-Object Drawing.Font('Segoe UI Semibold', [float]7.5)
$SfLeft    = New-Object Drawing.StringFormat
$SfLeft.LineAlignment = [Drawing.StringAlignment]::Center
$SfLeft.FormatFlags   = [Drawing.StringFormatFlags]::NoWrap
$SfCenter  = New-Object Drawing.StringFormat
$SfCenter.Alignment     = [Drawing.StringAlignment]::Center
$SfCenter.LineAlignment = [Drawing.StringAlignment]::Center
$SfCenter.FormatFlags   = [Drawing.StringFormatFlags]::NoWrap
$SfWrap    = New-Object Drawing.StringFormat
$SfWrap.LineAlignment = [Drawing.StringAlignment]::Center
$SfWrap.Trimming      = [Drawing.StringTrimming]::EllipsisWord
$L = @{}   # layout metrics in pixels, filled by Update-Layout

function New-RoundPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = [float][math]::Max(1, [math]::Min($r * 2, [math]::Min($w, $h)))
    $p.AddArc($x, $y, $d, $d, [float]180, [float]90)
    $p.AddArc([float]($x + $w - $d), $y, $d, $d, [float]270, [float]90)
    $p.AddArc([float]($x + $w - $d), [float]($y + $h - $d), $d, $d, [float]0, [float]90)
    $p.AddArc($x, [float]($y + $h - $d), $d, $d, [float]90, [float]90)
    $p.CloseFigure()
    return ,$p
}

function Get-PctBrush([double]$p) {
    if ($p -ge 85) { return $B.Hot }
    if ($p -ge 60) { return $B.Warn }
    return $B.Ok
}

# One row: label, then a progress bar with the percentage inside it, then the reset countdown
function Write-BarRow($g, [int]$row, [string]$label, $lim) {
    $y  = [float]($L.Top + $row * $L.RowH)
    $bx = [float]($L.PadX + $L.LabelW)
    $by = [float]($y + ($L.RowH - $L.BarH) / 2)
    $bw = [float]$L.BarW; $bh = [float]$L.BarH; $rad = [float]($bh * 0.35)

    $g.DrawString($label, $FontText, $B.Dim, (New-Object Drawing.RectangleF([float]$L.PadX, $y, [float]$L.LabelW, [float]$L.RowH)), $SfLeft)

    $barRect = New-Object Drawing.RectangleF($bx, $by, $bw, $bh)
    $track = New-RoundPath $bx $by $bw $bh $rad
    $g.FillPath($B.Track, $track)
    $track.Dispose()

    if (-not $lim) { $g.DrawString('-', $FontBar, $B.Dim, $barRect, $SfCenter); return }

    $p   = [math]::Max(0, [math]::Min(100, $lim.Pct))
    $txt = '{0:0}%' -f $lim.Pct
    $fw  = [float]0
    if ($p -gt 0) {
        $fw = [float][math]::Min($bw, [math]::Max($rad * 2, $bw * $p / 100))
        $fill = New-RoundPath $bx $by $fw $bh $rad
        $g.FillPath((Get-PctBrush $p), $fill)
        $fill.Dispose()
        # dark text where it sits on the colored fill...
        $st = $g.Save()
        $g.SetClip((New-Object Drawing.RectangleF($bx, $by, $fw, $bh)))
        $g.DrawString($txt, $FontBar, $B.OnFill, $barRect, $SfCenter)
        $g.Restore($st)
    }
    # ...light text over the rest of the track
    if ($fw -lt $bw) {
        $st = $g.Save()
        $g.SetClip((New-Object Drawing.RectangleF([float]($bx + $fw), $by, [float]($bw - $fw), $bh)))
        $g.DrawString($txt, $FontBar, $B.Text, $barRect, $SfCenter)
        $g.Restore($st)
    }

    if ($L.ResetW -gt 0) {
        $rr = New-Object Drawing.RectangleF([float]($bx + $bw + $L.Gap), $y, [float]$L.ResetW, [float]$L.RowH)
        $g.DrawString((Format-Reset $lim.Reset), $FontText, $B.Dim, $rr, $SfLeft)
    }
}

# ---------- window ----------
$form = New-Object CubForm
$form.Text = 'Claude Usage Bar'
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.ShowInTaskbar = $false
$form.TopMost = $true
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.BackColor = $C.Bg
$form.Location = New-Object Drawing.Point(-32000, -32000)   # off-screen until docked

$gTmp = $form.CreateGraphics(); $scale = $gTmp.DpiX / 96.0; $gTmp.Dispose()
Write-RunLog ("Display scale: {0:0.##}x" -f $scale)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.InitialDelay = 300; $tip.AutoPopDelay = 20000; $tip.ShowAlways = $true

function Get-CornerRadius { return [float][math]::Max(2, $form.Height * 0.20) }   # 20% of the height

function Update-Layout {
    $h = 40 * $scale
    $tb = [CubNative]::TaskbarRect()
    if ($null -ne $tb -and ($tb[3] - $tb[1]) -gt 0 -and ($tb[3] - $tb[1]) -lt ($tb[2] - $tb[0])) {
        $h = [math]::Min($h, ($tb[3] - $tb[1]) - 6 * $scale)   # fit inside the taskbar
    }
    $h = [math]::Max(28 * $scale, $h)
    $resetW = 0
    if ($Cfg.ShowReset) {
        $g = $form.CreateGraphics()
        try {
            $resetW = [math]::Max($g.MeasureString('23h 59m', $FontText).Width, $g.MeasureString('Wed 12 PM', $FontText).Width) + 2 * $scale
        } finally { $g.Dispose() }
    }
    $L.PadX = 8 * $scale; $L.LabelW = 20 * $scale; $L.BarW = 74 * $scale; $L.Gap = 6 * $scale   # bar 20% narrower in 1.0.2 (was 92)
    $L.ResetW = $resetW
    $L.Top  = 4 * $scale
    $L.RowH = ($h - 2 * $L.Top) / 2
    $L.BarH = [math]::Max(9 * $scale, $L.RowH - 3 * $scale)
    $w = $L.PadX + $L.LabelW + $L.BarW + $L.PadX
    if ($resetW -gt 0) { $w += $L.Gap + $resetW - 2 * $scale }
    $form.ClientSize = New-Object Drawing.Size([int][math]::Ceiling($w), [int][math]::Round($h))
    $path = New-RoundPath 0 0 $form.Width $form.Height (Get-CornerRadius)
    $old = $form.Region
    $form.Region = New-Object Drawing.Region($path)
    $path.Dispose()
    if ($old) { $old.Dispose() }
    if ($script:PenBorder) { $script:PenBorder.Dispose() }
    $script:PenBorder = New-Object Drawing.Pen($C.Border, [float][math]::Max(1, $scale))
}

$form.Add_Paint({
    param($s, $e)
    Invoke-Safe 'paint' {
        $g = $e.Graphics
        $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::ClearTypeGridFit
        $W = $form.ClientSize.Width; $H = $form.ClientSize.Height

        $bp = New-RoundPath 0 0 ($W - 1) ($H - 1) (Get-CornerRadius)
        $g.DrawPath($script:PenBorder, $bp); $bp.Dispose()

        if ($State.Error -and -not $State.Five) {
            $rect = New-Object Drawing.RectangleF([float]$L.PadX, [float]$L.Top, [float]($W - 2 * $L.PadX), [float]($H - 2 * $L.Top))
            $g.DrawString($State.Error, $FontText, $B.Warn, $rect, $SfWrap)
            return
        }
        Write-BarRow $g 0 '5h' $State.Five
        Write-BarRow $g 1 'Wk' $State.Week
        if ($State.Error) {   # showing older numbers: small amber dot, details in the tooltip
            $g.FillEllipse($B.Warn, [float]($W - 8 * $scale), [float](3 * $scale), [float](4 * $scale), [float](4 * $scale))
        }
    }
})

# ======================================================================
# 5. Docking on the taskbar
# ======================================================================
function Test-TaskbarCentered {
    try {
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name TaskbarAl -ErrorAction Stop).TaskbarAl
        return ($v -ne 0)
    } catch {
        return ([Environment]::OSVersion.Version.Build -ge 22000)   # Windows 11 default is centered
    }
}

# Find the Windows 11 Widgets (weather) button through UI Automation
function Update-WidgetsRect {
    $script:LastScan = Get-Date
    $before = $script:WidgetsRect
    $script:WidgetsRect = $null
    if (-not $script:HasUia) { return }
    try {
        $h = [CubNative]::Taskbar()
        if ($h -eq [IntPtr]::Zero) { return }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($h)
        $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'WidgetsButton')
        $el = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if ($el) {
            $r = $el.Current.BoundingRectangle
            if (-not $r.IsEmpty -and $r.Width -gt 0) {
                $script:WidgetsRect = @([int]$r.Left, [int]$r.Top, [int]$r.Right, [int]$r.Bottom)
            }
        }
    } catch { Write-DebugLog ('Widgets button lookup failed: ' + $_.Exception.Message) }
    $a = if ($before) { $before -join ',' } else { 'none' }
    $b = if ($script:WidgetsRect) { $script:WidgetsRect -join ',' } else { 'none' }
    if ($a -ne $b) { Write-DebugLog "Widgets button: $b" }
}

function Get-DockPoint {
    $W = $form.Width; $H = $form.Height
    $gap = [int](8 * $scale)
    $tb = [CubNative]::TaskbarRect()
    if ($null -eq $tb -or ($tb[3] - $tb[1]) -ge ($tb[2] - $tb[0])) {
        # no (horizontal) taskbar found: sit in the corner just above it
        $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        return New-Object Drawing.Point(($wa.Right - $W - $gap), ($wa.Bottom - $H - $gap))
    }
    $tbW = $tb[2] - $tb[0]; $tbH = $tb[3] - $tb[1]
    $y = $tb[1] + [int](($tbH - $H) / 2)
    $wr = $script:WidgetsRect
    if ($null -ne $wr) {
        # beside the Widgets button, on its inner side
        if ((($wr[0] + $wr[2]) / 2) -lt ($tb[0] + $tbW / 2)) { $x = $wr[2] + $gap } else { $x = $wr[0] - $W - $gap }
    } elseif (Test-TaskbarCentered) {
        $x = $tb[0] + [int](150 * $scale)   # where the Widgets button normally ends
    } else {
        $tr = [CubNative]::TrayRect()
        if ($null -ne $tr) { $x = $tr[0] - $W - $gap } else { $x = $tb[2] - $W - [int](300 * $scale) }
    }
    return New-Object Drawing.Point([int]$x, [int]$y)
}

function Update-Dock {
    if ($Cfg.Dock) { $pt = Get-DockPoint }
    else {
        $pt = New-Object Drawing.Point([int]$Cfg.X, [int]$Cfg.Y)
        $onScreen = @([System.Windows.Forms.Screen]::AllScreens | Where-Object { $_.Bounds.Contains($pt) })
        if ($onScreen.Count -eq 0) { $Cfg.Dock = $true; Save-Cfg; $pt = Get-DockPoint }
    }
    if ($form.Location -ne $pt) {
        $form.Location = $pt
        Write-DebugLog ("Placed at {0},{1} size {2}x{3} (taskbar {4})" -f $pt.X, $pt.Y, $form.Width, $form.Height, ((@([CubNative]::TaskbarRect()) -join ',')))
    }
}

function Reset-Position {
    $Cfg.Dock = $true; $Cfg.X = $null; $Cfg.Y = $null; Save-Cfg
    Update-WidgetsRect
    Update-Dock
}

# drag to move (a real move switches from docked to a custom position); double-click refreshes
$form.Add_MouseDown({
    param($s, $e)
    Invoke-Safe 'mouse' {
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        if ($e.Clicks -ge 2) { Update-Usage; return }
        $before = $form.Location
        [CubNative]::BeginDrag($form.Handle)   # returns when the mouse button is released
        if ($form.Location -ne $before) {
            $Cfg.Dock = $false; $Cfg.X = $form.Left; $Cfg.Y = $form.Top; Save-Cfg
        }
    }
})

# ======================================================================
# 6. Visibility
# ======================================================================
$script:WhyHidden = $null
function Update-Visibility {
    $why = $null
    if ($Cfg.FollowApp -and -not [CubNative]::AppWindowOpen('claude')) { $why = 'the Claude app is not open' }
    elseif ($Cfg.HideOnFullscreen -and [CubNative]::ForegroundIsFullscreen()) { $why = 'a full-screen app is in front' }
    if ($why -ne $script:WhyHidden) {
        $script:WhyHidden = $why
        if ($why) { Write-DebugLog "Hidden: $why" } else { Write-DebugLog 'Shown' }
    }
    if (-not $why -and -not $form.Visible) {
        Update-Dock
        $form.Show()
        [CubNative]::KeepOnTop($form.Handle)
        [CubNative]::RaiseTop()
        if (((Get-Date) - $script:LastRefresh).TotalSeconds -gt 30) { Update-Usage }
    } elseif ($why -and $form.Visible) {
        $form.Hide()
    }
}

# ======================================================================
# 7. Menu
# ======================================================================
$script:Stage = 'building the menu'
function Open-Url([string]$url) {
    $chrome = @(
        (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
        (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe')
    )
    if (${env:ProgramFiles(x86)}) { $chrome += Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe' }
    $exe = $chrome | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($exe) { Start-Process -FilePath $exe -ArgumentList $url } else { Start-Process $url }
}

function Show-Message([string]$text, [string]$title) {
    [void][System.Windows.Forms.MessageBox]::Show($text, "Claude Usage Bar - $title")
}

function Show-ExtensionSetup {
    if (-not (Test-Path $ExtDir)) {
        Show-Message "The chrome-extension folder isn't next to the script:`n$ExtDir`n`nCopy it there from the release download." 'Chrome extension'
        return
    }
    [System.Windows.Forms.Clipboard]::SetText($ExtDir)
    $msg = "Install the Chrome extension (one time):`n`n" +
           "1. In Chrome, open chrome://extensions (opening now).`n" +
           "2. Turn on 'Developer mode' (top-right).`n" +
           "3. Click 'Load unpacked' and pick this folder (path copied to clipboard):`n   $ExtDir`n" +
           "4. Make sure you're signed in to claude.ai in Chrome."
    try { Open-Url 'chrome://extensions' } catch { }
    Show-Message $msg 'Chrome extension'
}

function Show-SourceStatus {
    $t = Get-CodeToken
    if (-not $t) { $code = "Not found ($CredFile).`n   Install Claude Code and run 'claude' once to sign in." }
    elseif ($t.Expires -and $t.Expires -lt (Get-Date)) { $code = 'Found, but expired.' }
    else { $code = 'Found and current.' }
    if ($t -and $t.Expires) { $code += "`n   Sign-in valid until " + $t.Expires.ToString('ddd h:mm tt') + '.' }

    if (-not $Cfg.AutoRenew) { $ren = 'Off.' }
    elseif ($script:Renew.Proc) { $ren = 'Renewing now...' }
    elseif ($script:Renew.Failed) { $ren = "Last attempt failed - run 'claude' once in a terminal." }
    elseif ($script:Renew.LastOk) { $ren = 'On. Last renewed ' + $script:Renew.LastOk.ToString('ddd h:mm tt') + '.' }
    else { $ren = 'On. Not needed yet.' }

    if ($script:ListenerError) { $ext = $script:ListenerError }
    elseif ($State.LastPush) { $ext = 'Last update ' + $State.LastPush.ToString('h:mm tt') + '.' }
    else { $ext = 'No updates received.' }

    if (-not $Cfg.Dock) { $dock = 'Custom position (dragged).' }
    elseif ($null -ne $script:WidgetsRect) { $dock = 'Docked beside the Widgets button.' }
    else { $dock = 'Docked at the default spot (Widgets button not found).' }

    $src = 'nothing yet'
    if ($State.Source) { $src = $State.Source }
    $msg = "1. Claude Code sign-in:`n   $code`n   Auto-renew: $ren`n`n" +
           "2. Chrome extension:`n   $ext`n`n" +
           "Currently showing: $src`n" +
           "Position: $dock`n`nLogs: $AppDir`nClaude Usage Bar $Version"
    Show-Message $msg 'status'
}

function Set-Startup([bool]$on) {
    if ($on) {
        $ws  = New-Object -ComObject WScript.Shell
        $lnk = $ws.CreateShortcut($StartupLnk)
        $lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
        $lnk.Arguments  = '"' + (Join-Path $PSScriptRoot 'ClaudeUsageBar.vbs') + '"'
        $lnk.WorkingDirectory = $PSScriptRoot
        $lnk.Description = 'Claude Usage Bar'
        $lnk.Save()
    } else {
        Remove-Item $StartupLnk -ErrorAction SilentlyContinue
    }
}

# Menu items: each click handler runs through Invoke-Safe so a failure can't close the bar
function Add-MenuItem($items, [string]$text, [scriptblock]$action) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($text)
    $mi.Tag = $action
    $mi.Add_Click({ param($s, $e) Invoke-Safe ('menu: ' + $s.Text) $s.Tag })
    [void]$items.Add($mi)
    return $mi
}

# A checkable menu item bound to a boolean config key
function Add-Toggle($items, [string]$text, [string]$key, [scriptblock]$after) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($text)
    $mi.Checked = [bool]$Cfg[$key]
    $mi.Tag = @{ Key = $key; After = $after }
    $mi.Add_Click({
        param($s, $e)
        Invoke-Safe ('menu: ' + $s.Text) {
            $k = $s.Tag.Key
            $Cfg[$k] = -not [bool]$Cfg[$k]
            $s.Checked = [bool]$Cfg[$k]
            Save-Cfg
            if ($s.Tag.After) { & $s.Tag.After }
        }
    })
    [void]$items.Add($mi)
}

$menu = New-Object System.Windows.Forms.ContextMenuStrip
[void](Add-MenuItem $menu.Items 'Refresh now' { Update-Usage })
[void](Add-MenuItem $menu.Items 'Open usage page' { Open-Url $UsagePage })
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

$miSources = New-Object System.Windows.Forms.ToolStripMenuItem('Data sources')
[void](Add-MenuItem $miSources.DropDownItems 'Check status...' { Show-SourceStatus })
[void](Add-MenuItem $miSources.DropDownItems 'Set up Chrome extension...' { Show-ExtensionSetup })
[void]$miSources.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void](Add-MenuItem $miSources.DropDownItems 'Renew Claude Code sign-in now' { $script:Renew.Failed = $false; Start-Renewal -Force; Update-Usage })
Add-Toggle $miSources.DropDownItems 'Auto-renew Claude Code sign-in' 'AutoRenew' $null
[void](Add-MenuItem $miSources.DropDownItems 'Open log folder' { Start-Process explorer.exe -ArgumentList ('"' + $AppDir + '"') })
[void]$menu.Items.Add($miSources)

$miRefresh = New-Object System.Windows.Forms.ToolStripMenuItem('Refresh every')
foreach ($sec in 60, 120, 300, 600) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem(('{0} min' -f ($sec / 60)))
    $item.Tag = $sec
    $item.Checked = ([int]$Cfg.RefreshSec -eq $sec)
    $item.Add_Click({
        param($s, $e)
        Invoke-Safe 'menu: refresh interval' {
            $Cfg.RefreshSec = [int]$s.Tag; Save-Cfg
            foreach ($i in $s.OwnerItem.DropDownItems) { $i.Checked = ($i.Tag -eq $s.Tag) }
        }
    })
    [void]$miRefresh.DropDownItems.Add($item)
}
[void]$menu.Items.Add($miRefresh)

Add-Toggle $menu.Items 'Show reset times' 'ShowReset' { Update-Layout; Update-Dock; $form.Invalidate() }
Add-Toggle $menu.Items 'Show only while Claude app is open' 'FollowApp' { Update-Visibility }
Add-Toggle $menu.Items 'Hide behind full-screen apps' 'HideOnFullscreen' { Update-Visibility }

$miStartup = Add-MenuItem $menu.Items 'Start with Windows' { Set-Startup (-not $miStartup.Checked); $miStartup.Checked = (Test-Path $StartupLnk) }
$miStartup.Checked = (Test-Path $StartupLnk)
[void](Add-MenuItem $menu.Items 'Reset position' { Reset-Position })
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void](Add-MenuItem $menu.Items 'Exit' { Stop-App })
$form.ContextMenuStrip = $menu

# ======================================================================
# 8. Timers, start and stop
# ======================================================================
$script:Stage = 'starting the timers'
# fast: collect finished background work (HTTP reply, extension push, renewal process)
$ioTimer = New-Object System.Windows.Forms.Timer
$ioTimer.Interval = 500
$ioTimer.Add_Tick({
    Invoke-Safe 'usage reply' { Receive-Usage }
    Invoke-Safe 'extension push' { Receive-Push }
    Invoke-Safe 'renewal' { Receive-Renewal }
})

# slow: show/hide, stay on the taskbar, refresh and repaint when due
$houseTimer = New-Object System.Windows.Forms.Timer
$houseTimer.Interval = 2000
$houseTimer.Add_Tick({
    Invoke-Safe 'housekeeping' {
        Update-Visibility
        if (-not $form.Visible) { return }
        $now = Get-Date
        if ($Cfg.Dock -and ($now - $script:LastScan).TotalSeconds -ge 120) { Update-WidgetsRect }
        Update-Dock
        [CubNative]::RaiseTop()
        if (($now - $script:LastRefresh).TotalSeconds -ge [math]::Max(60, [int]$Cfg.RefreshSec)) { Update-Usage }
        if (($now - $script:LastPaint).TotalSeconds -ge 30) {   # keep countdowns moving
            if ($State.Source -eq 'Chrome extension' -and -not (Test-PushFresh) -and -not $State.Error) {
                $State.Error = 'No update from Chrome for 3+ min'
            }
            Update-View
        }
    }
})

$appCtx = New-Object System.Windows.Forms.ApplicationContext
$script:Stopping = $false
function Stop-App {
    if ($script:Stopping) { return }
    $script:Stopping = $true
    Write-DebugLog 'Exit'
    try { $ioTimer.Stop(); $houseTimer.Stop() } catch { }
    try { [CubNative]::StopKeepOnTop() } catch { }
    try { if ($script:Renew.Proc -and -not $script:Renew.Proc.HasExited) { $script:Renew.Proc.Kill() } } catch { }
    try { if ($script:UsageReq) { $script:UsageReq.Abort() } } catch { }
    try { if ($script:Listener) { $script:Listener.Stop(); $script:Listener.Close() } } catch { }
    try { $form.Hide(); $tip.Dispose(); $form.Dispose() } catch { }
    try { if ($script:Mutex) { $script:Mutex.ReleaseMutex() } } catch { }
    $appCtx.ExitThread()
}
$form.Add_FormClosed({ Invoke-Safe 'close' { Stop-App } })

$script:Stage = 'placing the bar'
Update-Layout
if ($Cfg.Dock) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Update-WidgetsRect
    Write-RunLog ("Widgets button lookup took {0} ms." -f $sw.ElapsedMilliseconds)
}
Update-Dock
Write-RunLog ("Placed at {0},{1}, size {2}x{3}. Taskbar: {4}. Widgets button: {5}." -f $form.Left, $form.Top, $form.Width, $form.Height,
    ((@([CubNative]::TaskbarRect()) -join ',')), $(if ($script:WidgetsRect) { $script:WidgetsRect -join ',' } else { 'not found' }))

$script:Stage = 'starting the data sources'
Start-Listener
Update-View
Update-Usage
Update-Visibility
if ($form.Visible) { Write-RunLog 'Bar is visible.' } else { Write-RunLog "Bar is hidden because $($script:WhyHidden). It appears when that changes." }
$ioTimer.Start(); $houseTimer.Start()

$script:Stage = 'running'
Write-RunLog 'Running.'
[System.Windows.Forms.Application]::Run($appCtx)
Write-RunLog 'Stopped normally.'
