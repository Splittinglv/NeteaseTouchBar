# NeteaseTouchBar

一款面向网易云音乐 macOS 客户端（`com.netease.163music`）的纯原生 Objective-C 一体化 Touch Bar 歌词同步与定向播放控制工具。采用单 `.app` 全内存事件驱动架构与 macOS 原生 `SF Symbols` 矢量图标渲染，切换前台应用时保持全局居中显示实时歌词，并完整保留系统右侧原生 Control Strip 控制栏。

## 功能特性

- **全局居中实时歌词**：基于 MediaRemote 时间锚点与内存平滑插值实时同步当前单行歌词；无歌词、纯音乐或歌曲前奏尚未出词时，自动居中回退显示 `歌名 - 歌手`。
- **原生矢量三联播放控制**：右侧紧邻系统控制栏采用 macOS 原生 `SF Symbols` 矢量渲染 `上一首 / 播放暂停 / 下一首` 圆角分段按钮（远离左侧高频按键区防误触，自动适配 Retina 高清渲染，零外部图片依赖）；通过辅助功能直接触发网易云菜单项，不抢占窗口焦点，也不发送全局媒体键误控浏览器或 Apple Music。
- **状态栏自适应与休眠联动**：顶部菜单栏采用系统模板矢量音符图标（自动适配浅色/深色模式），支持查看实时曲目状态、辅助功能权限就绪状态、一键唤出触控栏及清空重载歌词缓存；支持屏幕休眠自动收起触控栏、唤醒自动恢复。

---

## 架构设计与技术优化

本项目受 [MWXGOD/MAC-TouchBar-MTMR-2](https://github.com/MWXGOD/MAC-TouchBar-MTMR-2) 的产品思路启发，从零以纯原生 Objective-C 重新设计并实现了全部核心模块，重点解决传统“多进程脚本 + 文件轮询”方案的性能与维护痛点：

| 维度 | 传统脚本/双进程方案 | `NeteaseTouchBar` 架构 |
| :--- | :--- | :--- |
| **运行形态与依赖** | 需同时部署前端 App + Python 后台 `LaunchAgent` + 外部 CLI，路径绑定源码目录 | **单体独立 `.app`**，零第三方二进制与图片依赖、零 `LaunchAgent`，可置于 `/Applications` 独立运行 |
| **进程通信与磁盘 I/O** | 依赖高频读写本地临时文件通信（每秒数十次 SSD 读写与日志追加） | **全内存管道直传，零轮询读写磁盘**（仅在新歌首次拉取到有效歌词时写 1 次缓存） |
| **MediaRemote 采集** | 周期性 `fork/exec` 新建子进程轮询快照，且每次重复序列化整张专辑封面 | 单进程事件驱动 `MediaRemoteStream`，实时订阅系统通知 + 跳过封面字段 + 管道断开毫秒级同步销毁 |
| **CPU / GPU 待机功耗** | 多定时器全天候空转，固定周期强制触发视图重绘 | **暂停、未播放或息屏时定时器自动挂起（0% CPU）**；仅在文字或播放状态实际变更时按需更新 |
| **控制链路与权限面** | 混杂辅助功能、全局硬件媒体键注入、`osascript`（需额外 System Events 权限）等多重链路 | **收敛为单一辅助功能定向菜单控制**，最小化系统权限面，杜绝全局按键误触 |

### 核心模块亮点

1. **事件驱动 MediaRemote 管道桥（`Sources/MediaRemoteStream.m`）**
   - 直接订阅 `MRMediaRemoteRegisterForNowPlayingNotifications` 实时捕获切歌与播放速率变化（辅以进程内低频锚点校准，零重复建进程），并在采样阶段剔除 `artworkData` 专辑封面数据；通过 `dispatch_source` 监听标准输入 `EOF`，确保随主进程同步退出。
2. **高容错歌词与合唱匹配引擎（`Sources/LyricsEngine.m`）**
   - 采用无痕 `NSURLSession`（禁用一切本地 Cookie 与磁盘网络缓存）获取 LRC 歌词。
   - 严格区分“网络异常”与“曲目无歌词”：网络超时或断网绝不将空结果 `[]` 写入持久化缓存 `lyrics-cache.json`，并在 20 秒冷却后自动重试。
   - 支持多歌手联合归一化匹配与时长最小误差排序，提升双人/多人合唱及同名 Live/重制版曲目的歌词匹配准确率；自动识别 `纯音乐，请欣赏` 等占位文本并回退显示 `歌名 - 歌手`。
3. **动态私有框架兼容与纯原生矢量 UI（`Sources/NeteaseTouchBarApp.m`）**
   - 全界面基于 `SF Symbols` 矢量符号与 `NSStackView` 构建，无任何第三方专有图标资源。
   - 对 `DFRFoundation` 采用 `dlopen/dlsym` 运行时按需解析，并对系统模态 `NSTouchBar` 接口添加 `respondsToSelector:` 保护，提升跨 macOS 大版本兼容性。

---

## 环境要求

- 配备实体 Touch Bar 的 Apple Silicon Mac（macOS 11.0 及以上）
- 网易云音乐 macOS 客户端（`com.netease.163music`）
- 从源码构建需安装 Xcode Command Line Tools（`clang`）

## 编译与安装

```sh
chmod +x ./Scripts/build.sh
./Scripts/build.sh
ditto ./build/NeteaseTouchBar.app /Applications/NeteaseTouchBar.app
open /Applications/NeteaseTouchBar.app
```

首次启动请在 **系统设置 → 隐私与安全性 → 辅助功能** 中允许 `/Applications/NeteaseTouchBar.app`（若首次授权后按钮未响应，退出并重新打开一次应用即可）。如需开机自启，可在 **系统设置 → 通用 → 登录项与扩展** 中添加 `NeteaseTouchBar`。

## 项目结构

- `Sources/NeteaseTouchBarApp.m`：基于 `SF Symbols` 的系统模态 Touch Bar 视图、状态栏菜单、休眠同步与辅助功能定向控制
- `Sources/LyricsEngine.h` / `Sources/LyricsEngine.m`：网易云搜词匹配、LRC 时间轴解析、无歌词回退与缓存管理
- `Sources/MediaRemoteStream.m` / `Resources/mediaremote-stream.pl`：事件驱动 MediaRemote 播放状态管道桥
- `Scripts/build.sh`：一键编译打包与本地签名脚本
- `Tests/TestLyricsEngine.m`：LRC 解析、无歌词回退、合唱匹配与缓存防污染单元测试

## 运行单元测试

```sh
clang -fobjc-arc -Wall -Wextra -framework Foundation \
  Sources/LyricsEngine.m Tests/TestLyricsEngine.m \
  -o build/test-lyrics && ./build/test-lyrics
```

## 灵感与致谢

- 产品交互灵感参考自 [MWXGOD/MAC-TouchBar-MTMR-2](https://github.com/MWXGOD/MAC-TouchBar-MTMR-2)
- 新版 macOS 下基于系统 `perl` + `DynaLoader` 访问 `MediaRemote.framework` 的技术思路参考自 [ungive/media-control](https://github.com/ungive/media-control) 与 [kirtan-shah/nowplaying-cli](https://github.com/kirtan-shah/nowplaying-cli)

## License

本项目采用 [MIT License](./LICENSE) 开源。
