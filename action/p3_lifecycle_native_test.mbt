// ============================================================================
// action/p3_lifecycle_native_test.mbt —— P3 产物生命周期验收测试（native 专属）
//
// 复审口径（2026-12-01）：**禁止伪造 ProductRecord.created_at_ns 制造到期**。
// 本文件全部用**真实墙钟 + 短 TTL + 真实 sleep**：register → 真实时间流逝
// → 到期 → 清扫回收。这证明的是"真实时间推进到点会触发"，而非"比较器
// 对假数据判对"。
//
// ⚠️ async 测试并发纪律：moon test 的 async 用例在 await 点互相交错，
// 全局时钟（real_clock_enabled / wall_now_fn）会被其他用例的 uninstall
// 翻转。因此本文件约定：
//   1. 一律 `install_real_clock()`（真实墙钟语义统一），**绝不 uninstall**；
//   2. 每个时间敏感步骤（register / 睡醒后的判定）前**重新 install**，
//      消除交错窗口；
//   3. 到期用 ttl=1s + @async.sleep(1100ms)；"未到期"用 ttl=3600s 且
//      不做长 sleep（age 为毫秒级，远小于 TTL）。
// （同步测试文件 p3_ttl_test.mbt 用受控墙钟 advance，同步执行原子，
//   与本文件的交错纪律互不干扰。）
//
// 验收锚点：
//   1. TTL 到期 → 产物真实移入 <watch_dir>/.mcp-watcher-trash/<纳秒桶>/<name>
//      且原路径消失（可按桶整体还原）；
//   2. product.destroyed 消息中的桶路径与磁盘真实桶路径一致（缺口 #9 断言）；
//   3. trash 失败：留账重试（count=0、记录保留、原文件保留、无 destroyed）；
//      失败条件解除后下轮回收成功（count=1）；
//   4. already-gone 幂等：源已不存在按"已回收"收口；
//   5. 加密产物可解密还原（decrypt_file ∘ encrypt_file = 恒等），错误密钥报错；
//   6. 生命周期事件（product.expired / product.destroyed）真实上 EventBus。
//
// 依赖 @mon C FFI + @fs，故在 moon.pkg 中门控为 native 专属。
// ============================================================================

///|
/// 真实墙钟保险：async 用例在每个时间敏感步骤前重装（见文件头纪律 2）
fn lc_real() -> Unit {
  @rx.install_real_clock()
}

///|
async fn reset_dir(path : String) -> Unit {
  if @fs.exists(path) {
    @fs.rmdir(path, recursive=true, allow_missing=true)
  }
  @fs.mkdir(path, recursive=true, allow_exist=true)
}

///|
fn write_sync(path : String, content : String) -> Result[Unit, String] {
  match @mon.fs_write_atomic(path, content) {
    Ok(_) => Ok(())
    Err(_) => Err("测试写文件失败: " + path)
  }
}

///|
/// 从 Destroyed 事件消息截出桶相对路径（"moved to " 之后）
fn destroyed_bucket(events : Ref[Array[@action.LifecycleEvent]]) -> String? {
  let hits = events.val.filter(fn(e : @action.LifecycleEvent) {
    e.event_name() == "product.destroyed"
  })
  if hits.length() == 0 {
    return None
  }
  let marker = "moved to " + @action.TRASH_DIR_NAME + "/"
  let msg = hits[0].message
  if msg.has_prefix(marker) {
    Some(msg[marker.length():].to_owned())
  } else {
    None
  }
}

