// index 包 native 回归网（防自噬 / 全量建库 / 增量事件 / FTS5 组合过滤 / meta）
//
// 全部使用真实 SQLite 与真实目录，测试结束清理，
// 避免把“设计承诺”留在 README 里却没有回归网。

///|
fn enabled_cfg() -> @config.IndexConfig {
  {
    enabled: true,
    db_path: "",
    include_glob: [],
    exclude: [],
    embed: @config.EmbedConfig::new(),
  }
}

///|
fn mk_opts(
  keyword : String,
  node_type : String,
  ext : String,
  min_size : Int64,
  max_size : Int64,
  limit : Int32,
) -> @index.SearchOptions {
  {
    keyword,
    node_type,
    ext,
    min_size,
    max_size,
    mtime_after: 0L,
    mtime_before: 0L,
    limit,
  }
}

///|
fn lines_contains(lines : Array[String], needle : String) -> Bool {
  for line in lines {
    if line == needle {
      return true
    }
  }
  false
}

///|
async fn setup_base(name : String) -> String {
  let cwd = @env.current_dir().unwrap()
  let base = cwd + "/index/." + name
  let _ = @fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () }
  let _ = @fs.mkdir(base, recursive=true, allow_exist=true)
  base
}

///|
async test "exclude: db itself, WAL/SHM and builtin dirs are skipped" {
  let base = setup_base("index-test-exclude")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  let cfg = enabled_cfg()
  let dbp = base + "/.mcp-watch-index.db"
  let file = base + "/keep.md"
  assert_true(@index.should_skip(cfg, dbp, dbp, ".mcp-watch-index.db", false))
  assert_true(
    @index.should_skip(cfg, dbp, dbp + "-wal", ".mcp-watch-index.db-wal", false),
  )
  assert_true(
    @index.should_skip(cfg, dbp, dbp + "-shm", ".mcp-watch-index.db-shm", false),
  )
  assert_true(@index.should_skip(cfg, dbp, base + "/.git", ".git", true))
  assert_true(
    @index.should_skip(
      cfg,
      dbp,
      base + "/.mcp-watcher-trash",
      ".mcp-watcher-trash",
      true,
    ),
  )
  assert_true(
    @index.should_skip(cfg, dbp, base + "/node_modules", "node_modules", true),
  )
  assert_true(@index.should_skip(cfg, dbp, base + "/temp", "temp", true))
  assert_false(@index.should_skip(cfg, dbp, file, "keep.md", false))
}

///|
async test "schema: init and meta round-trip" {
  let db = @sqlite.Database::open(":memory:").unwrap()
  defer db.close()
  @index.init_schema(db)
  assert_true(@index.meta_schema_version() == "2")
  @index.set_meta(db, "walk_state", "done")
  assert_true(@index.get_meta(db, "walk_state") == Some("done"))
  assert_true(@index.node_count(db) == 0L)
}

///|
async test "full_walk: build index and query with combined filters" {
  let base = setup_base("index-test-walk")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  let _ = @fs.mkdir(base + "/sub", recursive=true, allow_exist=true)
  let _ = @fs.mkdir(base + "/.git", recursive=true, allow_exist=true)
  let _ = @fs.mkdir(
    base + "/.mcp-watcher-trash",
    recursive=true,
    allow_exist=true,
  )
  @fs.write_file(base + "/note.md", "x")
  @fs.write_file(base + "/sub/detail.rs", "xy")
  @fs.write_file(base + "/.git/config", "hidden")
  @fs.write_file(base + "/.mcp-watcher-trash/old.tmp", "hidden")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      assert_true(@index.node_count(h.db) == 3L)
      let st = @index.status_lines(h)
      assert_true(lines_contains(st, "index.walk_state=done"))
      let note = @index.search(h.db, mk_opts("note", "file", "md", 0L, 0L, 10))
      assert_true(note.length() == 1)
      assert_true(note[0].rel_path == "note.md")
      // depth 回归（本次巡检修复）：SQLite INTEGER 列由驱动按 Int64 返回，
      // 旧实现只匹配 SqlValue::Int → depth 恒为 0。顶层文件 = 1。
      assert_true(note[0].depth == 1)
      let rust = @index.search(
        h.db,
        mk_opts("detail", "file", "rs", 2L, 10L, 10),
      )
      assert_true(rust.length() == 1)
      assert_true(rust[0].rel_path == "sub/detail.rs")
      // 深层文件 = 2（子目录 1 层 + 文件 1 层）
      assert_true(rust[0].depth == 2)
      let dirs = @index.search(h.db, mk_opts("", "dir", "", 0L, 0L, 10))
      assert_true(dirs.length() == 1)
      assert_true(dirs[0].rel_path == "sub")
      assert_true(dirs[0].depth == 1)
      let too_big = @index.search(
        h.db,
        mk_opts("detail", "file", "rs", 3L, 0L, 10),
      )
      assert_true(too_big.length() == 0)
      @index.close(h)
    }
  }
}

