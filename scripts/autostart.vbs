' ============================================================================
' mcp-watcher autostart (silent, no window)
'
' Invoked by Task Scheduler "McpWatcher-Autostart" 30s after logon:
'   wscript.exe "E:\IDEProjects\AI\mcp-watcher\scripts\autostart.vbs"
'
' For each dir with a .mcp-watch.json, run `main.exe start` to spawn a
' console-less daemon (pidfile: <watch_dir>\.mcp-watch.pid).
' Idempotent: start refuses if pidfile is alive; script ignores that rc.
' Failures are logged to <script_dir>\autostart.log (OPS-03).
' Disable: schtasks /delete /tn McpWatcher-Autostart /f
'
' NOTE: pure ASCII only -- wscript under Task Scheduler uses the system
' code page (GBK); non-ASCII comments break script loading in that context.
' ============================================================================
Option Explicit

Dim fso, sh, exe, i, rc, logPath
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

logPath = "E:\IDEProjects\AI\mcp-watcher\scripts\autostart.log"

' Log helper defined first: any later failure lands on disk.
Sub LogLine(msg)
  Dim lf
  Set lf = fso.OpenTextFile(logPath, 8, True)
  lf.WriteLine Now & " " & msg
  lf.Close
End Sub

LogLine "START: script begin (scheduled-task context)"

exe = "E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe"

If Not fso.FileExists(exe) Then
  LogLine "FATAL: exe missing: " & exe & " -- daemon not started, rebuild required"
  WScript.Quit 1
End If

' The debug native build needs sqlite3.dll on PATH.
Dim procEnv
Set procEnv = sh.Environment("PROCESS")
procEnv("PATH") = "E:\IDEProjects\AI\mcp-watcher\sqlite\vendor;" & procEnv("PATH")

Dim dirs(2)
dirs(0) = "E:\IDEProjects\AI"
dirs(1) = "D:\work\clip"
' WeChat file root; watcher recurses into the newest YYYY-MM directory.
' ChrW keeps this VBS pure ASCII under GBK.
dirs(2) = "D:\" & ChrW(&H5FAE) & ChrW(&H4FE1) & ChrW(&H804A) & ChrW(&H5929) & ChrW(&H8BB0) & ChrW(&H5F55) & "\xwechat_files\cw271390645_1040\msg\file"

Dim failures
failures = 0

For i = 0 To UBound(dirs)
  If fso.FolderExists(dirs(i)) Then
    If fso.FileExists(dirs(i) & "\.mcp-watch.json") Then
      ' Do NOT wait for start to finish: under Task Scheduler the start command
      ' spawns the daemon but does not exit promptly, so waiting hangs the script.
      ' Judge success by pidfile presence instead of rc.
      sh.Run """" & exe & """ start --rules """ & dirs(i) & "\.mcp-watch.json"" --watch-dir """ & dirs(i) & """", 0, False
      WScript.Sleep 1000
      If Not fso.FileExists(dirs(i) & "\.mcp-watch.pid") Then
        LogLine "FAIL: no pidfile (watch_dir=" & dirs(i) & ") -- daemon missing"
        failures = failures + 1
      End If
    Else
      LogLine "SKIP: config missing: " & dirs(i) & "\.mcp-watch.json"
    End If
  Else
    LogLine "SKIP: dir missing: " & dirs(i)
  End If
Next

If failures > 0 Then
  LogLine "SUMMARY: " & failures & " daemon start failed, see FAIL lines above"
  WScript.Quit 2
End If
WScript.Quit 0
