// ============================================================================
// config · 解析与校验（手动提取，与 rx-mbt 同范式；累积式校验）
// ============================================================================

///|
/// 规则冲突提示的「优先级差异较大」阈值（硬编码收敛 · 2026-11-20）
/// 优先级差绝对值 >= 该值时，冲突汇总会追加排序建议提示
const PRIORITY_DIFF_ADVICE_THRESHOLD = 50

///|
/// 取 JSON 对象里的字段
fn jget(v : Json, key : String) -> Json? {
  match v {
    Object(m) => m.get(key)
    _ => None
  }
}

///|
/// JSON 值 → 字符串
fn jstr(v : Json?) -> String? {
  match v {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
/// 严格整数取值（BUG-14）：缺失 → None；存在则必须是 JSON 数字。
///
/// 旧实现统一用 `jint`（宽松），`"debounce_ms": "100"` / `"ttl": "30"` 这类
/// 引号包数字会静默回落默认值——去抖静默失效、TTL 静默不登记，而配置校验
/// 一路绿灯。与同文件其余 fail-closed 段保持一致。
fn strict_int(v : Json?, field : String) -> Result[Int32?, String] {
  match v {
    None => Ok(None)
    Some(Number(n, ..)) => Ok(Some(n.to_int()))
    Some(_) => Err(field + " 必须是整数")
  }
}

///|
/// 严格布尔取值（BUG-14）：缺失 → None；存在则必须是 JSON true/false。
fn strict_bool(v : Json?, field : String) -> Result[Bool?, String] {
  match v {
    None => Ok(None)
    Some(True) => Ok(Some(true))
    Some(False) => Ok(Some(false))
    Some(_) => Err(field + " 必须是布尔值（true/false）")
  }
}

///|
/// 解析条件规格（fail-closed）
///
/// C-01：未知字段 / 未知 kind 一律报 schema 错，杜绝「写错条件被静默忽略
/// → 规则退化为对所有文件执行」的 fail-open 链。合法 kind 与
/// `rule/condition.mbt` 的 compile_atom / compile_condition 保持单一真值。
fn parse_condition(v : Json?) -> Result[ConditionSpec?, String] {
  match v {
    // 兼容既有配置/schema 示例的 "condition": null（显式无条件，等价缺省）
    Some(Json::Null) => Ok(None)
    Some(Object(m)) => {
      // fail-closed：只允许 kind / expr
      for key in m.keys() {
        if key != "kind" && key != "expr" {
          return Err("condition 含未知字段: " + key)
        }
      }
      let kind = match jstr(m.get("kind")) {
        Some(k) => k
        None => return Err("condition 缺少必填字段 kind")
      }
      if !is_known_condition_kind(kind) {
        return Err(
          "condition.kind 未知: '" +
          kind +
          "'（合法: size_gt / name_contains / all / any / not）",
        )
      }
      let expr = match jstr(m.get("expr")) {
        Some(e) => e
        None => ""
      }
      // 组合器的 expr 是子条件 JSON 串，递归校验其 kind——
      // 否则 fail-open 链仍可从嵌套子条件进入。
      if kind == "all" || kind == "any" || kind == "not" {
        match validate_condition_expr(kind, expr) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
      }
      Ok(Some({ kind, expr, }))
    }
    Some(_) => return Err("condition 必须是 JSON 对象")
    None => Ok(None)
  }
}

///|
/// 递归校验组合条件 expr 中的子条件。
///
/// fail-closed 三点（旧实现三处都放行，运行期静默退化）：
///   1. expr 必须是合法 JSON——非法 JSON 旧实现直接 Ok(())，运行期
///      compile_condition 当空组合：all_of([]) **恒真** ⇒ 写错的条件让规则
///      作用于全部文件（fail-open），any/not 则静默全阻断；
///   2. 形状必须与 kind 匹配——all/any 要 JSON 数组、not 要 JSON 对象；
///      形状不符同样被当成空组合（同上 fail-open / 全阻断）；
///   3. 递归：子条件本身是组合器时，它的 expr 也必须按同一规则校验
///      （防「外层形状对、内层写错」绕过）。
fn validate_condition_expr(
  kind : String,
  expr : String,
) -> Result[Unit, String] {
  let parsed = @json.parse(expr) catch {
    _ =>
      return Err(
        "组合条件 " +
        kind +
        " 的 expr 不是合法 JSON（应为子条件 JSON 串）",
      )
  }
  let children : Array[Json] = if kind == "all" || kind == "any" {
    match parsed {
      Array(arr) =>
        if arr.length() == 0 {
          return Err("组合条件 " + kind + " 至少需要一个子条件")
        } else {
          arr
        }
      _ =>
        return Err(
          "组合条件 " +
          kind +
          " 的 expr 必须是 JSON 数组（如 '[{\"kind\":...}]'）",
        )
    }
  } else {
    // not：expr 为单个子条件对象
    match parsed {
      Object(_) => [parsed]
      _ =>
        return Err(
          "组合条件 not 的 expr 必须是 JSON 对象（如 '{\"kind\":...}'）",
        )
    }
  }
  for child in children {
    match child {
      Object(cm) => {
        let ck = match jstr(cm.get("kind")) {
          Some(k) => k
          None =>
            return Err("组合条件 " + kind + " 的子条件缺少 kind")
        }
        if !is_known_condition_kind(ck) {
          return Err(
            "组合条件 " + kind + " 的子条件 kind 未知: '" + ck + "'",
          )
        }
        if ck == "all" || ck == "any" || ck == "not" {
          let sub_expr = match jstr(cm.get("expr")) {
            Some(e) => e
            None => ""
          }
          match validate_condition_expr(ck, sub_expr) {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
        }
      }
      _ =>
        return Err(
          "组合条件 " + kind + " 的子条件必须是 JSON 对象",
        )
    }
  }
  Ok(())
}

///|
/// 条件 kind 白名单（与 rule/condition.mbt 的 compile_atom / compile_condition 同源）
fn is_known_condition_kind(kind : String) -> Bool {
  kind == "size_gt" ||
  kind == "name_contains" ||
  kind == "all" ||
  kind == "any" ||
  kind == "not"
}

///|
/// 严格字符串数组解析（fail-closed：非字符串元素 / 非数组一律报错）
fn parse_str_array(v : Json, field : String) -> Result[Array[String], String] {
  match v {
    Array(items) => {
      let out : Array[String] = []
      for it in items {
        match it {
          String(s) => out.push(s)
          _ => return Err(field + " 必须是字符串数组")
        }
      }
      Ok(out)
    }
    _ => Err(field + " 必须是字符串数组")
  }
}

///|
/// 解析验收门规格（schema v1.1  fail-closed  PLAN-gates.md §一 验收用例5）
///
/// 未知字段 / 类型错一律报 schema 错；无该字段 → None（v1.0 行为不变）。
fn parse_acceptance(v : Json?) -> Result[AcceptanceSpec?, String] {
  match v {
    // BUG-13：键存在但不是 JSON 对象时，旧实现落 `_ => Ok(None)`，与「键缺失」
    // 一视同仁——`"acceptance": "..."`（漏花括号）会把验收门静默关掉，本该被
    // 拦下的命令照常 accepted，与「类型错一律报 schema 错」的承诺相反。
    // 显式 null 仍等价缺省（零回归）。
    None | Some(Json::Null) => Ok(None)
    Some(Object(m)) => {
      // fail-closed：只允许已知字段
      for key in m.keys() {
        let known = key == "expect_exit" ||
          key == "stdout_contains" ||
          key == "stdout_not_contains" ||
          key == "stderr_not_contains" ||
          key == "artifact_glob"
        if !known {
          return Err("acceptance 含未知字段: " + key)
        }
      }
      let mut expect_exit = DEFAULT_EXPECT_EXIT
      match m.get("expect_exit") {
        Some(Number(n, ..)) => expect_exit = n.to_int()
        Some(_) => return Err("acceptance.expect_exit 必须是整数")
        None => ()
      }
      let stdout_contains = match m.get("stdout_contains") {
        Some(arr) =>
          match parse_str_array(arr, "acceptance.stdout_contains") {
            Ok(a) => a
            Err(e) => return Err(e)
          }
        None => []
      }
      let stdout_not_contains = match m.get("stdout_not_contains") {
        Some(arr) =>
          match parse_str_array(arr, "acceptance.stdout_not_contains") {
            Ok(a) => a
            Err(e) => return Err(e)
          }
        None => []
      }
      let stderr_not_contains = match m.get("stderr_not_contains") {
        Some(arr) =>
          match parse_str_array(arr, "acceptance.stderr_not_contains") {
            Ok(a) => a
            Err(e) => return Err(e)
          }
        None => []
      }
      let artifact_glob = match m.get("artifact_glob") {
        Some(String(s)) => Some(s)
        Some(_) => return Err("acceptance.artifact_glob 必须是字符串")
        None => None
      }
      Ok(
        Some({
          expect_exit,
          stdout_contains,
          stdout_not_contains,
          stderr_not_contains,
          artifact_glob,
        }),
      )
    }
    Some(_) => Err("acceptance 必须是 JSON 对象")
  }
}

///|
/// ASCII 大写（MoonBit core 无公开 case API；字符字面量映射，仅处理 a-z）
fn upper_ascii(s : String) -> String {
  let mut out = ""
  for ch in s {
    out = out + upper_char(ch).to_string()
  }
  out
}

///|
/// ASCII 小写（MoonBit core 无公开 case API；字符字面量映射，仅处理 A-Z）
fn lower_ascii(s : String) -> String {
  let mut out = ""
  for ch in s {
    out = out + lower_char(ch).to_string()
  }
  out
}

///|
/// 单字符大写（字面量映射，不依赖 Char 构造 API）
fn upper_char(c : Char) -> Char {
  match c {
    'a' => 'A'
    'b' => 'B'
    'c' => 'C'
    'd' => 'D'
    'e' => 'E'
    'f' => 'F'
    'g' => 'G'
    'h' => 'H'
    'i' => 'I'
    'j' => 'J'
    'k' => 'K'
    'l' => 'L'
    'm' => 'M'
    'n' => 'N'
    'o' => 'O'
    'p' => 'P'
    'q' => 'Q'
    'r' => 'R'
    's' => 'S'
    't' => 'T'
    'u' => 'U'
    'v' => 'V'
    'w' => 'W'
    'x' => 'X'
    'y' => 'Y'
    'z' => 'Z'
    _ => c
  }
}

///|
/// 单字符小写（字面量映射，不依赖 Char 构造 API）
fn lower_char(c : Char) -> Char {
  match c {
    'A' => 'a'
    'B' => 'b'
    'C' => 'c'
    'D' => 'd'
    'E' => 'e'
    'F' => 'f'
    'G' => 'g'
    'H' => 'h'
    'I' => 'i'
    'J' => 'j'
    'K' => 'k'
    'L' => 'l'
    'M' => 'm'
    'N' => 'n'
    'O' => 'o'
    'P' => 'p'
    'Q' => 'q'
    'R' => 'r'
    'S' => 's'
    'T' => 't'
    'U' => 'u'
    'V' => 'v'
    'W' => 'w'
    'X' => 'x'
    'Y' => 'y'
    'Z' => 'z'
    _ => c
  }
}

///|
/// 解析动作规格
fn parse_action(v : Json) -> Result[ActionSpec, String] {
  match v {
    Object(m) => {
      // fail-closed：未知字段一律报 schema 错（与 acceptance/guard 同款）。
      // 合法字段覆盖全部 kind（command/internal/webhook/mcp_tool_call）。
      for key in m.keys() {
        let known = key == "kind" ||
          key == "type" ||
          key == "argv" ||
          key == "cmd" ||
          key == "target" ||
          key == "body" ||
          key == "ttl" ||
          key == "ttl_path" ||
          key == "cleanup" ||
          key == "acceptance" ||
          key == "op" ||
          key == "message" ||
          key == "url" ||
          key == "method" ||
          key == "headers" ||
          key == "timeout_ms" ||
          key == "server" ||
          key == "args" ||
          key == "server_args" ||
          key == "transport" ||
          key == "tool"
        if !known {
          return Err("动作含未知字段: " + key)
        }
      }
      let kind = match jstr(m.get("kind")) {
        Some(k) => k
        None =>
          match jstr(m.get("type")) {
            Some(t) => t
            None => return Err("动作缺少 kind/type")
          }
      }
      // CAP-02 + fail-closed：kind 全集白名单——配置期即拒绝未知 kind，
      // 而不是留到运行时 run_action 分派才报错（早失败，可诊断）
      if kind != "command" &&
        kind != "mcp_tool_call" &&
        kind != "webhook" &&
        kind != "internal" &&
        kind != "encrypt" &&
        kind != "decrypt" {
        return Err(
          "动作 kind 未知: " +
          kind +
          "（合法值: command / mcp_tool_call / webhook / internal / encrypt / decrypt）",
        )
      }
      let argv = match m.get("argv") {
        None => None
        Some(Array(items)) => {
          let a : Array[String] = []
          for it in items {
            match it {
              String(s) => {
                if s == "" {
                  return Err("动作 argv 元素不能为空")
                }
                a.push(s)
              }
              // BUG-14：旧实现静默丢弃非字符串元素（["echo",42] → ["echo"]），
              // 实际执行的命令与配置文本不一致；必须报 schema 错。
              _ => return Err("动作 argv 元素必须是字符串")
            }
          }
          Some(a)
        }
        // BUG-14：非数组 argv（如 "echo hi"）旧实现静默当作缺省，运行期才报
        // 「缺少 argv」；配置期即 fail-closed。
        Some(_) => return Err("动作 argv 必须是字符串数组")
      }
      let target = jstr(m.get("target"))
      let body = jstr(m.get("body"))
      let ttl = match strict_int(m.get("ttl"), "动作 ttl") {
        Ok(Some(t)) => t
        Ok(None) => DEFAULT_TTL_SECONDS
        Err(e) => return Err(e)
      }
      let cleanup = match jstr(m.get("cleanup")) {
        Some(c) => c
        None => "trash"
      }
      let acceptance = match parse_acceptance(m.get("acceptance")) {
        Ok(a) => a
        Err(e) => return Err(e)
      }
      // 验收门只对 command 动作有语义（fail-closed）
      if kind != "command" {
        match acceptance {
          Some(_) =>
            return Err(
              "acceptance 字段仅 command 动作可用（当前 kind=" +
              kind +
              "）",
            )
          None => ()
        }
      }
      // EP-01a：internal 的 op/message 解析（fail-closed）
      let op = jstr(m.get("op"))
      let message = jstr(m.get("message"))
      if kind == "internal" {
        match op {
          Some(o) if o != "" => ()
          _ => return Err("internal 动作缺少必填字段 op")
        }
      } else {
        match (op, message) {
          (Some(_), _) =>
            return Err(
              "op 字段仅 internal 动作可用（当前 kind=" + kind + "）",
            )
          (None, Some(_)) =>
            return Err(
              "message 字段仅 internal 动作可用（当前 kind=" +
              kind +
              "）",
            )
          _ => ()
        }
      }
      // EP-01b/c：webhook / mcp_tool_call 字段（fail-closed；schema §5）
      // ⚠️ 按 kind 解析：command 动作的 schema 字段也叫 `args`，若不分 kind，
      //    v1.0 command 的 `args` 会漏进 mcp_args_json（破坏向后兼容）。
      let url = if kind == "webhook" { jstr(m.get("url")) } else { None }
      let method_raw = if kind == "webhook" {
        jstr(m.get("method"))
      } else {
        None
      }
      let headers_json = if kind == "webhook" {
        match m.get("headers") {
          Some(hj) => Some(@json.Json::stringify(hj))
          None => None
        }
      } else {
        None
      }
      // timeout_ms 为通用字段（command/webhook/mcp 均可用），不分 kind 解析
      let timeout_ms = match
        strict_int(m.get("timeout_ms"), "动作 timeout_ms") {
        Ok(Some(t)) => t
        Ok(None) => 5000
        Err(e) => return Err(e)
      }
      let server = if kind == "mcp_tool_call" {
        jstr(m.get("server"))
      } else {
        None
      }
      let mcp_args_json = if kind == "mcp_tool_call" {
        match m.get("args") {
          Some(aj) => Some(@json.Json::stringify(aj))
          None => None
        }
      } else {
        None
      }
      // server_args：server 命令行参数（EP-01c）；mcp 专属字段（fail-closed，同 op/message 策略）
      let server_args : Array[String]? = match (kind, m.get("server_args")) {
        ("mcp_tool_call", Some(v)) =>
          match parse_str_array(v, "mcp_tool_call.server_args") {
            Ok(a) => Some(a)
            Err(e) => return Err(e)
          }
        ("mcp_tool_call", None) => Some([])
        (_, Some(_)) =>
          return Err(
            "server_args 字段仅 mcp_tool_call 动作可用（当前 kind=" +
            kind +
            "）",
          )
        (_, None) => None
      }
      let transport_raw = if kind == "mcp_tool_call" {
        jstr(m.get("transport"))
      } else {
        None
      }
      let mcp_tool = if kind == "mcp_tool_call" {
        jstr(m.get("tool"))
      } else {
        None
      }
      // TTL-01：产物显式路径（仅 command 动作；支持 §7 占位符）
      let ttl_path : String? = match (kind, m.get("ttl_path")) {
        ("command", Some(Json::String(s))) =>
          if s != "" {
            Some(s)
          } else {
            None
          }
        ("command", Some(_)) => return Err("ttl_path 必须是字符串")
        (_, Some(_)) =>
          return Err(
            "ttl_path 字段仅 command 动作可用（当前 kind=" +
            kind +
            "）",
          )
        (_, None) => None
      }
      let mut http_method = method_raw
      let mut target_final = target
      let mut transport_final : String? = None
      if kind == "webhook" {
        match url {
          Some(u) if u != "" => ()
          _ => return Err("webhook 动作缺少必填字段 url（或为空）")
        }
        http_method = match method_raw {
          Some(mr) => {
            let up = upper_ascii(mr)
            if up == "GET" || up == "POST" {
              Some(up)
            } else {
              return Err(
                "webhook.method 必须是 GET 或 POST（当前: " + mr + "）",
              )
            }
          }
          None => Some("POST")
        }
      }
      if kind == "mcp_tool_call" {
        match server {
          Some(s) if s != "" => ()
          _ =>
            return Err(
              "mcp_tool_call 动作缺少必填字段 server（或为空）",
            )
        }
        match mcp_tool {
          Some(t) if t != "" => target_final = Some(t)
          _ =>
            return Err(
              "mcp_tool_call 动作缺少必填字段 tool（或为空）",
            )
        }
        transport_final = match transport_raw {
          Some(tr) => {
            let tl = lower_ascii(tr)
            if tl == "stdio" || tl == "sse" || tl == "http" {
              Some(tl)
            } else {
              return Err(
                "mcp_tool_call.transport 必须是 stdio/sse/http（当前: " +
                tl +
                "）",
              )
            }
          }
          None => Some(DEFAULT_MCP_TRANSPORT)
        }
      }
      Ok({
        kind,
        argv,
        target: target_final,
        body,
        ttl,
        cleanup,
        acceptance,
        op,
        message,
        url,
        http_method,
        headers_json,
        timeout_ms,
        server,
        mcp_args_json,
        server_args,
        transport: transport_final,
        ttl_path,
      })
    }
    _ => Err("动作必须是 JSON 对象")
  }
}

///|
/// 解析守卫门规格（schema v1.1  fail-closed  PLAN-gates.md §二）
///
/// 未知字段 / 空 argv / 非法 on_fail 一律报 schema 错；无该字段 → None
/// （v1.0 行为不变）。
fn parse_guard(v : Json?) -> Result[GuardSpec?, String] {
  match v {
    // BUG-13：同 parse_acceptance——「键存在但不是对象」必须报错，否则
    // `"guard": "test -f x"`（漏花括号）把守卫门静默关掉，规则在未做环境
    // 准入的情况下照常执行（安全门 fail-open）。显式 null 等价缺省。
    None | Some(Json::Null) => Ok(None)
    Some(Object(m)) => {
      // fail-closed：只允许已知字段
      for key in m.keys() {
        if key != "argv" && key != "on_fail" {
          return Err("guard 含未知字段: " + key)
        }
      }
      let argv = match m.get("argv") {
        Some(Array(items)) => {
          let a : Array[String] = []
          for it in items {
            match it {
              String(s) => {
                if s == "" {
                  return Err("guard.argv 元素不能为空")
                }
                a.push(s)
              }
              _ => return Err("guard.argv 必须是字符串数组")
            }
          }
          a
        }
        _ => return Err("guard.argv 必须是非空字符串数组")
      }
      if argv.length() == 0 {
        return Err("guard.argv 不能为空")
      }
      let on_fail = match jstr(m.get("on_fail")) {
        Some(f) => f
        None => DEFAULT_GUARD_ON_FAIL
      }
      if on_fail != "skip" && on_fail != "stop" {
        return Err("guard.on_fail 必须是 \"skip\" 或 \"stop\"")
      }
      Ok(Some({ argv, on_fail, }))
    }
    Some(_) => Err("guard 必须是 JSON 对象")
  }
}

///|
/// 解析单条规则
fn parse_rule(v : Json) -> Result[Rule, String] {
  match v {
    Object(m) => {
      // fail-closed：未知字段一律报 schema 错（与 acceptance/guard 同款）。
      // 拼错 condition → conditions 等曾静默忽略，导致过滤条件整体失效。
      for key in m.keys() {
        let known = key == "id" ||
          key == "events" ||
          key == "patterns" ||
          key == "exclude" ||
          key == "condition" ||
          key == "actions" ||
          key == "stop_after" ||
          key == "priority" ||
          key == "guard"
        if !known {
          return Err("规则含未知字段: " + key)
        }
      }
      let id = match jstr(m.get("id")) {
        Some(x) => x
        None => ""
      }
      // BUG-14：events / patterns / exclude 曾用宽松 jstr_array —— 「类型写错」
      // 与「键缺失」一视同仁，exclude 写成字符串（漏方括号）会静默变成空
      // 排除列表，规则因此作用到本应排除的文件上（events/patterns 虽会被
      // 必填校验兜住，但报的是误导性的「缺少 events」）。这里统一严格解析。
      let events = match
        strict_str_array(m.get("events"), "规则 " + id + " 的 events") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
      // 验证事件类型（EP-03b：interval:<ms> 触发源放行，间隔下限 INTERVAL_MIN_MS）
      for e in events {
        if e.has_prefix("interval:") {
          match
            (Ok(@string.parse_int64(e[9:].to_owned())) catch {
              err => Err(err)
            }) {
            Ok(ms) =>
              if ms < INTERVAL_MIN_MS {
                return Err(
                  "规则 " +
                  id +
                  ": interval 触发间隔过小 '" +
                  e +
                  "'（下限 " +
                  INTERVAL_MIN_MS.to_string() +
                  "ms）",
                )
              }
            Err(_) =>
              return Err(
                "规则 " + id + ": interval 毫秒数非法 '" + e + "'",
              )
          }
          continue
        }
        match EventType::from_string(e) {
          Some(_) => ()
          None =>
            return Err("规则 " + id + ": 无效的事件类型 '" + e + "'")
        }
      }
      let patterns = match
        strict_str_array(m.get("patterns"), "规则 " + id + " 的 patterns") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
      // 验证 glob 模式（非空）
      for p in patterns {
        if p == "" {
          return Err("规则 " + id + ": 空的 glob 模式")
        }
      }
      let exclude = match
        strict_str_array(m.get("exclude"), "规则 " + id + " 的 exclude") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
      let condition = match parse_condition(m.get("condition")) {
        Ok(c) => c
        Err(e) => return Err("规则 " + id + ": " + e)
      }
      let actions : Array[ActionSpec] = []
      match m.get("actions") {
        Some(Array(items)) =>
          for it in items {
            match parse_action(it) {
              Ok(a) => actions.push(a)
              Err(e) => return Err("规则 " + id + ": " + e)
            }
          }
        _ => ()
      }
      let stop_after = match
        strict_bool(m.get("stop_after"), "规则 " + id + " 的 stop_after") {
        Ok(Some(b)) => b
        Ok(None) => false
        Err(e) => return Err(e)
      }
      let priority = match
        strict_int(m.get("priority"), "规则 " + id + " 的 priority") {
        Ok(Some(p)) => p
        Ok(None) => PRIORITY_MEDIUM_MIN
        Err(e) => return Err(e)
      }
      let guard_spec = match parse_guard(m.get("guard")) {
        Ok(g) => g
        Err(e) => return Err("规则 " + id + ": " + e)
      }
      Ok({
        id,
        events,
        patterns,
        exclude,
        condition,
        actions,
        stop_after,
        priority,
        guard_spec,
      })
    }
    _ => Err("规则必须是 JSON 对象")
  }
}

///|
/// 解析日志配置（fail-closed：未知键 / 类型错一律报 schema 错）
///
/// 旧实现用 `jbool/jstr` 宽松取值：`"enabled": "false"`（引号包布尔）静默按
/// 默认 true 处理，「关日志」配置实际不生效；`"enable": false`（拼错键）同样
/// 被静默忽略。与同文件其余 fail-closed 段（condition/acceptance/guard/index）
/// 相反，故此处改为严格解析。
fn parse_logging_config(v : Json?) -> Result[LoggingConfig, String] {
  match v {
    None | Some(Null) => Ok(LoggingConfig::new())
    Some(Object(m)) => {
      for key in m.keys() {
        let known = key == "enabled" || key == "log_dir" || key == "log_file"
        if !known {
          return Err("logging 含未知字段: " + key)
        }
      }
      let enabled = match m.get("enabled") {
        None => true
        Some(True) => true
        Some(False) => false
        Some(_) =>
          return Err("logging.enabled 必须是布尔值（true/false）")
      }
      let log_dir = match m.get("log_dir") {
        None => ""
        Some(String(d)) => d
        Some(_) => return Err("logging.log_dir 必须是字符串")
      }
      let log_file = match m.get("log_file") {
        None => DEFAULT_LOG_FILE
        Some(String(f)) => f
        Some(_) => return Err("logging.log_file 必须是字符串")
      }
      Ok({ enabled, log_dir, log_file, })
    }
    Some(_) => Err("logging 必须是 JSON 对象")
  }
}

///|
/// 解析索引配置（schema v1.1 可选段；缺省关闭，见 vector-index-design §4.1）
///
/// 未知键策略沿用既有 fail-closed：index 段必须是显式声明且类型正确的
/// 键；畸形/未知键按 schema 校验报错。
///
/// 旧实现用 `jbool/jstr/jstr_array` 取值，这三者对「键存在但类型错」与
/// 「键缺失」一视同仁（都返回 None / 空数组），于是：
///   - `"index": {"exclude": "*.log"}`（漏写方括号）静默变成「无排除规则」，
///     索引把本该排除的目录整棵吃进来；
///   - `"index": {"excludes": ["*.log"]}`（拼错键）同样被静默忽略；
///   - `"index": {"enabled": "true"}`（引号包住布尔）静默按 false 处理，
///     索引从不启动，而配置校验一路绿灯。
/// 与本文件多条 fail-closed 承诺相反（见 parse_rule / parse_acceptance /
/// parse_guard 的未知字段检查），故此处改为严格解析。
fn parse_index_config(v : Json?) -> Result[IndexConfig, String] {
  match v {
    // 显式 null / 缺省都表示「不启用索引」，保持既有语义（零回归）
    None | Some(Null) => Ok(IndexConfig::new())
    Some(Object(m)) => {
      for key in m.keys() {
        let known = key == "enabled" ||
          key == "db_path" ||
          key == "include" ||
          key == "exclude" ||
          key == "embed"
        if !known {
          return Err("index 含未知字段: " + key)
        }
      }
      let enabled = match m.get("enabled") {
        None => false
        Some(True) => true
        Some(False) => false
        Some(_) =>
          return Err("index.enabled 必须是布尔值（true/false）")
      }
      let db_path = match m.get("db_path") {
        None => ""
        Some(String(d)) => d
        Some(_) => return Err("index.db_path 必须是字符串")
      }
      let include_list = match
        strict_str_array(m.get("include"), "index.include") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
      let exclude = match strict_str_array(m.get("exclude"), "index.exclude") {
        Ok(a) => a
        Err(e) => return Err(e)
      }
      let embed = match m.get("embed") {
        None => EmbedConfig::new()
        Some(Object(em)) => {
          for key in em.keys() {
            let known = key == "enabled" || key == "model"
            if !known {
              return Err("index.embed 含未知字段: " + key)
            }
          }
          let en = match em.get("enabled") {
            None => false
            Some(True) => true
            Some(False) => false
            Some(_) =>
              return Err(
                "index.embed.enabled 必须是布尔值（true/false）",
              )
          }
          let model = match em.get("model") {
            None => ""
            Some(String(x)) => x
            Some(_) => return Err("index.embed.model 必须是字符串")
          }
          { enabled: en, model, }
        }
        Some(_) => return Err("index.embed 必须是 JSON 对象")
      }
      Ok({ enabled, db_path, include_glob: include_list, exclude, embed, })
    }
    Some(_) => Err("index 必须是 JSON 对象")
  }
}

///|
/// 严格字符串数组：缺失 → 空数组；存在则必须是「全部元素为字符串」的数组。
///
/// 与「宽松取值」（非字符串元素静默丢弃、非数组静默当缺失）不同，这里把
/// 类型错当配置错误上报——排除/白名单规则被静默丢弃的代价是索引/执行结果
/// 整体失真。用于 index.include/exclude、rule.events/patterns/exclude、
/// 顶层 allowed_programs/extensions、mcp server_args。
fn strict_str_array(v : Json?, field : String) -> Result[Array[String], String] {
  match v {
    None => Ok([])
    Some(Array(items)) => {
      let out : Array[String] = []
      for it in items {
        match it {
          String(s) => out.push(s)
          _ => return Err(field + " 的元素必须是字符串")
        }
      }
      Ok(out)
    }
    Some(_) => Err(field + " 必须是字符串数组")
  }
}

///|
/// 检测两个模式数组是否有重叠
fn has_overlap(patterns1 : Array[String], patterns2 : Array[String]) -> Bool {
  for p1 in patterns1 {
    for p2 in patterns2 {
      if p1 == p2 {
        return true
      }
    }
  }
  false
}

///|
/// 检测两个事件数组是否有重叠
fn has_event_overlap(events1 : Array[String], events2 : Array[String]) -> Bool {
  for e1 in events1 {
    for e2 in events2 {
      if e1 == "all" || e2 == "all" || e1 == "*" || e2 == "*" || e1 == e2 {
        return true
      }
    }
  }
  false
}

///|
/// 检测规则冲突（警告级别，不阻止配置加载）
///
/// 冲突类型：
///   1. 模式重叠：两个规则匹配同一个文件模式
///   2. 事件类型冲突：两个规则监听相同事件类型
///   3. 优先级冲突：高优先级规则会先执行
///   4. 动作冲突：两个规则执行相同动作
fn detect_conflicts(rules : Array[Rule]) -> Array[String] {
  let conflicts : Array[String] = []
  let n = rules.length()
  for i in 0..<n {
    for j in (i + 1)..<n {
      let r1 = rules.at(i)
      let r2 = rules.at(j)

      // 检测模式重叠
      if has_overlap(r1.patterns, r2.patterns) {
        // 检测事件类型冲突
        if has_event_overlap(r1.events, r2.events) {
          conflicts.push(
            "⚠️ 规则冲突: '" +
            r1.id +
            "' 与 '" +
            r2.id +
            "' 有重叠的模式和事件类型",
          )

          // 检测优先级差异
          if r1.priority != r2.priority {
            let level1 = PriorityLevel::from_priority(r1.priority)
            let level2 = PriorityLevel::from_priority(r2.priority)
            let higher = if r1.priority > r2.priority { r1.id } else { r2.id }
            let lower = if r1.priority > r2.priority { r2.id } else { r1.id }
            let higher_level = if r1.priority > r2.priority {
              level1
            } else {
              level2
            }
            let lower_level = if r1.priority > r2.priority {
              level2
            } else {
              level1
            }

            conflicts.push(
              "   📊 优先级: '" +
              higher +
              "' (" +
              higher_level.to_string() +
              ") 会先执行 '" +
              lower +
              "' (" +
              lower_level.to_string() +
              ")",
            )

            // 如果优先级差异较大，给出建议
            let diff = r1.priority - r2.priority
            if diff.abs() >= PRIORITY_DIFF_ADVICE_THRESHOLD {
              conflicts.push(
                "   💡 建议: 优先级差异较大 (" +
                diff.abs().to_string() +
                " 点)，确认是否期望此顺序",
              )
            }
          } else {
            conflicts.push(
              "   ⚠️ 注意: 两个规则优先级相同，执行顺序不确定",
            )
          }

          // 检测动作冲突
          if has_same_actions(r1.actions, r2.actions) {
            conflicts.push(
              "   🔄 动作冲突: 两个规则执行相同动作，可能产生重复效果",
            )
          }
        }
      }

      // 检测 exclude 冲突
      if has_exclude_conflict(r1, r2) {
        conflicts.push(
          "⚠️ 排除冲突: '" +
          r1.id +
          "' 的 exclude 可能影响 '" +
          r2.id +
          "' 的匹配",
        )
      }
    }
  }
  conflicts
}

///|
/// 检测两个规则是否有相同动作
fn has_same_actions(
  actions1 : Array[ActionSpec],
  actions2 : Array[ActionSpec],
) -> Bool {
  for a1 in actions1 {
    for a2 in actions2 {
      if a1.kind == a2.kind {
        // 对于 command 动作，检查 argv 是否相同
        if a1.kind == "command" {
          match (a1.argv, a2.argv) {
            (Some(argv1), Some(argv2)) =>
              if argv1.length() == argv2.length() {
                let mut same = true
                for k in 0..<argv1.length() {
                  if argv1.at(k) != argv2.at(k) {
                    same = false
                    break
                  }
                }
                if same {
                  return true
                }
              }
            _ => ()
          }
        } else {
          return true
        }
      }
    }
  }
  false
}

///|
/// 检测 exclude 冲突
fn has_exclude_conflict(r1 : Rule, r2 : Rule) -> Bool {
  // 如果 r1 的 patterns 匹配 r2 的 exclude，则可能有冲突
  for p in r1.patterns {
    for e in r2.exclude {
      if p == e {
        return true
      }
    }
  }
  false
}

///|
/// 从 JSON 文本解析配置
pub fn Config::from_json(text : String) -> Result[Config, String] {
  // 容忍 UTF-8 BOM（U+FEFF）：Windows 记事本 / PowerShell 5.1 的默认 utf8 编码
  // 会在文件头写入 BOM，而 JSON 解析器不接受该字符，导致「配置 JSON 解析失败」。
  let text = if text.has_prefix("\u{FEFF}") {
    text[1:].to_owned()
  } else {
    text
  }
  let j = @json.parse(text) catch {
    _ => return Err("配置 JSON 解析失败")
  }
  let schema_version = match
    strict_int(jget(j, "schema_version"), "schema_version") {
    Ok(Some(v)) => v
    Ok(None) => 1
    Err(e) => return Err(e)
  }
  let watch_id = match jstr(jget(j, "watch_id")) {
    Some(v) => v
    None => ""
  }
  let watch_dir = match jstr(jget(j, "watch_dir")) {
    Some(v) => v
    None => ""
  }
  let recursive = match strict_bool(jget(j, "recursive"), "recursive") {
    Ok(Some(b)) => b
    Ok(None) => true
    Err(e) => return Err(e)
  }
  let debounce_ms = match strict_int(jget(j, "debounce_ms"), "debounce_ms") {
    Ok(Some(v)) => v
    Ok(None) => 0
    Err(e) => return Err(e)
  }
  let rules : Array[Rule] = []
  match jget(j, "rules") {
    None => ()
    Some(Array(items)) =>
      for it in items {
        match parse_rule(it) {
          Ok(r) => rules.push(r)
          Err(e) => return Err(e)
        }
      }
    // BUG-15：旧实现把「rules 不是数组」与「rules 缺失」一视同仁。index-only
    // 配置（rules 空 + index.enabled=true）本就合法，于是 `"rules": {...}`
    // 这种漏方括号写法会让全部规则被静默丢弃，守护只建索引不执行任何规则。
    Some(_) => return Err("rules 必须是数组")
  }
  // BUG-14：allowed_programs / extensions 曾用宽松 jstr_array —— 写成字符串
  // （漏方括号）静默变成空白名单（所有命令被拒，只给「不在白名单」的误导性
  // 警告）；extensions 里的非字符串元素静默丢弃。统一严格解析。
  let allowed_programs = match
    strict_str_array(jget(j, "allowed_programs"), "allowed_programs") {
    Ok(a) => a
    Err(e) => return Err(e)
  }
  let extensions = match strict_str_array(jget(j, "extensions"), "extensions") {
    Ok(a) => a
    Err(e) => return Err(e)
  }
  let logging = match parse_logging_config(jget(j, "logging")) {
    Ok(l) => l
    Err(e) => return Err(e)
  }
  let index = match parse_index_config(jget(j, "index")) {
    Ok(i) => i
    Err(e) => return Err(e)
  }
  let cfg = {
    schema_version,
    watch_id,
    watch_dir,
    recursive,
    debounce_ms,
    rules,
    allowed_programs,
    extensions,
    logging,
    index,
  }
  validate_config(cfg)
}

///|
/// 大小写不敏感前缀比较（ASCII；仅用于受保护路径前缀判断）
fn has_prefix_ci(s : String, prefix : String) -> Bool {
  if s.length() < prefix.length() {
    return false
  }
  for i in 0..<prefix.length() {
    let sc = s[i].to_int()
    let pc = prefix[i].to_int()
    let sl = if sc >= 65 && sc <= 90 { sc + 32 } else { sc }
    let pl = if pc >= 65 && pc <= 90 { pc + 32 } else { pc }
    if sl != pl {
      return false
    }
  }
  true
}

///|
/// 累积式校验：一次性报告全部问题
fn validate_config(cfg : Config) -> Result[Config, String] {
  let errs : Array[String] = []
  let warns : Array[String] = []
  // schema_version 校验：必须 >= 1
  if cfg.schema_version < 1 {
    errs.push(
      "schema_version 必须 >= 1，当前值: " +
      cfg.schema_version.to_string(),
    )
  }
  // watch_id 非空校验
  if cfg.watch_id == "" {
    errs.push("watch_id 不能为空")
  }
  // watch_dir 非空校验
  if cfg.watch_dir == "" {
    errs.push("watch_dir 不能为空")
  }

  // CAP-03：index-only 守护合法（rules 为空 + index.enabled=true = 纯索引
  // 搜索守护）。仅当空规则且未启用索引时才拒绝——纯空配置无意义。
  if cfg.rules.length() == 0 && !cfg.index.enabled {
    errs.push(
      "至少需要一条规则（或启用 index 段作为纯索引守护）",
    )
  }
  // 每条规则字段完整性校验
  let ids : Map[String, Int32] = Map([], capacity=0)
  for r in cfg.rules {
    if r.id == "" {
      errs.push("规则缺少 id")
    }
    if r.events.length() == 0 {
      errs.push("规则 " + r.id + " 缺少 events")
    }
    // EP-03b：interval-only 规则（全部事件均为 "interval:<ms>"）无文件语义，
    // 豁免 patterns 要求；混合规则（interval + 文件事件）仍要求 patterns
    let has_file_event = r.events
      .iter()
      .any(fn(e) { !e.has_prefix("interval:") })
    if r.patterns.length() == 0 && has_file_event {
      errs.push("规则 " + r.id + " 缺少 patterns")
    }
    if r.actions.length() == 0 {
      errs.push("规则 " + r.id + " 缺少 actions")
    }
    match ids.get(r.id) {
      Some(_) => errs.push("规则 id 重复: " + r.id)
      None => ids[r.id] = 1
    }
  }
  // debounce_ms 非负校验
  if cfg.debounce_ms < 0 {
    errs.push("debounce_ms 不能为负")
  }
  // 显式 allowlist 校验（警告级别）：command 动作引用的程序必须在白名单中。
  // 安全默认：白名单为空 ⇒ 所有 command 都会被 ExecPolicy 拒绝，这里提示用户。
  for r in cfg.rules {
    for a in r.actions {
      if a.kind == "command" {
        match a.argv {
          Some(argv) if argv.length() > 0 => {
            let prog = argv[0]
            if !cfg.allowed_programs.contains(prog) {
              warns.push(
                "⚠️ 安全: 规则 '" +
                r.id +
                "' 的 command 程序 '" +
                prog +
                "' 不在 allowed_programs 白名单中，运行时将被 ExecPolicy 拒绝",
              )
            }
          }
          _ => ()
        }
      }
      // mcp server 程序同样进白名单校验（与 command/guard 同策略，EP-01c）
      if a.kind == "mcp_tool_call" {
        match a.server {
          Some(prog) if prog != "" =>
            if !cfg.allowed_programs.contains(prog) {
              warns.push(
                "⚠️ 安全: 规则 '" +
                r.id +
                "' 的 mcp server 程序 '" +
                prog +
                "' 不在 allowed_programs 白名单中，运行时将被拒绝",
              )
            }
          _ => ()
        }
      }
    }
    // guard 程序同样进白名单校验（与 command 同策略，PLAN-gates.md §二 用例3）
    match r.guard_spec {
      Some(g) =>
        // 边界：GuardSpec 是 pub(all) 结构，validate(cfg) 可被编程调用方
        // （测试 / 嵌入方）传入空 argv；旧实现直接 g.argv[0] 越界 → 校验
        // 进程 abort（配置问题被放大成崩溃），并由 run_guard 的 argv[0] 复用。
        if g.argv.length() > 0 {
          let prog = g.argv[0]
          if !cfg.allowed_programs.contains(prog) {
            warns.push(
              "⚠️ 安全: 规则 '" +
              r.id +
              "' 的 guard 程序 '" +
              prog +
              "' 不在 allowed_programs 白名单中，运行时将被 ExecPolicy 拒绝",
            )
          }
        } else {
          warns.push(
            "⚠️ 规则 '" +
            r.id +
            "' 的 guard.argv 为空，该守卫无法执行",
          )
        }
      None => ()
    }
  }
  // 规则冲突检测（警告级别）
  let conflicts = detect_conflicts(cfg.rules)
  for c in conflicts {
    warns.push(c)
  }
  // index 段校验（schema v1.1 可选段；缺省关闭不校验）
  if cfg.index.enabled {
    // db_path 显式给出时不得指向系统/受保护目录（其余运行时防御见 index 包防自噬）
    if cfg.index.db_path != "" {
      if has_prefix_ci(cfg.index.db_path, "c:/windows") ||
        has_prefix_ci(cfg.index.db_path, "c:\\windows") ||
        has_prefix_ci(cfg.index.db_path, "c:/program files") ||
        has_prefix_ci(cfg.index.db_path, "c:\\program files") {
        errs.push("index.db_path 不得指向系统/受保护目录")
      }
    }
    if cfg.index.embed.enabled {
      warns.push(
        "⚠️ 索引: embed.enabled=true 为 P1 能力，P0 阶段不生效，仍按无向量召回运行",
      )
    }
  }
  if errs.length() == 0 {
    // 如果有警告，输出警告信息
    if warns.length() > 0 {
      println("")
      println("⚠️  配置警告:")
      for w in warns {
        println("  " + w)
      }
      println("")
    }
    Ok(cfg)
  } else {
    Err("配置校验失败:\n" + errs.join("\n"))
  }
}

///|
/// 公开校验入口：对已解析的 Config 做累积式校验
///
/// 用法：
///   let cfg = Config::from_json(text)?
///   validate(cfg)?
pub fn validate(cfg : Config) -> Result[Config, String] {
  validate_config(cfg)
}

///|
/// 默认配置（测试 / 占位用）
pub fn Config::default() -> Config {
  {
    schema_version: DEFAULT_SCHEMA_VERSION,
    watch_id: "",
    watch_dir: "",
    recursive: DEFAULT_RECURSIVE,
    debounce_ms: DEFAULT_DEBOUNCE_MS,
    rules: [],
    allowed_programs: [],
    extensions: [],
    logging: LoggingConfig::new(),
    index: IndexConfig::new(),
  }
}

///|
/// 复制一份配置并覆盖监控目录
///
/// 跨包无法构造结构体字面量（`@pkg.Type{..}` 不支持），
/// 故用伴生函数完成「派生配置」这类操作。
pub fn Config::with_watch_dir(self : Config, dir : String) -> Config {
  {
    schema_version: self.schema_version,
    watch_id: self.watch_id,
    watch_dir: dir,
    recursive: self.recursive,
    debounce_ms: self.debounce_ms,
    rules: self.rules,
    allowed_programs: self.allowed_programs,
    extensions: self.extensions,
    logging: self.logging,
    index: self.index,
  }
}

///|
/// 复制一份配置并覆盖去抖时长
pub fn Config::with_debounce_ms(self : Config, ms : Int32) -> Config {
  {
    schema_version: self.schema_version,
    watch_id: self.watch_id,
    watch_dir: self.watch_dir,
    recursive: self.recursive,
    debounce_ms: ms,
    rules: self.rules,
    allowed_programs: self.allowed_programs,
    extensions: self.extensions,
    logging: self.logging,
    index: self.index,
  }
}

///|
/// 从 JSON 文件解析配置
///
/// 参数：
///   path - JSON 文件路径
///
/// 返回：配置或错误
