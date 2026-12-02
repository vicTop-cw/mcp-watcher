' ============================================================================
' mcp-watcher 开机自启动（无窗口）
'
' 由「任务计划程序 → McpWatcher-Autostart」在用户登录后 30 秒调用：
'   wscript.exe "E:\IDEProjects\AI\mcp-watcher\scripts\autostart.vbs"
'
' 作用：对每个已配置 .mcp-watch.json 的目录执行 `main.exe start`，
'       即由 start 派生出无控制台的常驻守护（pidfile: <watch_dir>\.mcp-watch.pid）。
' 幂等：已在运行时 start 会因 pidfile 存活而拒绝启动，脚本忽略该返回码。
' 失败可发现（OPS-03）：exe 缺失 / start 返回非幂等失败码时，追加记录到
'   <script_dir>\autostart.log——脚本静默退出不再导致守护缺失无人知晓。
' 停用：schtasks /delete /tn McpWatcher-Autostart /f
' ============================================================================
Option Explicit

Dim fso, sh, exe, i, rc, logPath
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

exe = "E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe"
logPath = fso.GetParentFolderName(WScript.ScriptFullName) & "\autostart.log"

Sub LogLine(msg)
  On Error Resume Next
  Dim lf
  Set lf = fso.OpenTextFile(logPath, 8, True)
  lf.WriteLine Now & " " & msg
  lf.Close
  On Error Goto 0
End Sub

If Not fso.FileExists(exe) Then
  LogLine "FATAL: exe 不存在: " & exe & " —— 守护未启动，请重新构建"
  WScript.Quit 1
End If

Dim dirs(1)
dirs(0) = "E:\IDEProjects\AI"
dirs(1) = "D:\work\clip"

Dim failures
failures = 0

For i = 0 To UBound(dirs)
  If fso.FolderExists(dirs(i)) Then
    If fso.FileExists(dirs(i) & "\.mcp-watch.json") Then
      rc = sh.Run("""" & exe & """ start --rules """ & dirs(i) & "\.mcp-watch.json"" --watch-dir """ & dirs(i) & """", 0, True)
      ' rc=0 成功；rc 非 0 且 pidfile 缺失 = 真失败（幂等拒绝时 pidfile 存在）
      If rc <> 0 Then
        If Not fso.FileExists(dirs(i) & "\.mcp-watch.pid") Then
          LogLine "FAIL: start 返回 " & rc & "（watch_dir=" & dirs(i) & "）且无 pidfile —— 守护缺失"
          failures = failures + 1
        End If
      End If
    Else
      LogLine "SKIP: 配置缺失: " & dirs(i) & "\.mcp-watch.json"
    End If
  Else
    LogLine "SKIP: 目录不存在: " & dirs(i)
  End If
Next

If failures > 0 Then
  LogLine "SUMMARY: " & failures & " 个守护启动失败，详见上方 FAIL 行"
  WScript.Quit 2
End If
WScript.Quit 0