///|
async test "TTL 真实计时到期清扫：产物被真实移入 .mcp-watcher-trash/<纳秒桶>/，原路径消失，桶路径断言一致，可还原" {
  let base = "action/.p3-lifecycle-test"
  let src = base + "/old.tmp"
  let trash_root = base + "/" + @action.TRASH_DIR_NAME
  reset_dir(base)
  let _ = write_sync(src, "ttl body")
  assert_true(@fs.exists(src))

  // 真实 register（真实墙钟），真实等待 1.1s > ttl=1s
  lc_real()
  let tracker_ref : Ref[@action.ProductTracker] = Ref::Ref(
    @action.ProductTracker::new().register(src, 1),
  )
  @async.sleep(2000)
  lc_real()

  let events : Ref[Array[@action.LifecycleEvent]] = Ref::Ref([])
  let count = tracker_ref.val.sweep_expired_to_trash_inplace(base, events~)
  assert_eq(count, 1)
  assert_eq(tracker_ref.val.records.length(), 0)

  // 原路径消失（可恢复地移走，而非删除）
  assert_false(@fs.exists(src))
  // 回收根存在，且内部出现一个纳秒时间戳桶子目录
  assert_true(@fs.exists(trash_root))
  let buckets = @fs.readdir(trash_root)
  assert_eq(buckets.length(), 1)
  let bucket = trash_root + "/" + buckets[0]
  // 桶内保留原文件名（可按桶整体还原）
  assert_true(@fs.exists(bucket + "/old.tmp"))

  // 缺口 #9 断言：destroyed 事件消息中的桶路径必须与磁盘真实桶路径一致
  match destroyed_bucket(events) {
    None => assert_true(false)
    Some(msg_bucket) => {
      assert_eq(trash_root + "/" + msg_bucket, bucket)
      assert_true(@fs.exists(bucket + "/old.tmp"))
    }
  }

  // 还原：从桶搬回原路径，内容一致（可恢复语义闭环）
  @fs.rename(bucket + "/old.tmp", src, replace=true)
  let restored = match @mon.fs_read_text(src) {
    Ok(s) => s
    Err(_) => "<read-failed>"
  }
  assert_eq(restored, "ttl body")
  reset_dir(base)
}

///|
async test "TTL 真实计时未到期：不回收、记录保留" {
  let base = "action/.p3-lifecycle-fresh"
  let src = base + "/fresh.tmp"
  reset_dir(base)
  let _ = write_sync(src, "still young")

  lc_real()
  let tracker_ref : Ref[@action.ProductTracker] = Ref::Ref(
    @action.ProductTracker::new().register(src, 3600),
  )
  lc_real()
  let count = tracker_ref.val.sweep_expired_to_trash_inplace(base)
  assert_eq(count, 0)
  assert_eq(tracker_ref.val.records.length(), 1)
  assert_true(@fs.exists(src))
  reset_dir(base)
}

///|
async test "trash 失败：留账重试（count=0、记录保留、原文件保留、无 destroyed）；解除后下轮回收成功" {
  let base = "action/.p3-lifecycle-retry"
  let src = base + "/blocked.tmp"
  reset_dir(base)
  let _ = write_sync(src, "retry me")

  // 阻断回收：用一个同名**文件**占住回收站根，mkdir(trash_root) 必失败
  let _ = write_sync(base + "/" + @action.TRASH_DIR_NAME, "blocker")

  lc_real()
  let tracker_ref : Ref[@action.ProductTracker] = Ref::Ref(
    @action.ProductTracker::new().register(src, 1),
  )
  @async.sleep(2000)
  lc_real()
  let events : Ref[Array[@action.LifecycleEvent]] = Ref::Ref([])
  let count1 = tracker_ref.val.sweep_expired_to_trash_inplace(base, events~)
  // 失败留账：count 为"不再需要追踪数"，失败不计入
  assert_eq(count1, 0)
  assert_eq(tracker_ref.val.records.length(), 1)
  // 按 path 断言（失败记录留在当前表内）
  assert_true(
    tracker_ref.val.records.any(fn(r : @action.ProductRecord) { r.path == src }),
  )
  assert_true(@fs.exists(src))
  assert_eq(
    events.val
    .filter(fn(e : @action.LifecycleEvent) {
      e.event_name() == "product.destroyed"
    })
    .length(),
    0,
  )

  // 解除阻断后下一轮 sweep 必须回收成功（失败不丢账）
  let _ = @mon.fs_remove(base + "/" + @action.TRASH_DIR_NAME)
  lc_real()
  let count2 = tracker_ref.val.sweep_expired_to_trash_inplace(base)
  assert_eq(count2, 1)
  assert_eq(tracker_ref.val.records.length(), 0)
  assert_false(@fs.exists(src))
  let buckets = @fs.readdir(base + "/" + @action.TRASH_DIR_NAME)
  assert_eq(buckets.length(), 1)
  assert_true(
    @fs.exists(
      base + "/" + @action.TRASH_DIR_NAME + "/" + buckets[0] + "/blocked.tmp",
    ),
  )
  reset_dir(base)
}

