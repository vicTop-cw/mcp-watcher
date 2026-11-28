// watch · 源头过滤回归网（A 组优化 ①）
//
// 关键约束：源头过滤必须是入库层语义的**子集**——宁可放过、不可错杀。
// 因此这里逐条固定「哪些丢、哪些必须放行」，防止后续为省 CPU 而扩大
// 过滤面导致索引结果与全量建库不一致。

///|
test "source_filter: 未启用时全部放行（保持旧行为）" {
  let f = @watch.SourceFilter::inactive()
  assert_false(f.rejects("C:/work/node_modules/a.js"))
  assert_false(f.rejects("C:/work/.mcp-watch-index.db"))
}

///|
test "source_filter: 内置排除目录名作为中间段命中" {
  let f = @watch.SourceFilter::new(db_path="C:/work/.mcp-watch-index.db", excludes=[])
  assert_true(f.rejects("C:/work/node_modules/pkg/index.js"))
  assert_true(f.rejects("C:/work/.git/HEAD"))
  assert_true(f.rejects("C:/work/temp/cache.bin"))
  assert_true(f.rejects("C:/work/.mcp-watcher-trash/1/x.tmp"))
  // 反斜杠路径同样命中（事件源可能是 Windows 原生分隔符）
  assert_true(f.rejects("C:\\work\\node_modules\\pkg\\index.js"))
}

///|
test "source_filter: 末段同名不在此过滤（交给入库层按 is_dir 判）" {
  let f = @watch.SourceFilter::new(db_path="C:/work/.mcp-watch-index.db", excludes=[])
  // 恰好叫 temp 的普通文件，入库层会正常索引，源头不得错杀
  assert_false(f.rejects("C:/work/temp"))
  assert_false(f.rejects("C:/work/sub/node_modules"))
  // 普通业务路径一律放行
  assert_false(f.rejects("C:/work/src/main.rs"))
  assert_false(f.rejects("C:/work/templates/index.html"))
}

///|
test "source_filter: 索引库自噬（本体 + WAL/SHM）" {
  let f = @watch.SourceFilter::new(db_path="C:/work/.mcp-watch-index.db", excludes=[])
  assert_true(f.rejects("C:/work/.mcp-watch-index.db"))
  assert_true(f.rejects("C:/work/.mcp-watch-index.db-wal"))
  assert_true(f.rejects("C:/work/.mcp-watch-index.db-shm"))
  assert_false(f.rejects("C:/work/.mcp-watch-index.db.bak"))
}

///|
test "source_filter: 配置 exclude glob 生效且不误伤兄弟路径" {
  let f = @watch.SourceFilter::new(db_path="C:/work/.mcp-watch-index.db", excludes=[
    "**/_build/**",
  ])
  assert_true(f.rejects("C:/work/_build/native/debug/x.o"))
  assert_false(f.rejects("C:/work/build/x.o"))
  assert_false(f.rejects("C:/work/src/_build_helper/x.txt"))
}
