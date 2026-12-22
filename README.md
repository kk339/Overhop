<p align="center">
  <img src="app/assets/brand/mark@2x.png" width="84" height="84" alt="Overhop Logo">
</p>

<h1 align="center">Overhop</h1>

<p align="center">
  <b>局域网「会话式」文件与消息互传工具</b><br>
  设备即长期会话，文件即消息 —— 零账号、零云端、零中转，Windows 与 Android 开箱直传。
</p>

<p align="center">
  A local-first LAN file &amp; message transfer app for Windows and Android.<br>
  Long-lived per-device conversations instead of one-shot file drops — no account, no cloud, no relay.
</p>

<p align="center">
  <a href="#界面预览">界面预览</a> &nbsp;·&nbsp;
  <a href="#核心特性">核心特性</a> &nbsp;·&nbsp;
  <a href="#下载即用">下载即用</a> &nbsp;·&nbsp;
  <a href="#开发者与进阶说明">编译与架构</a>
</p>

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

<p align="center"><sub>演示数据已脱敏，界面均取自当前版本。</sub></p>

---

## 核心特性

- **设备即会话，文件即消息**
  按设备保留完整的图文与文件时间线，而不是发完即忘的一次性弹窗。支持单文件、多选聚合与整文件夹（完整保留目录结构），可随时回溯历史、按类型筛选最近文件、一键定位原消息或批量转发。
- **高速并发与断点续传**
  长连接复用配合多文件受控并发，批量传图与文件夹无需反复握手排队；大文件中断后支持从断点续传，落盘前自动校验完整性；收发双方实时显示进度、速率与剩余时间，接收端传错可随时一键取消。
- **自动发现 + 扫一扫秒连**
  同一 Wi-Fi 下自动发现附近在线设备；在路由器隔离或广播受限的网络下，用手机首页「扫一扫」扫描电脑二维码即可直连进会话（原生内置扫码，无需谷歌服务框架），亦支持手动保存常用 IP。
- **应用内全屏看图画廊**
  聊天图片、设备相册墙与最近文件均支持全屏沉浸浏览，支持双指缩放、双击放大、滑动翻图、下拉关闭以及桌面键盘 `← / → / Esc` 快捷操作。
- **原生级 Windows 桌面体验**
  支持拖拽文件到设备行直发、拖出气泡文件到资源管理器、`Ctrl+V` 直接粘贴剪贴板截图或文件发送；关闭窗口可常驻右下角系统托盘，后台收到消息弹出系统通知，点击直达对应会话。
- **顺手的 Android 移动端体验**
  支持系统「分享」菜单直接发送文件、沉浸式会话页与两行快捷输入栏（照片 / 文件 / 文件夹一步直达）、前台保活与后台收件通知，收到文件自动保存至系统公共下载目录 `Download/lanlink`。
- **深浅双主题与完全本地化**
  支持跟随系统 / 浅色 / 深色模式与多套强调色；所有传输走局域网 TLS 加密直连，不依赖任何云端服务器或账号体系。

---

## 下载即用

