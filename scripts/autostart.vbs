' ============================================================================
' mcp-watcher 开机自启动（无窗口）
'
' 由「任务计划程序 → McpWatcher-Autostart」在用户登录后 30 秒调用：
'   wscript.exe "E:\IDEProjects\AI\mcp-watcher\scripts\autostart.vbs"
'
' 作用：对每个已配置 .mcp-watch.json 的目录执行 `main.exe start`，
'       即由 start 派生出无控制台的常驻守护（pidfile: <watch_dir>\.mcp-watch.pid）。
' 幂等：已在运行时 start 会因 pidfile 存活而拒绝启动，脚本忽略该返回码。
' 停用：schtasks /delete /tn McpWatcher-Autostart /f
' ============================================================================
Option Explicit

Dim fso, sh, exe, i, rc
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")

exe = "E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe"
If Not fso.FileExists(exe) Then WScript.Quit 0

Dim dirs(1)
dirs(0) = "E:\IDEProjects\AI"
dirs(1) = "D:\work\clip"

For i = 0 To UBound(dirs)
  If fso.FolderExists(dirs(i)) And fso.FileExists(dirs(i) & "\.mcp-watch.json") Then
    rc = sh.Run("""" & exe & """ start --rules """ & dirs(i) & "\.mcp-watch.json"" --watch-dir """ & dirs(i) & """", 0, True)
  End If
Next

WScript.Quit 0
