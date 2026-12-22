<p align="center">
  <img src="app/assets/brand/mark@2x.png" width="84" height="84" alt="Overhop Logo">
</p>

<h1 align="center">Overhop</h1>

<p align="center">
  <b>局域网「会话式」文件与消息互传工具（Windows / Android）</b><br>
  设备即长期会话，文件即消息 —— 零账号、零云端、零中转，同一局域网开箱直传。
</p>

<p align="center">
  A fast, local-first LAN file & message transfer app for Windows and Android.<br>
  Built around long-lived per-device conversations instead of one-shot file drops — self-hosted protocol, no account, no cloud, no relay.
</p>

> **项目定位**：个人自用与持续打磨的工具，不承诺固定路线图；issue 与 PR 可能不会及时处理。
> **关于仓库名**：仓库地址与底层包名/协议仍保留 `lanlink`（`io.github.kk339.lanlink` / `lanlink/v1`），用于保证旧版无缝覆盖升级、本地数据零迁移与跨版本互通；对外产品名称已统一为 **Overhop**。
> **仅需使用、不阅读代码**：见 [「下载即用」](#下载即用)。

---

## 界面预览

<p align="center">
  <img src="docs/screenshots/desktop-conversation.png" width="860" alt="Overhop 桌面版（浅色）：三栏会话与图文文件传输">
</p>

<p align="center">
  <img src="docs/screenshots/mobile-devices.png" width="250" alt="Overhop 手机版：新图标顶栏、扫一扫与附近在线设备">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshots/mobile-conversation.png" width="250" alt="Overhop 手机版：沉浸会话页与两行快捷输入栏">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshots/mobile-files.png" width="250" alt="Overhop 手机版：精简最近文件与七分类视图">
</p>

<p align="center">
  <img src="docs/screenshots/desktop-settings.png" width="860" alt="Overhop 桌面版（深色）：外观、传输网络与后台托盘通知设置">
</p>

<p align="center"><sub>截图均取自当前版本真实界面（演示设备名、局域网 IP 与文件名为脱敏假数据）。</sub></p>

---

## 它是什么 / 不是什么

| 是 | 不是 |
|---|---|
| 同一局域网内、自己多台设备之间的高速点对点直传 | 公网远程传输或跨路由器穿透中转 |
| 设备 → 长期会话，文件/文字 → 可回溯消息 | 发完即焚的一次性「选文件发送」工具 |
| 自有传输协议、自签证书、数据完全留在本地 | 依赖任何账号、云盘、谷歌框架或第三方服务器 |
| Windows 桌面端 + Android 移动端（附纯 Dart CLI） | macOS / Linux / iOS（尚未构建对应原生壳） |

---

## 核心特性

### 传输引擎 v2
- **单文件、多选聚合与整文件夹**：保留完整子目录结构；多选文件在收发两端均聚合成单条多附件消息
- **长连接复用 + 3 路受控并发**：会话级 HTTP Keep-Alive 连接池，批量传图/文件夹避免反复握手与串行排队
- **大文件断点续传**：接收端使用私有分片暂存目录（不污染公共下载目录），断线重发时自动协商已收偏移续传，落盘前在后台 Isolate 完成整文件 SHA-256 校验
- **双向实时进度与中途取消**：发送端与接收端均实时展示进度条、速率、剩余时间与批次进度；接收端发现传错文件可当场一键「取消」
- **免确认总开关 & 离线队列**：开启接收模式后自动落盘，不逐条弹窗打扰；对方离线时消息自动排队，上线后可一键重试

### 设备发现与扫码秒连
- **局域网自动发现**：同时使用组播与广播探测同一 Wi-Fi 下的在线设备
- **内置零谷歌依赖「扫一扫」秒连**：桌面端/手机端均可展示本机 `overhop://` 连接二维码（纯 Dart 编码），Android 原生 `Camera2` + `ZXing` 扫码直连并自动进入会话，国产手机无需 GMS 开箱即用
- **手动 IP 持久连接**：在路由器隔离或广播受限的网络下，可手动添加 IP / 粘贴连接串并持久保存探测

### 会话、媒体与看图体验
- **设备即会话**：文字、图片、视频、文件、文件夹气泡按时间线归档，支持日期分隔、气泡多选转发/删除、一键定位历史消息
- **应用内全屏看图画廊**：聊天图片、设备相册墙与最近文件均支持全屏沉浸浏览（双指缩放、双击放大、左右滑动翻图、下拉关闭、桌面键盘 `← / → / Esc` 翻页与一键转发/定位）
- **高密度媒体与文件管理**：会话侧「媒体与文件」支持按天分组相册墙与文件筛选；全局「最近文件」支持 7 大类型分类检索与独立归档箱
- **统一交互与深浅主题**：支持跟随系统 / 浅色 / 深色模式与多套强调色，配置持久化

### 平台原生体验
- **Windows**：
  - 原生 Win32 **系统托盘常驻**（关闭窗口最小化到托盘保持在线，右键菜单快捷开关接收模式）
  - 后台收件原生系统通知，点击通知直达对应设备会话
  - 拖拽文件/文件夹到窗口或左侧任意设备行直发、拖出气泡文件到资源管理器
  - 会话内直接 `Ctrl+V` 粘贴剪贴板截图或文件即发
- **Android**：
  - 手机端沉浸式会话页 + 两行快捷输入栏（直出照片 / 文件 / 文件夹）
  - 注册系统「分享」菜单，支持从相册/文件管理器分享文件至指定设备
  - 前台保活服务与后台收件系统通知（点击通知直达发送方会话）
  - 收到文件自动导出至公共目录 `Download/lanlink`

---

## 平台支持

| 平台 | 状态 |
|---|---|
| Windows 10 / 11 x64 | 已验证（含原生托盘、通知、拖出与剪贴板通道） |
| Android 7.0 及以上 | 已验证（含原生 Camera2 扫码、前台服务、通知与 MediaStore 导出） |
| macOS / Linux / iOS | 暂未提供（底层 `core` / `store` / UI 已跨平台解耦，后续可按需接入） |

---

## 下载即用

> **发行包入口**：[**→ 最新 Releases**](https://github.com/kk339/lanlink/releases/latest)
> Windows 解压后运行 `lanlink_app.exe`；Android 直接安装 APK。

### Windows
1. 将压缩包完整解压至任意目录（`lanlink_app.exe` 依赖同目录 `data/` 与 `.dll`，请勿单独移动 exe）。
2. 运行 `lanlink_app.exe`。
3. 首次运行若弹出系统提示：
   - **「Windows 已保护你的电脑」**：点击「更多信息 → 仍要运行」（未购买商业代码签名证书所致）。
   - **防火墙提示**：勾选「专用网络」并允许访问，否则局域网内其他设备无法向本机发送文件。

### Android
1. 安装 APK，若提示「未知来源」允许一次即可。
2. 两端处于同一 Wi-Fi 后自动发现；若路由器拦截组播，可直接用手机首页右上角 **扫一扫** 扫描电脑端二维码秒连。

---

## 从源码编译

### 环境要求

| 组件 | 版本 / 说明 |
|---|---|
| Flutter | **≥ 3.44**（以 `app/pubspec.lock` 为准） |
| Dart | **≥ 3.12** |
| Visual Studio 2022 | 勾选「**使用 C++ 的桌面开发**」工作负载（Windows 构建必需） |
| Windows 开发者模式 | 开启（设置 → 系统 → 开发者选项，插件符号链接必需） |
| JDK 17 | Android Gradle 构建必需 |
| Android SDK | 按 `app/android/app/build.gradle.kts` 配置 |
| 工程路径 | **Release 构建建议放在纯英文无空格路径下**（Dart AOT `gen_snapshot` 对非 ASCII 路径存在兼容问题；Windows 下可用 `subst Z: "<路径>"` 临时映射解决） |

### 构建命令

四个包须并列放置（`app` 相对依赖 `../core` 与 `../store`）：

```bash
# Windows
cd app
flutter pub get
flutter run -d windows
flutter build windows --release         # 产物 → build/windows/x64/runner/Release/

# Android
cd app
flutter pub get
flutter build apk --release             # 产物 → build/app/outputs/flutter-apk/app-release.apk

# 命令行工具
cd cli
dart pub get
dart run bin/lanlink.dart --help        # discover / announce / send / history
```

> **Android 签名说明**：仓库不包含私钥 keystore。若本地存在 `app/android/key.properties` 则使用正式签名，不存在时自动回落到本机 debug 签名（裸克隆可直接编通）。对外长期分发前请自建 keystore 并妥善备份。

### 测试与静态检查

当前全仓共 **1,621 条** 自动化测试（`app` 1,181 / `core` 244 / `store` 184 / `cli` 12）：

```bash
cd core  && dart analyze && dart test
cd store && dart analyze && dart test
cd cli   && dart analyze && dart test
cd app   && dart analyze lib test && flutter test
```

---

## 常见问题

- **两台设备互相看不见**：依次检查 ① 是否处于同一网段；② Windows 防火墙是否放行 `49494`；③ 路由器是否开启「AP 隔离 / 客户端隔离」。若广播受限，直接用手机首页 **扫一扫** 扫电脑端二维码，或在 `+` 菜单里手动填写 IP 连接。
- **`release` 构建报错 `Unable to read file: …app.dill`**：工程路径包含中文或非 ASCII 字符导致 AOT 快照器读取失败；移动到纯英文路径，或在 Windows 下用 `subst` 挂载纯英文盘符后再执行 release 构建。
- **Gradle 内存不足**：`app/android/gradle.properties` 默认 `org.gradle.jvmargs=-Xmx8G`，低内存机器可自行下调为 `-Xmx2G` 或 `-Xmx4G`。
- **端口 `49494` 被占用**：检查 Windows 右下角系统托盘是否已有 `Overhop` 后台常驻实例在运行。

---

## 目录结构

```text
core/    纯 Dart：lanlink/v1 协议帧编解码、组播/广播发现、TLS、长连接复用、断点续传、后台 SHA-256 校验
store/   纯 Dart：SQLite 存储（devices / conversations / messages / files / transfers）、幂等消息 ID、状态机
cli/     纯 Dart：命令行客户端（discover / announce / send / history）
app/     Flutter：桌面三栏 & 手机沉浸双级壳层、Win32 原生托盘/拖出/剪贴板/缩略图、Android 原生 Camera2+ZXing 扫码/前台服务/通知/MediaStore
```

依赖方向严格单向：`app → core + store`，`cli → core + store`，`store → core`；`core` 与 `store` 零 Flutter 依赖。

---

## 协议与安全说明

- 自有协议 `lanlink/v1`（`/api/lanlink/v1`，默认端口 **49494**）：
  - 帧与接口涵盖设备发现、握手（`hello`）、文本发送（`text`）、传输协商（`prepare` 返回 `received` 断点偏移）、断点查询（`GET /resume`）、流式上传（`POST /put?offset=`）、主动取消（`POST /cancel` 及接收端 `409 canceled_by_receiver`）与可选批次收尾信号（`POST /finish`，向旧版静默兼容）。
- 传输链路走 **TLS**；每台设备生成本地自签证书，其 SHA-256 指纹即为设备 ID。主动发送侧采用 TOFU（首次信任 + 指纹固定）。
- **安全边界提示**：本项目面向**自己可控的家庭/个人局域网**，接收端默认信任同网段发送方且默认开启自动接收（`acceptByDefault = true`），不校验客户端证书。**在公共 Wi-Fi、公司/宿舍共享网络环境下，建议在设置或托盘中关闭「接收模式」。**

---

## 已知限制

- 仅支持同一局域网直连，不做公网穿透或云端中转
- 暂不支持 macOS / Linux / iOS 原生客户端
- 「删除消息」仅删除本机记录，不删除磁盘原文件与对端消息
- 仓库不内置 Android 发布签名密钥（详见「从源码编译」）

---

## 代码来源与分工

本项目由人类主导产品方向、交互决策与真机验收，由 AI 编程代理协同完成编码、测试与重构：
- **产品与验收（kk339）**：定义产品边界、筛选交互与视觉方案、在真实 Windows 与 Android 设备上逐轮验收与反馈问题。
- **工程实现（AI 协作）**：早期版本由 DeepSeek（WorkBuddy）奠基，后续 **Overhop** 品牌与视觉重塑、传输引擎 v2（长连接 / 并发 / 断点续传 / 接收端取消）、Windows 原生托盘与双端通知、全屏看图画廊及内置零谷歌扫码等演进由 Antigravity（Gemini）协同完成，并以全仓自动化测试与静态分析兜底。

---

## 许可

本项目基于 [MIT](LICENSE) 许可开源。第三方组件许可证详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 及应用内「关于 → 开源许可」。