///|
async test "apply_event: create modify delete keep index in sync" {
  let base = setup_base("index-test-events")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/seed.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      assert_true(@index.node_count(h.db) == 1L)
      @fs.write_file(base + "/new.md", "x")
      @index.apply_event(
        h,
        @watch.FsEvent::new(
          @config.EventType::Create,
          base + "/new.md",
          false,
          0,
          1,
        ),
      )
      assert_true(@index.node_count(h.db) == 2L)
      @fs.write_file(base + "/new.md", "xy")
      @index.apply_event(
        h,
        @watch.FsEvent::new(
          @config.EventType::Modify,
          base + "/new.md",
          false,
          0,
          2,
        ),
      )
      assert_true(@index.node_count(h.db) == 2L)
      let hit = @index.search(h.db, mk_opts("new.md", "", "", 0L, 0L, 0))
      assert_true(hit.length() == 1)
      @index.apply_event(
        h,
        @watch.FsEvent::new(
          @config.EventType::Delete,
          base + "/new.md",
          false,
          0,
          0,
        ),
      )
      assert_true(@index.node_count(h.db) == 1L)
      let gone = @index.search(h.db, mk_opts("new.md", "", "", 0L, 0L, 0))
      assert_true(gone.length() == 0)
      @index.close(h)
    }
  }
}

///|
// A 组优化 ③：批量事务回归网——一个 tick 的多个事件应合并进单事务，
// flush 前即可读（同连接可见），flush 后清零且数据不重不漏。
async test "batch: 事件合并单事务，flush 后可读且幂等" {
  let base = setup_base("index-test-batch")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/seed.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let before = @index.node_count(h.db)
      let b = @index.BatchIndex::new(h)
      // 同 tick 三条 create 事件，均落在未提交批内
      for name in ["b1.md", "b2.md", "b3.md"] {
        let p = base + "/" + name
        @fs.write_file(p, "x")
        b.push(@watch.FsEvent::new(@config.EventType::Create, p, false, 0, 1))
      }
      assert_true(b.pending_count() == 3)
      // A4：批内动作延迟到 flush 执行（同路径只写一次），flush 前不进库
      assert_true(@index.node_count(h.db) == before)
      // 同一路径在一个批内再次到达（去抖后再到）只保留最新一次动作
      let again = base + "/b1.md"
      b.push(@watch.FsEvent::new(@config.EventType::Modify, again, false, 0, 2))
      assert_true(b.pending_count() == 4)
      b.flush()
      assert_true(b.pending_count() == 0)
      // 4 次 push 仅 3 个不同路径 → 落库 3 行，同路径未被重复写入
      assert_true(@index.node_count(h.db) == before + 3L)
      // 空批 flush 为空操作（tick 无事件时的常态）
      b.flush()
      assert_true(@index.node_count(h.db) == before + 3L)
      let hit = @index.search(h.db, mk_opts("b2.md", "", "", 0L, 0L, 0))
      assert_true(hit.length() == 1)
      @index.close(h)
    }
  }
}

///|
// 批量上限兜底：达到 max_batch 立即提交，避免单个写事务过长
async test "batch: 达到上限自动提交" {
  let base = setup_base("index-test-batch-limit")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/seed.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let before = @index.node_count(h.db)
      let b = @index.BatchIndex::with_limit(h, max_batch=2)
      let p1 = base + "/l1.md"
      @fs.write_file(p1, "x")
      b.push(@watch.FsEvent::new(@config.EventType::Create, p1, false, 0, 1))
      assert_true(b.pending_count() == 1)
      let p2 = base + "/l2.md"
      @fs.write_file(p2, "x")
      b.push(@watch.FsEvent::new(@config.EventType::Create, p2, false, 0, 1))
      // 达上限即自动提交，待提交清空
      assert_true(b.pending_count() == 0)
      assert_true(@index.node_count(h.db) == before + 2L)
      @index.close(h)
    }
  }
}

