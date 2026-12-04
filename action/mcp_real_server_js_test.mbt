// ============================================================================
// mcp_real_server_js_test —— EP-01c 真实对拍 e2e（范围仅 mcp-watcher 一仓）
//
// 与 mcp_stdio_js_test.mbt（mock server）互补：本文件对**真实 FIST-Mbt MCP
// server**（stdio 方式启动 cmd/cli/cli.js）做一次 tools/call 往返对拍。
//   - 只读工具 task_query（{namespace:"autoplan", limit:1}），零副作用
//   - 断言回执 ok 且 stdout 含 JSON-RPC result 内容
//   - server 随 stdin end 自行退出，无残留进程；门禁内可重复运行
//
// 前置（环境准备，非测试职责）：在 FIST-Mbt 仓跑
//   python scripts/patch_esm_main.py   （幂等；注入 require shim，见该仓 README）
// ⚠️ node 需 >= 24（SQLite 后端依赖 node:sqlite 的 returnArrays）。
// ============================================================================

///|
#cfg(target="js")
test "mcp real server e2e: task_query 对真实 FIST-Mbt server 往返对拍" {
  let spec = @config.ActionSpec::new_mcp(
    "node",
    "task_query",
    Some("{\"namespace\":\"autoplan\",\"limit\":1}"),
    // 构建产物路径（moon build 产物，非源码目录）+ serve 子命令进入 stdio
    // MCP 模式（裸跑 cli.js 只打帮助即退出）；server cwd 指向 FIST-Mbt 根
    // （用其既有台账，不在本仓落残留）
    Some([
      "E:/IDEProjects/ai/FIST-Mbt/_build/js/debug/build/cmd/cli/cli.js", "serve",
    ]),
    30000,
  )
  let o = @action.run_mcp_action(
    spec,
    mk_ev_mcp("/tmp/a.txt"),
    @action.build_policy(["node"]),
    "E:/IDEProjects/ai/FIST-Mbt",
    "w",
  )
  assert_true(o.ok)
  assert_eq(o.exit_code, 0)
  // 桥把回执 text 内容原样放进 stdout（无 JSON-RPC 包装）——
  // 真实 server 的证据 = 非空 + 可解析为 JSON（task_query 的结果载荷）
  assert_true(o.stdout.length() > 0)
  let parsed = @json.parse(o.stdout) catch { _ => @json.Json::string("") }
  assert_true(parsed is @json.Json::Object(_))
}
