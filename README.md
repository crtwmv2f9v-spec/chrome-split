# ChromeSplit

macOS 原生轻量菜单栏分屏工具：一键将 **Google Chrome** 固定在屏幕左端（默认 **40%**，`1024px`），**Antigravity** 及其他所有常规工作 App 自动贴紧 Chrome 右边缘（**60%**，`1536px`）。

## 快捷键与触发方式
- `⌃⌥L`：一键开启分屏（Chrome 放左 + 所有当前常规工作窗口贴右 + 开启后续自动贴靠）；再次按下暂停自动贴靠。
- `⌃⌥R`：一键还原分屏前保存的原始窗口位置与尺寸，并关闭自动贴靠。
- **Alfred 5**：呼出 Alfred 输入 `split`（支持直接回车切换，或 `split snap` / `split restore` / `split 40` / `split 45` / `split 50` / `split 60` / `split off`）。
- **命令行**：`chrome-split [toggle|snap|on|off|restore|ratio:0.40|status]`
- **菜单栏**：鼠标移到屏幕顶部呼出菜单栏，点击分屏图标可切换比例、开关「跟随手动拖宽 Chrome」、管理忽略 App 列表。

## 首次使用权限
首次触发 `⌃⌥L` 时，macOS 会弹出「辅助功能」权限提示：点击打开系统设置，勾选 **ChromeSplit** 即可自动生效，之后开机自启无需再操作。
