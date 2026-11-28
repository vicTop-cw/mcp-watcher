// watch_util_stubs.c —— mcp-watcher watch 包 native 原生支撑（Windows）
//
// 目的（A 组④：消除空转唤醒）：
// MoonBit 侧 @async.sleep 在本项目的单线程协作式调度下并不能让出 CPU 到
// 操作系统级休眠，实测守护进程在「每 50ms 一轮、每轮仅 2~7 个文件事件」的
// 极轻负载下仍稳定占用 ~75%~100% 单核。这里提供内核级阻塞休眠与单调时钟，
// 让拉取循环在没有事件的窗口里真正挂起线程（CPU 归零），同时用真实毫秒
// 时钟作为去抖到期判定基准，避免虚拟自增 tick 与墙钟漂移。
//
// 说明：阻塞上限由调用方传入（当前 50/200ms），因此同一线程上的其它 async
// 任务最迟一个窗口内仍会被调度，不会退化成原 P0 那种「永不 yield」。

#include <moonbit.h>
#include <windows.h>
#include <stdint.h>

///|
/// 阻塞休眠（内核级，不占 CPU）。
MOONBIT_FFI_EXPORT
void mw_sleep_ms(int32_t ms) {
  if (ms > 0) {
    Sleep((DWORD)ms);
  } else {
    Sleep(0);   // 仅让出时间片，不阻塞
  }
}

///|
/// 单调毫秒时钟（系统启动以来毫秒）。
MOONBIT_FFI_EXPORT
int64_t mw_now_ms(void) {
  return (int64_t)GetTickCount64();
}