///|
// A 组优化 ⑤：级联删除改为 path 索引范围扫描后，
// 前缀边界必须精确——同前缀的兄弟目录（a 与 a2）绝不能被误删。
async test "delete: subtree cascade honors prefix boundary" {
  let base = setup_base("index-test-prefix")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  let _ = @fs.mkdir(base + "/a/b", recursive=true, allow_exist=true)
  let _ = @fs.mkdir(base + "/a2", recursive=true, allow_exist=true)
  @fs.write_file(base + "/a/b/c.txt", "x")
  @fs.write_file(base + "/a2/d.txt", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      // a + a/b + a/b/c.txt + a2 + a2/d.txt（根目录本身不入库）
      assert_true(@index.node_count(h.db) == 5L)
      @index.apply_event(
        h,
        @watch.FsEvent::new(@config.EventType::Delete, base + "/a", true, 0, 0),
      )
      // 只剩 a2 + a2/d.txt
      assert_true(@index.node_count(h.db) == 2L)
      assert_true(
        @index.search(h.db, mk_opts("c.txt", "", "", 0L, 0L, 0)).length() == 0,
      )
      assert_true(
        @index.search(h.db, mk_opts("d.txt", "", "", 0L, 0L, 0)).length() == 1,
      )
      @index.close(h)
    }
  }
}

///|
// A 组优化 ⑤ 回归：目录 delete 事件对 500 子节点的子树须一次范围删除到位，
// 且同前缀兄弟（bulk / bulkx）不得被误删。库内路径统一为正斜杠（delete_path 侧
// 会 normalize，这里直接用已规范化的虚拟前缀，避免测试自身制造混合分隔符）。
async test "delete: 500-node subtree cascade clears exactly once" {
  let base = setup_base("index-test-cascade-bulk")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let dir = "/bulkprobe"
      let _ = @index.upsert_node(h.db, dir, 1, "dir", 0L, 0L, 0L, "")
      for i = 0; i < 500; i = i + 1 {
        let child = dir + "/f_" + i.to_string() + ".txt"
        let _ = @index.upsert_node(h.db, child, 2, "file", 1L, 0L, 0L, "txt")
      }
      let sibling = "/bulkprobex"
      let _ = @index.upsert_node(h.db, sibling, 1, "dir", 0L, 0L, 0L, "")
      let _ = @index.upsert_node(
        h.db,
        sibling + "/keep.txt",
        2,
        "file",
        1L,
        0L,
        0L,
        "txt",
      )
      let before = @index.node_count(h.db)
      assert_true(before == 503L)
      @index.delete_path(h.db, dir)
      assert_true(@index.node_count(h.db) == before - 501L)
      assert_true(
        @index.search(h.db, mk_opts("keep.txt", "", "", 0L, 0L, 0)).length() ==
        1,
      )
      assert_true(
        @index.search(h.db, mk_opts("f_1.txt", "", "", 0L, 0L, 0)).length() == 0,
      )
      // 幂等：重复删除同一目录不报错、不误伤兄弟
      @index.delete_path(h.db, dir)
      assert_true(@index.node_count(h.db) == before - 501L)
      @index.close(h)
    }
  }
}

///|
// 回归：目录改名必须整体迁移子树
// 原实现把子树后缀写成 oldp[len:len]（恒为空串），每一行都被 UPDATE 成
// 父节点的新路径，撞 path UNIQUE 约束后 execute 失败（返回值被丢弃），
// 子树整体留在旧路径下 → 索引出现幽灵节点。
async test "rename_node: 目录改名迁移整棵子树并同步倒排" {
  let base = setup_base("index-test-rename")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.mkdir(base + "/a/deep", recursive=true, allow_exist=true)
  @fs.write_file(base + "/a/deep/leaf.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      assert_true(@index.node_count(h.db) == 3L)
      let old = base + "/a"
      let new = base + "/b"
      let _ = @fs.rename(old, new)
      @index.rename_node(h.db, base, old, new)
      // 改名不改变节点数（只迁移路径）
      assert_true(@index.node_count(h.db) == 3L)
      let all = @index.search(h.db, mk_opts("", "", "", 0L, 0L, 0))
      let mut has_new = false
      let mut has_old = false
      for r in all {
        if r.rel_path == "b/deep/leaf.md" {
          has_new = true
        }
        if r.rel_path == "a" || r.rel_path == "a/deep/leaf.md" {
          has_old = true
        }
      }
      assert_true(has_new)
      assert_false(has_old)
      // 倒排同步：按新文件名的词条能命中，且指向新路径
      let moved = @index.search(h.db, mk_opts("leaf", "file", "md", 0L, 0L, 10))
      assert_true(moved.length() == 1)
      assert_true(moved[0].rel_path == "b/deep/leaf.md")
      @index.close(h)
    }
  }
}

