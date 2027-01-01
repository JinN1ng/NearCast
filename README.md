# NearCast

轻量级、零第三方依赖的 **iPhone → iPad 局域网实时投屏工具**。

- **单端侧载**：仅需在 iPhone 上安装 `NearCast.ipa`，**iPad 无需侧载、无需安装任何 App**，直接使用系统自带 Safari 全屏观看（添加到主屏幕后即成为独立全屏 PWA 应用）。
- **双模式一键切换**：
  - **H.264 高清模式（默认）**：VideoToolbox 硬件编码 → fMP4 → WebSocket → iPadOS Safari `ManagedMediaSource` / MSE 硬件解码，支持 1080p 60fps、低带宽、省电。
  - **MJPEG 极速模式**：零缓冲 HTTP MJPEG 实时流，超低延迟、全版本浏览器兼容。
- **声音同步**：支持在 iPad 网页控制栏一键开启/关闭 iPhone App 系统声音（Web Audio API 实时播放）。
- **免 App Group 设计**：动态识别签名后的 Broadcast Extension Bundle ID，兼容 TrollStore、Sideloadly、SideStore、AltStore 等各种自签/侧载工具。
- **户外无路由器也能用**：开启 iPhone 个人热点给 iPad 连接，App 会自动识别热点 IP，纯局域网直连不消耗蜂窝流量。

## 使用方法

1. 从本仓库的 **Actions** 页面下载最新编译产物 `NearCast-unsigned-ipa` 并解压获得 `NearCast.ipa`。
2. 使用你常用的侧载工具（如 Sideloadly / SideStore / AltStore / 巨魔商店等）将 `NearCast.ipa` 安装到 **iPhone**。
3. 首次打开 iPhone 上的 **NearCast**，允许「本地网络」访问权限。
4. 点击「开始屏幕投屏」→ 在系统弹窗中点击「开始直播」。
5. 用 **iPad** 相机扫描屏幕上的二维码，或在 Safari 中输入显示的地址（如 `http://192.168.x.x:8080`）。
6. （强烈推荐）在 iPad Safari 中点击右上角 **分享 → 添加到主屏幕**，以后点桌面图标即可自动全屏连接！

## 云端自动编译

每次推送到 `main` 分支或手动触发 `Build NearCast IPA` 工作流时，GitHub Actions 会自动在 `macos-latest` 环境下通过 XcodeGen + `xcodebuild` 生成未签名的 `NearCast.ipa`。
