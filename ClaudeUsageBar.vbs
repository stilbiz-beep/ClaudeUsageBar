' Claude Usage Bar launcher: starts ClaudeUsageBar.ps1 with no console window.
' If Windows PowerShell can't even start the script (for example a damaged file),
' the error is written to %APPDATA%\ClaudeUsageBar\debug.log and shown in a popup.
Option Explicit
Dim fso, dir, ps1, onError, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = Replace(dir & "\ClaudeUsageBar.ps1", "'", "''")

onError = "$m = ($_ | Out-String); " & _
          "$d = Join-Path $env:APPDATA 'ClaudeUsageBar'; " & _
          "[void][IO.Directory]::CreateDirectory($d); " & _
          "[IO.File]::AppendAllText((Join-Path $d 'debug.log'), ('LAUNCH ERROR: ' + $m)); " & _
          "[void](New-Object -ComObject WScript.Shell).Popup(('Claude Usage Bar could not start:' + [char]10 + [char]10 + $m), 0, 'Claude Usage Bar - error', 16)"

cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -Command " & _
      """& { try { & '" & ps1 & "' } catch { " & onError & " } }"""

CreateObject("WScript.Shell").Run cmd, 0, False