///|
// 回归：改到**更深**路径时，子树 depth 必须随 delta 整体迁移
//
// 原实现 select_under_rows 只 match `SqlValue::Int`，而 SQLite INTEGER 由
// 驱动按 `SqlValue::Int64` 返回 → 每行 depth 恒 0，rename_node 的
// `new_depth = depth + delta` 把整棵子树压成同一个错误层级（同 BUG-3 家族）。
// 上面那条同层改名用例 delta=0，恰好掩盖了它。
async test "rename_node: 改到更深路径时子树 depth 同步迁移（select_under_rows 收 Int64）" {
  let base = setup_base("index-test-rename-depth")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.mkdir(base + "/a/deep", recursive=true, allow_exist=true)
  @fs.write_file(base + "/a/deep/leaf.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let old = base + "/a"
      let new = base + "/nest/a"
      @fs.mkdir(base + "/nest", recursive=true, allow_exist=true)
      let _ = @fs.rename(old, new)
      @index.rename_node(h.db, base, old, new)
      let all = @index.search(h.db, mk_opts("", "", "", 0L, 0L, 0))
      let depths : Map[String, Int32] = Map([])
      for r in all {
        depths.set(r.rel_path, r.depth)
      }
      assert_eq(depths.get("nest/a"), Some(2))
      assert_eq(depths.get("nest/a/deep"), Some(3))
      assert_eq(depths.get("nest/a/deep/leaf.md"), Some(4))
      @index.close(h)
    }
  }
}

///|
// 回归：改扩展名的 rename 必须同步 ext 列
//
// 旧实现只 UPDATE path/depth，ext 是独立列 → a.md 改名为 a.txt 后 ext 仍是
// "md"：`search --ext txt` 漏命中、`--ext md` 命中一个已不存在的文件名。
async test "rename_node: 改扩展名后 ext 同步更新" {
  let base = setup_base("index-test-rename-ext")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/a.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let old = base + "/a.md"
      let new = base + "/a.txt"
      let _ = @fs.rename(old, new)
      @index.rename_node(h.db, base, old, new)
      let by_txt = @index.search(h.db, mk_opts("", "file", "txt", 0L, 0L, 10))
      assert_true(by_txt.length() == 1)
      assert_true(by_txt[0].rel_path == "a.txt")
      assert_true(by_txt[0].ext == "txt")
      // 旧扩展名不得再命中（ext 已随路径迁移）
      assert_true(
        @index.search(h.db, mk_opts("", "file", "md", 0L, 0L, 10)).length() == 0,
      )
      @index.close(h)
    }
  }
}

///|
// 回归：ensure_fts 返回的能力必须与 fts_searchable 的探测结论一致
// 原实现在探测出「不可用(2)」后重建表却不重置缓存 → ensure_fts 返回
// FtsFull，而 fts_searchable 恒为 false，倒排写入全程被静默跳过。
// 注：本机 native 运行库未编译 FTS5（no such module: fts5），因此这里断言
// 「能力返回 == 探测结论」这一契约，在支持 FTS5 的运行时同样能捕获该缺陷。
async test "ensure_fts: 能力返回与探测结论一致" {
  let db = @sqlite.Database::open(":memory:").unwrap()
  defer db.close()
  @index.init_schema(db)
  // 构造旧结构，并让探测缓存落到「不可用」
  let _ = db.exec("DROP TABLE fs_fts")
  let _ = db.exec(
    "CREATE VIRTUAL TABLE fs_fts USING fts5(path, name, rel_path)",
  )
  @index.fts_cap_reset()
  assert_false(@index.fts_searchable(db))
  let mode = @index.ensure_fts(db)
  let searchable = @index.fts_searchable(db)
  match mode {
    @index.FtsFull => assert_true(searchable)
    @index.FtsDisabled => assert_false(searchable)
  }
}