前往 [**Releases**](https://github.com/kk339/lanlink/releases/latest) 获取最新预编译包（支持 **Windows 10/11 x64** 与 **Android 7.0+**）：

- **Windows**：完整解压压缩包后运行 `lanlink_app.exe`（请保持 exe 与同目录 `data/` 及 `.dll` 在一起）。首次启动若出现 SmartScreen 或防火墙提示，选择放行「专用网络」即可。
- **Android**：直接安装 APK，首次安装按系统提示允许「未知来源」即可。两端处于同一 Wi-Fi 后自动发现；若未自动出现，点手机首页右上角 **扫一扫** 扫描电脑二维码即可秒连。

> **局域网使用提示**：Overhop 专为自己可控的家庭/个人局域网设计，默认开启自动接收。在公司、宿舍或公共 Wi-Fi 等共享网络环境下，建议在设置或系统托盘中临时关闭「接收模式」。

---

## 开发者与进阶说明

<details>
<summary><b>从源码编译与运行测试</b></summary>

### 环境要求

| 组件 | 说明 |
|---|---|
| Flutter / Dart | Flutter `≥ 3.44`、Dart `≥ 3.12`（以 `app/pubspec.lock` 为准） |
| Visual Studio 2022 | 勾选「使用 C++ 的桌面开发」工作负载（Windows 构建必需） |
| Windows 开发者模式 | 设置 → 系统 → 开发者选项 → 开启（插件符号链接必需） |
| JDK 17 & Android SDK | Android Gradle 构建必需 |
| 工程路径 | Release 构建请放在纯英文无空格路径（Windows 下可用 `subst Z: "<路径>"` 临时映射绕过 AOT 中文路径限制） |

### 常用命令

四个包须并列放置（`app` 通过相对路径依赖 `../core` 与 `../store`）：

```bash
# Windows
cd app && flutter pub get && flutter build windows --release

# Android（无 app/android/key.properties 时自动回落至本机 debug 签名）
cd app && flutter pub get && flutter build apk --release

# 命令行工具
cd cli && dart pub get && dart run bin/lanlink.dart --help

# 全仓静态检查与测试（1,621 条）
cd core  && dart analyze && dart test
cd store && dart analyze && dart test
cd cli   && dart analyze && dart test
cd app   && dart analyze lib test && flutter test
```

### 常见排查
- **设备互相看不见**：确认两端处于同一网段、Windows 防火墙已放行端口 `49494`、路由器未开启 AP 隔离；仍受限时可直接扫码或手动填写 IP 连接。
- **端口 `49494` 被占用**：检查 Windows 右下角系统托盘是否已有 Overhop 后台常驻运行。
- **Gradle 内存不足**：`app/android/gradle.properties` 默认 `org.gradle.jvmargs=-Xmx8G`，低内存机器可下调至 `-Xmx2G` 或 `-Xmx4G`。

</details>

<details>
<summary><b>项目架构、传输协议与兼容说明</b></summary>

### 目录结构

```text
core/    纯 Dart（零 Flutter 依赖）：lanlink/v1 协议、发现层、TLS、长连接池、断点续传、Isolate SHA-256 校验
store/   纯 Dart（零 Flutter 依赖）：SQLite 会话/文件/传输存储、幂等消息 ID、状态机
cli/     纯 Dart：命令行客户端（discover / announce / send / history）
app/     Flutter：桌面三栏 & 手机沉浸双级界面、Win32 原生托盘/拖出/剪贴板/缩略图、Android Camera2+ZXing 扫码/通知/MediaStore
```

单向依赖：`app → core + store`、`cli → core + store`、`store → core`。

### 协议与安全边界
- 自有局域网协议 `lanlink/v1`（`/api/lanlink/v1`，默认端口 `49494`）：支持设备发现、`hello` 握手、`text` 消息、`prepare` 断点偏移协商、`GET /resume` 查询、`POST /put?offset=` 流式续传、`POST /cancel` / `409 canceled_by_receiver` 双向取消，以及向前兼容的 `POST /finish` 批次收尾信号。
- 链路层使用本地自签证书 TLS 加密（SHA-256 指纹作为设备 ID，主动发送侧采用 TOFU 指纹固定）；接收端不校验客户端证书，默认信任同网段发送方。
- 「删除消息」仅清理本机记录，不删除磁盘原文件与对端记录。

### 关于命名兼容
本产品对外名称为 **Overhop**；仓库地址、Android `applicationId`（`io.github.kk339.lanlink`）、本地数据目录与线协议 `lanlink/v1` 保持不变，以确保旧版本无缝覆盖升级、数据零迁移且新旧版本互通。

</details>

---

## 许可

基于 [MIT](LICENSE) 许可开源。第三方依赖许可证见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 及应用内「关于 → 开源许可」。
