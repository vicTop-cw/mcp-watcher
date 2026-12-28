// ============================================================================
// cmd/main · rebuild 子命令回归锁
//
// 回归：`rebuild <dir> --db X` 必须重建 X。旧实现只把 --db 用于「存在性检查 +
// 备份」，真正 open_index 时仍传 cfg.index（配置里的 db_path），于是备份的是
// X、重建的却是配置库：X 一字未动，配置库被新建/重建，回滚点与实际写入
// 目标对不上（与 USAGE §4.7「--db 显式优先于配置 db_path」相反）。
// ============================================================================

///|
async test "rebuild: --db 覆盖时重建指定库，不触碰配置库" {
  let cwd = @env.current_dir().unwrap()
  let base = cwd + "/tests/.p3-rebuild-db-override"
  let _ = @fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () }
  let _ = @fs.mkdir(base, recursive=true, allow_exist=true)
  defer (@fs.rmdir(base, recursive=true, allow_missing=true) catch { _ => () })
  @fs.write_file(base + "/note.md", "x")
  let custom_db = base + "/custom.db"
  let configured_db = base + "/configured.db"
  let cfg_json = "{\"schema_version\":1,\"watch_id\":\"rebuild-lock\",\"watch_dir\":\"" +
    base.replace_all(old="\\", new="/") +
    "\",\"rules\":[],\"index\":{\"enabled\":true,\"db_path\":\"" +
    configured_db.replace_all(old="\\", new="/") +
    "\"}}"
  @fs.write_file(base + "/.mcp-watch.json", cfg_json)
  let cfg = match @config.Config::from_json(cfg_json) {
    Err(_) => {
      assert_true(false)
      return
    }
    Ok(c) => c
  }
  // 先用 `--db` 指向的库建一次索引（模拟「要重建的库已存在」的前置状态），
  // 配置里的 db_path 保持 untouched（configured_db 应始终不存在）。
  let custom_cfg : @config.IndexConfig = { ..cfg.index, db_path: custom_db, }
  match @index.open_index(base, custom_cfg, false) {
    Err(_) => {
      assert_true(false)
      return
    }
    Ok(h) => @index.close(h)
  }
  assert_true(file_exists(custom_db))
  assert_false(file_exists(configured_db))
  // 执行 `rebuild <dir> --db <custom>`
  let code = cmd_rebuild(
    parse_args(["main.exe", "rebuild", base, "--db", custom_db]),
  )
  assert_eq(code, 0)
  // 被重建的必须是 --db 指定的库（备份点也在它旁边）
  assert_true(file_exists(custom_db + ".bak"))
  // 配置库不得被本次操作创建/重建
  assert_false(file_exists(configured_db))
}