///|
/// ARCH-03：flush_budget 分片提交——预算条数执行+COMMIT，剩余保留批中，
/// 下轮继续；全部到库后与整批 flush 语义一致
async test "batch: flush_budget 分片提交（预算上界 + 余量续跑）" {
  let base = setup_base("index-test-batch-budget")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/seed.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let before = @index.node_count(h.db)
      let b = @index.BatchIndex::with_limit(h, max_batch=512)
      // 投 5 个不同路径
      for i in 0..<5 {
        let p = base + "/f" + i.to_string() + ".md"
        @fs.write_file(p, "x")
        b.push(@watch.FsEvent::new(@config.EventType::Create, p, false, 0, 1))
      }
      assert_true(b.pending_count() == 5)
      // 预算 2：本次只执行 2 条并提交，剩余 3 条留在批中
      let did = b.flush_budget(2)
      assert_true(did == 2)
      assert_true(b.pending_count() == 3)
      assert_true(@index.node_count(h.db) == before + 2L)
      // 续跑：预算 2 再提交 2 条
      let did2 = b.flush_budget(2)
      assert_true(did2 == 2)
      assert_true(b.pending_count() == 1)
      // 收尾：flush 全量提交剩余 1 条，最终与整批语义一致（5 行全入库）
      b.flush()
      assert_true(b.pending_count() == 0)
      assert_true(@index.node_count(h.db) == before + 5L)
      let hit = @index.search(h.db, mk_opts("f4.md", "", "", 0L, 0L, 0))
      assert_true(hit.length() == 1)
      @index.close(h)
    }
  }
}

///|
/// ARCH-04：batcher 入口的索引语义排除——exclude/防自噬路径被 push 拒绝，
/// 不进批量事务；非排除路径正常入库
async test "batch: filter 入口排除 exclude 路径（ARCH-04）" {
  let base = setup_base("index-test-batch-filter")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/seed.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let before = @index.node_count(h.db)
      let sf = @watch.SourceFilter::new(db_path=h.db_path, excludes=[
        "**/build-out/**",
      ])
      let b = @index.BatchIndex::with_filter(h, filter=sf, max_batch=512)
      // exclude 命中 → 被入口拒绝，不入库（父目录故意不创建：事件由真实
      // 文件系统变更产生，push 层判定不依赖文件存在）
      let p1 = base + "/build-out/artifact.o"
      b.push(@watch.FsEvent::new(@config.EventType::Create, p1, false, 0, 1))
      // 防自噬：db 本体事件被拒绝
      b.push(
        @watch.FsEvent::new(
          @config.EventType::Modify,
          h.db_path + "-wal",
          false,
          0,
          1,
        ),
      )
      // 正常路径 → 入库
      let p2 = base + "/keep.md"
      @fs.write_file(p2, "x")
      b.push(@watch.FsEvent::new(@config.EventType::Create, p2, false, 0, 1))
      b.flush()
      assert_true(@index.node_count(h.db) == before + 1L)
      let hit = @index.search(h.db, mk_opts("keep.md", "", "", 0L, 0L, 0))
      assert_true(hit.length() == 1)
      @index.close(h)
    }
  }
}

///|
/// ARCH-04：rejects_self 只判防自噬（watch 层专用）——exclude/内置段不再
/// 在源头拦截，规则可见事件集不受索引配置影响
test "source_filter: rejects_self 仅防自噬（ARCH-04 拆分）" {
  let sf = @watch.SourceFilter::new(db_path="/w/.mcp-watch-index.db", excludes=[
    "**/build/**",
  ])
  // 防自噬命中
  assert_true(sf.rejects_self("/w/.mcp-watch-index.db"))
  assert_true(sf.rejects_self("/w/.mcp-watch-index.db-wal"))
  // exclude / 内置段不再属于源头判定
  assert_false(sf.rejects_self("/w/build/artifact.o"))
  assert_false(sf.rejects_self("/w/.git/config"))
  // 全量 rejects 仍拦截（索引旁路口径）
  assert_true(sf.rejects("/w/build/artifact.o"))
  assert_true(sf.rejects("/w/.git/config"))
  // 未启用时两者均放行
  let off = @watch.SourceFilter::inactive()
  assert_false(off.rejects_self("/x/any"))
  assert_false(off.rejects("/x/any"))
}

