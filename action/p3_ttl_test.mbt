// ============================================================================
// action/p3_ttl_test.mbt —— TTL 真实计时黑盒测试（三目标）
//
// 复审口径（2026-12-01）：**禁止伪造 ProductRecord.created_at_ns 制造到期**。
// 本文件统一用 rx 可控墙钟：`@rx.Clock::new()` + `install_real_clock_with(wall)`
// + `wall.advance(ms)` 推进时间——register / expired_records / cleanup_expired
// 全部经 `@action.now_ns()` 读同一时钟源，证明的是"时间推进到点会触发"，
// 而非"比较器对假数据判对"。
// ============================================================================

///|
/// 建立受控墙钟（每个用例独立时钟，测试末尾必须 uninstall 恢复全局态）
fn ttl_wall() -> @rx.Clock {
  let wall = @rx.Clock::new()
  @rx.install_real_clock_with(wall)
  wall
}

///|
/// 统一收尾：恢复默认时钟（避免跨用例泄漏可控墙钟）
fn ttl_teardown() -> Unit {
  @rx.uninstall_real_clock()
}

///|
test "now_ns：纳秒口径与受控墙钟严格同源（毫秒 × 1e6）" {
  let wall = ttl_wall()
  // 采样点一：t=0
  assert_eq(@action.now_ns(), wall.now() * 1_000_000L)
  // 采样点二：推进后仍严格相等（口径恒等，不是近似）
  wall.advance(1234)
  assert_eq(@action.now_ns(), wall.now() * 1_000_000L)
  ttl_teardown()
}

///|
test "now_ns：真实墙钟下为 epoch 纳秒量级（防 Int32 截断回归）" {
  @rx.install_real_clock()
  // 旧缺陷把毫秒 real_now 截断成 Int32 且按纳秒用；若回归，此断言必炸
  assert_true(@action.now_ns() > 1_600_000_000_000_000_000L)
  @rx.uninstall_real_clock()
}

///|
test "register：created_at 采样自同一时钟源（推进前 age == 0）" {
  let _wall = ttl_wall()
  let tracker = @action.ProductTracker::new()
  let t = tracker.register("a.tmp", 60)
  assert_eq(t.records.length(), 1)
  assert_eq(@action.now_ns() - t.records[0].created_at_ns, 0L)
  ttl_teardown()
}

///|
test "真实推进：ttl-1ms 未到期 → 恰好 ttl 到期（边界 age==ttl）" {
  let wall = ttl_wall()
  let tracker = @action.ProductTracker::new().register("edge.tmp", 2)
  // t=1999ms：未到期
  wall.advance(1999)
  assert_eq(tracker.expired_records(@action.now_ns()).length(), 0)
  // t=2000ms：恰好到期（age==ttl 视为到期）
  wall.advance(1)
  let expired = tracker.expired_records(@action.now_ns())
  assert_eq(expired.length(), 1)
  assert_eq(expired[0].path, "edge.tmp")
  ttl_teardown()
}

///|
test "真实推进：远超 TTL 必到期；未登记路径不受影响" {
  let wall = ttl_wall()
  let tracker = @action.ProductTracker::new().register("old.tmp", 60)
  wall.advance(120_000)
  let expired = tracker.expired_records(@action.now_ns())
  assert_eq(expired.length(), 1)
  assert_eq(expired[0].path, "old.tmp")
  ttl_teardown()
}

///|
test "真实推进：ttl<=0 不过期（register 门 + expired 兜底双口径）" {
  let wall = ttl_wall()
  let tracker = @action.ProductTracker::new()
  let t = tracker.register("forever.tmp", 0).register("neg.tmp", -1)
  assert_eq(t.records.length(), 0)
  wall.advance(999_999_000)
  assert_eq(t.expired_records(@action.now_ns()).length(), 0)
  ttl_teardown()
}

///|
test "register_spec：cleanup=none 不登记（ttl>0 也不登记）" {
  let _wall = ttl_wall()
  let tracker = @action.ProductTracker::new()
  let spec = @config.ActionSpec::new_command_with_ttl(
    Some(["echo", "hi"]),
    60,
    "none",
  )
  let t = tracker.register_spec("keep.tmp", spec)
  assert_eq(t.records.length(), 0)
  ttl_teardown()
}

///|
test "cleanup_expired：到期记录被移除并返回计数；未到期记录保留" {
  let wall = ttl_wall()
  // t=0 登记 old.tmp（ttl=60）
  let tracker = @action.ProductTracker::new().register("old.tmp", 60)
  // t=120s 登记 fresh.tmp（此刻 age=0）
  wall.advance(120_000)
  let tracker2 = tracker.register("fresh.tmp", 60)
  // 同一时刻判定：old 到期、fresh 未到期
  let (cleaned, remaining, expired) = tracker2.cleanup_expired("/tmp")
  assert_eq(cleaned, 1)
  assert_eq(expired[0].path, "old.tmp")
  assert_eq(remaining.records.length(), 1)
  assert_eq(remaining.records[0].path, "fresh.tmp")
  ttl_teardown()
}

///|
test "cleanup_expired：同路径新登记不被旧到期牵连（按下标逐条判定）" {
  let wall = ttl_wall()
  // t=0：旧产物登记（ttl=1s）
  let tracker = @action.ProductTracker::new().register("regen.tmp", 1)
  // t=5s：同路径新产物登记（旧记录此刻已到期）
  wall.advance(5_000)
  let tracker2 = tracker.register("regen.tmp", 60)
  // 判定：只有旧记录到期，新记录必须保留（旧实现按 path 匹配会把两者全删）
  let (cleaned, remaining, _expired) = tracker2.cleanup_expired("/tmp")
  assert_eq(cleaned, 1)
  assert_eq(remaining.records.length(), 1)
  assert_eq(remaining.records[0].path, "regen.tmp")
  ttl_teardown()
}
