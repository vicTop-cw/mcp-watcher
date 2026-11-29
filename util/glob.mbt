// ============================================================================
// util · glob 匹配（路径级，支持 '*' 单段 / '**' 跨段）+ 简易整数解析
//
// 设计来源：rx-mbt 的 event_matches（按 '.' 分段通配）思路，这里改为按 '/'
// 分段的文件路径通配，用于 mcp-watcher 的 patterns / exclude 匹配。
// 纯逻辑、无外部依赖，可直接单测。
// ============================================================================

///|
/// 路径归一：反斜杠转正斜杠（Windows 兼容）
fn normalize(p : String) -> String {
  p.replace_all(old="\\", new="/")
}

///|
/// 按 '/' 切分为路径段
fn split_slash(p : String) -> Array[String] {
  let out : Array[String] = []
  for sv in normalize(p).split("/") {
    out.push(sv.to_owned())
  }
  out
}

///|
/// 段内通配匹配：'*' 匹配段内任意长度字符、'?' 匹配段内恰好一个字符
pub fn segment_match(pat : String, seg : String) -> Bool {
  // 无通配符：必须完全相等（否则 "keep.tmp" 会误命中 "keep.tmpx"）
  if !pat.contains("*") && !pat.contains("?") {
    return pat == seg
  }
  seg_match(pat, 0, seg, 0)
}

///|
/// 段内通配递归匹配（'*' / '?'）
///
/// 原实现按 '*' 切块后做「前缀 + 依次 find + 后缀」判断，只有 '*' 一种
/// 通配符：配置里写 "?.md" / "日志-?.txt" 会退化成字面量比较，规则层与
/// 索引层（index/exclude.mbt 自带一套支持 '?' 的实现）语义分叉——同一份
/// exclude 在入库时生效、在规则匹配与原生过滤时失效。
fn seg_match(p : String, pi : Int32, s : String, si : Int32) -> Bool {
  if pi >= p.length() {
    return si >= s.length()
  }
  let c = p[pi]
  if c == '*' {
    let mut k = si
    while k <= s.length() {
      if seg_match(p, pi + 1, s, k) {
        return true
      }
      k = k + 1
    }
    return false
  } else if c == '?' {
    return si < s.length() && seg_match(p, pi + 1, s, si + 1)
  } else {
    if si >= s.length() || s[si] != c {
      return false
    }
    return seg_match(p, pi + 1, s, si + 1)
  }
}

///|
/// 取路径末段（文件名）
pub fn basename(p : String) -> String {
  let segs = split_slash(p)
  if segs.length() == 0 {
    return ""
  }
  segs[segs.length() - 1]
}

///|
/// 路径级 glob 匹配：'*' 匹配单个路径段，'**' 匹配零到多个段
pub fn glob_match(pattern : String, name : String) -> Bool {
  let pat = split_slash(pattern)
  let parts = split_slash(name)
  let plen = pat.length()
  let nlen = parts.length()
  let mut pi = 0
  let mut ni = 0
  let mut star_p = -1
  let mut star_n = -1
  while ni < nlen {
    if pi < plen {
      let p = pat[pi]
      if p == "**" {
        star_p = pi
        star_n = ni
        pi = pi + 1
      } else if p == "*" {
        pi = pi + 1
        ni = ni + 1
      } else if segment_match(p, parts[ni]) {
        pi = pi + 1
        ni = ni + 1
      } else if star_p != -1 {
        star_n = star_n + 1
        pi = star_p + 1
        ni = star_n
      } else {
        return false
      }
    } else if star_p != -1 {
      star_n = star_n + 1
      pi = star_p + 1
      ni = star_n
    } else {
      return false
    }
  }
  while pi < plen {
    if pat[pi] != "**" {
      return false
    }
    pi = pi + 1
  }
  true
}

///|
/// 简易有符号整数解析（避免依赖字符串→整数 API 的不确定性）
pub fn parse_int(s : String) -> Int32? {
  let a = s.to_array()
  let n = a.length()
  if n == 0 {
    return None
  }
  let mut sign = 1
  let mut i = 0
  if a[0] == '-' {
    sign = -1
    i = 1
  } else if a[0] == '+' {
    i = 1
  }
  if i >= n {
    // 只有符号没有数字（"-" / "+"），不是合法整数
    return None
  }
  // 用 Int64 累加并显式做 Int32 边界判定：原实现在 Int32 上直接累加，
  // 超范围（如 size_gt "3000000000"）会静默回绕成负数，阈值比较随之失效。
  let mut val = 0L
  while i < n {
    let ch = a[i]
    if ch < '0' || ch > '9' {
      return None
    }
    val = val * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    if val > 2_147_483_648L {
      return None
    }
    i = i + 1
  }
  let signed = if sign < 0 { -val } else { val }
  if signed > 2_147_483_647L {
    return None
  }
  Some(signed.to_int())
}