///|
async test "already-gone 幂等：源已不存在（崩溃窗口）按已回收收口" {
  let base = "action/.p3-lifecycle-gone"
  reset_dir(base)
  lc_real()
  let tracker_ref : Ref[@action.ProductTracker] = Ref::Ref(
    @action.ProductTracker::new().register(base + "/gone.tmp", 1),
  )
  @async.sleep(2000)
  lc_real()
  let events : Ref[Array[@action.LifecycleEvent]] = Ref::Ref([])
  let count = tracker_ref.val.sweep_expired_to_trash_inplace(base, events~)
  assert_eq(count, 1)
  assert_eq(tracker_ref.val.records.length(), 0)
  let destroyed = events.val.filter(fn(e : @action.LifecycleEvent) {
    e.event_name() == "product.destroyed"
  })
  assert_eq(destroyed.length(), 1)
  assert_eq(destroyed[0].message, "already-gone")
  reset_dir(base)
}

///|
async test "加密产物可解密还原：encrypt_file/decrypt_file 往返恒等" {
  let base = "action/.p3-crypto-test"
  let f = base + "/secret.txt"
  let key = "T0r74-unit-key"
  let original = "mcp-watcher P3 产物加密原文\n多行内容"

  reset_dir(base)
  let _ = write_sync(f, original)

  // 密文带魔数前缀，且与原文不同
  match @action.encrypt_file(f, Some(key)) {
    Err(_) => assert_true(false)
    Ok(n) => assert_true(n > 0L)
  }
  let ct = match @mon.fs_read_text(f) {
    Err(_) => {
      assert_true(false)
      ""
    }
    Ok(s) => s
  }
  assert_true(@action.is_encrypted_text(ct))
  assert_true(ct != original)

  // 同密钥还原为原文（验收锚点：可解密还原）
  match @action.decrypt_file(f, Some(key)) {
    Err(_) => assert_true(false)
    Ok(n) => assert_true(n > 0L)
  }
  let plain = match @mon.fs_read_text(f) {
    Err(_) => {
      assert_true(false)
      ""
    }
    Ok(s) => s
  }
  assert_eq(plain, original)

  // 错误密钥必须失败（GCM tag 认证），不得静默返回乱码
  match @action.encrypt_file(f, Some(key)) {
    Err(_) => assert_true(false)
    Ok(_) => ()
  }
  match @action.decrypt_file(f, Some("wrong-key")) {
    Ok(_) => assert_true(false)
    Err(_) => ()
  }
  reset_dir(base)
}

///|
async test "生命周期事件真实上 EventBus：product.expired / product.destroyed 被订阅捕获" {
  let base = "action/.p3-lifecycle-bus"
  reset_dir(base)
  let bus = @action.new_lifecycle_bus()
  let events : Ref[Array[@action.LifecycleEvent]] = Ref::Ref([])
  let seen : Ref[Array[String]] = Ref::Ref([])
  let _ = bus.subscribe("product.*", fn(
    ev : @rx.TriggerEvent[@action.LifecycleEvent],
  ) {
    seen.val.push(ev.payload.event_name())
  })

  // cleanup_expired 只发逻辑过期事件（不做物理回收）
  lc_real()
  let tracker = @action.ProductTracker::new().register(base + "/gone.tmp", 1)
  @async.sleep(2000)
  lc_real()
  let (count, _remaining, expired_recs) = tracker.cleanup_expired(
    base,
    bus=Some(bus),
    events~,
  )
  assert_eq(count, 1)
  assert_eq(expired_recs[0].path, base + "/gone.tmp")
  assert_true(seen.val.contains("product.expired"))

  // 累加器同步记录（无总线时仍可诊断）
  assert_eq(events.val.length(), 1)
  assert_eq(events.val[0].event_name(), "product.expired")

  // sweep 路径补发 product.destroyed（真实文件，回收成功才有该事件）
  let src2 = base + "/gone2.tmp"
  let _ = write_sync(src2, "destroy me")
  let seen2 : Ref[Array[String]] = Ref::Ref([])
  let _ = bus.subscribe("product.destroyed", fn(
    ev : @rx.TriggerEvent[@action.LifecycleEvent],
  ) {
    seen2.val.push(ev.payload.path)
  })
  lc_real()
  let tracker2 = @action.ProductTracker::new().register(src2, 1)
  @async.sleep(2000)
  lc_real()
  let c2 = tracker2.sweep_expired_to_trash_inplace(base, bus=Some(bus), events~)
  assert_eq(c2, 1)
  assert_eq(seen2.val.length(), 1)
  reset_dir(base)
}