///|
/// OPS-05：停机水位补扫——水位之后的变更节点被同步入库，水位前未变更节点
/// 不产生写放大；补扫不产生重复节点（幂等 upsert）
async test "rescan: incremental_rescan 按 mtime 水位补扫（OPS-05）" {
  let base = setup_base("index-test-rescan")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/old.md", "old")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let before = @index.node_count(h.db)
      // 模拟停机窗口内的变更：新文件 + 旧文件内容重写（mtime 刷新）
      @fs.write_file(base + "/new.md", "new")
      @fs.write_file(base + "/old.md", "rewritten")
      // 以「刚写入文件的 mtime + 1」作为当前时刻基准（不依赖时钟包导入）
      let now_sec = match @index.stat_path(base + "/new.md") {
        Some(i) => i.mtime + 1L
        None => abort("stat failed")
      }
      // 补扫：水位 = 全量建库前的时刻（宽水位确保命中；真实场景取心跳）
      let r = @index.incremental_rescan(
        h.db,
        base,
        h.cfg,
        h.db_path,
        now_sec - 600L,
      )
      assert_true(r.files >= 2L)
      // 成批事务契约：补扫必须真的开了事务并提交（缺 BEGIN 时 COMMIT 恒失败）
      assert_true(r.commits >= 1L)
      // 幂等：节点数不翻倍，且新内容可检索
      assert_true(@index.node_count(h.db) == before + 1L)
      let hit = @index.search(h.db, mk_opts("new.md", "", "", 0L, 0L, 0))
      assert_true(hit.length() == 1)
      // 未来水位：全部节点早于水位 → 零写入
      let r2 = @index.incremental_rescan(
        h.db,
        base,
        h.cfg,
        h.db_path,
        now_sec + 600L,
      )
      assert_true(r2.files == 0L && r2.dirs == 0L)
      // 空扫也要把事务收干净（BEGIN → COMMIT，不留悬挂事务）
      assert_true(r2.commits == 1L)
      @index.close(h)
    }
  }
}

///|
/// include 白名单回归（本次巡检修复）：`include: ["**/*.md"]` 只筛文件，
/// 不得把子目录连整棵子树一起剪掉——否则子目录里的 .md 静默不入索引，
/// `--type dir` 也恒空（USAGE §3.2.1 承诺的是「glob 白名单」筛内容不筛容器）。
async test "include: 白名单只筛文件，不剪目录子树" {
  let base = setup_base("index-test-include")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  let _ = @fs.mkdir(base + "/sub", recursive=true, allow_exist=true)
  @fs.write_file(base + "/keep.md", "x")
  @fs.write_file(base + "/sub/deep.md", "x")
  @fs.write_file(base + "/skip.txt", "x")
  let cfg : @config.IndexConfig = {
    ..enabled_cfg(),
    include_glob: ["**/*.md"],
  }
  match @index.open_index(base, cfg, true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      let md = @index.search(h.db, mk_opts("", "file", "md", 0L, 0L, 0))
      // 根下 keep.md + 子目录 sub/deep.md 都必须在（修复前 sub/deep.md 丢失）
      assert_true(md.length() == 2)
      let txt = @index.search(h.db, mk_opts("", "file", "txt", 0L, 0L, 0))
      assert_true(txt.length() == 0)
      let dirs = @index.search(h.db, mk_opts("", "dir", "", 0L, 0L, 0))
      assert_true(dirs.length() == 1)
      assert_true(dirs[0].rel_path == "sub")
      @index.close(h)
    }
  }
}

///|
/// LIKE 通配符回归（本次巡检修复）：关键词 `_` / `%` 必须按字面匹配，
/// 不得被 SQL LIKE 当通配符（修复前搜 `_` 命中全库）。
async test "search: keyword 含 _ / % 按字面匹配，不通配全库" {
  let base = setup_base("index-test-like-literal")
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/alpha.md", "x")
  @fs.write_file(base + "/beta.md", "x")
  @fs.write_file(base + "/with_underscore.md", "x")
  match @index.open_index(base, enabled_cfg(), true) {
    Err(_) => assert_true(false)
    Ok(h) => {
      // 只有 with_underscore.md 含字面下划线
      let us = @index.search(h.db, mk_opts("_", "", "", 0L, 0L, 0))
      assert_true(us.length() == 1)
      assert_true(us[0].rel_path == "with_underscore.md")
      // 没有路径含字面 `%`：修复前会命中全部 3 条
      let pct = @index.search(h.db, mk_opts("%", "", "", 0L, 0L, 0))
      assert_true(pct.length() == 0)
      // 字面量词仍正常命中
      let alpha = @index.search(h.db, mk_opts("alpha", "", "", 0L, 0L, 0))
      assert_true(alpha.length() == 1)
      @index.close(h)
    }
  }
}
