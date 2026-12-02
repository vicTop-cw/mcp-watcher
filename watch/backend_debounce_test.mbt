// watch · (path,event_type) 尾沿去抖状态机回归网（ARCH-01）
//
// 锁定与 EP-01d 防抖、native watch_loop_native 一致的去抖语义：
//   · 复合键 (path, event_type)：同路径 create 与 modify 各自独立去抖、
//     各自投递——旧值流去抖（RX-MBT debounce_real）会把窗口内的 create
//     整类吞掉（events=["create"] 规则永不触发），本组测试为该缺陷的
//     回归锁；
//   · 尾沿发布：同键突发下先武装的 timer 醒来 due 不成立自然作废，
//     最后一次武装的 timer 发布最新值；
//   · 一次性消费：发布后同键再次 fire 返回 None（不重复投递）。

///|
test "debounce: 复合键 create 与 modify 独立去抖、各自投递" {
  let buf = @watch.DebounceBuffer::new()
  let ev_create = @watch.FsEvent::new(
    @config.EventType::Create,
    "E:/w/a.txt",
    false,
    0,
    0,
  )
  let ev_modify = @watch.FsEvent::new(
    @config.EventType::Modify,
    "E:/w/a.txt",
    false,
    0,
    0,
  )
  // 同一路径：t=1000 create、t=1050 modify（突发连发）
  let k_create = buf.touch("E:/w/a.txt", "Create.*", ev_create, 1000L)
  let k_modify = buf.touch("E:/w/a.txt", "Modify.*", ev_modify, 1050L)
  // 旧缺陷回归锁：两键必须不同（值流去抖会把 create 吞进 modify）
  assert_false(k_create == k_modify)
  // t=1500：create 键 due 成立（1500-1000=500 >= 500）→ 发布 create 事件
  assert_eq(
    buf.fire_if_due(k_create, 1500L, 500L).map(fn(e) { e.path }),
    Some("E:/w/a.txt"),
  )
  // t=1500：modify 键 due 不成立（1500-1050=450 < 500）
  assert_false(buf.fire_if_due(k_modify, 1500L, 500L) is Some(_))
  // t=1600：modify 键 due 成立、正常投递
  assert_eq(
    buf.fire_if_due(k_modify, 1600L, 500L).map(fn(e) { e.path }),
    Some("E:/w/a.txt"),
  )
}

///|
test "debounce: 尾沿发布——突发下只发最新值、先武装 timer 作废" {
  let buf = @watch.DebounceBuffer::new()
  let ev1 = @watch.FsEvent::new(
    @config.EventType::Modify,
    "E:/w/a.txt",
    false,
    0,
    0,
  )
  let ev2 = @watch.FsEvent::new(
    @config.EventType::Modify,
    "E:/w/a.txt",
    false,
    0,
    9,
  )
  let key = buf.touch("E:/w/a.txt", "Modify.*", ev1, 1000L)
  // 窗口内第二次到达：覆盖为最新值并刷新到达时刻
  let key2 = buf.touch("E:/w/a.txt", "Modify.*", ev2, 1200L)
  assert_eq(key, key2)
  // 先武装的 timer（按 ev1 时刻 t=1000+500=1500 醒）：due 按 t0=1200 判定
  // 不成立 → 自然作废（不发布旧值）
  assert_false(buf.fire_if_due(key, 1500L, 500L) is Some(_))
  // 最后武装的 timer（t=1200+500=1700 醒）：发布最新值 ev2
  let latest = buf.fire_if_due(key, 1700L, 500L)
  assert_eq(latest.map(fn(e) { e.size }), Some(9))
}

///|
test "debounce: 一次性消费——发布后同键再 fire 返回 None" {
  let buf = @watch.DebounceBuffer::new()
  let ev = @watch.FsEvent::new(
    @config.EventType::Delete,
    "E:/w/b.txt",
    false,
    0,
    0,
  )
  let key = buf.touch("E:/w/b.txt", "Delete.*", ev, 1000L)
  assert_true(buf.fire_if_due(key, 1500L, 500L) is Some(_))
  // 键已消费：重复 fire 不再投递
  assert_false(buf.fire_if_due(key, 1600L, 500L) is Some(_))
}

///|
test "debounce: 未登记键 fire 直接作废" {
  let buf = @watch.DebounceBuffer::new()
  assert_false(
    buf.fire_if_due("E:/w/ghost.txt\u{1f}Modify.*", 1000L, 500L) is Some(_),
  )
}

///|
test "debounce: debounce_key 分隔符不与内容混淆" {
  // 分隔符 \u{1f} 是控制字符，路径与事件名中不可能出现，
  // 确保键空间无碰撞（path 含点、etype 含点均不影响）
  let k1 = @watch.debounce_key("E:/a.b.txt", "Create.*")
  let k2 = @watch.debounce_key("E:/a", "b.txt.*")
  assert_false(k1 == k2)
  assert_eq(
    @watch.debounce_key("E:/w/a.txt", "Create.*"),
    "E:/w/a.txt\u{1f}Create.*",
  )
}
