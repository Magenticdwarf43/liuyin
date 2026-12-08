# 流音 · Liuyin

一个面向 iPhone 和 Mac 的多音源纯音频播放器。

使用原生 SwiftUI 与 Liquid Glass，支持 B 站、网易云音乐、互联网电台、WebDAV NAS 和本机音频。无需自建服务，无第三方包依赖。最低系统为 iOS / macOS 26，当前验证使用 Xcode 27.2。

## 功能

- B 站官方网页登录、视频搜索、收藏夹同步及显示选择，仅提取并播放独立音轨。
- 网易云官方网页登录、歌曲与专辑搜索、每日推荐、歌单读取；按当前账号可用权限播放，试听会明确标注。
- 本机混合歌单与跨音源队列，支持单曲循环、列表循环、随机播放和队列删除。从歌单、专辑或收藏夹中点歌可连续播放整份列表。
- 网易云 / LRCLIB 歌词、翻译、LRC 导入、逐行同步与点句跳转。
- 互联网电台、WebDAV NAS、从系统文件选择器导入音频；已挂载的 SMB 共享及云盘可通过系统文件入口访问。
- B 站自动/手动音质选择、iPhone 蜂窝播放、媒体控制与后台音频配置。
- 自定义背景。Mac 点击左下角头像打开“外观与账号”弹出面板；iPhone 使用顶部账号入口。


## 安装

应用安装后的名称为 **流音**，最低需要 macOS 26 或 iOS 26。更新已有 BiliAudio 时保留应用标识，可继续使用原有资料库和登录信息；更新后系统可能重新询问钥匙串访问权限。

| 文件 | 用途 |
| --- | --- |
| `Liuyin-0.1.0-macOS-universal.dmg` | Mac 安装包，支持 Apple Silicon 与 Intel |
| `Liuyin-0.1.0-iOS-personal.ipa` | 个人开发签名的 iPhone 安装包，仅适用于签名配置允许的设备 |
| `Liuyin-source-0.1.0.zip` | 已排除个人配置的源码包，用于自行构建或上传 GitHub |

### Mac

1. 打开 DMG，将 **流音.app** 拖入 **Applications**。
2. 当前包使用本地临时签名，尚未经过 Apple 公证。若 macOS 拦截首次打开，确认文件来源后，在“系统设置 → 隐私与安全性”按提示允许打开。

每份包附有 SHA-256 校验文件，可在文件所在目录执行：

```sh
shasum -a 256 -c Liuyin-0.1.0-macOS-universal.dmg.sha256
```

### iPhone：安装已签名 IPA

1. 用数据线连接签名配置中已登记的 iPhone，解锁并信任这台 Mac。
2. 在 Mac 打开 Xcode 的 **Window → Devices and Simulators → Devices**，选中 iPhone，在 **Installed Apps** 下点击 **+** 选择 IPA 安装。也可使用 Apple Configurator 安装。
3. 按手机提示启用“设置 → 隐私与安全性 → 开发者模式”；若要求信任开发者，在“设置 → 通用 → VPN 与设备管理”中确认。
4. 打开“流音”。

若安装工具只接受 `.app`，可用 macOS 归档工具解压 IPA，再选择 `Payload/流音.app`；命令行解压请使用 `ditto -x -k` 保留中文文件名与执行权限。

IPA 不能在 iPhone“文件”中点开直接安装。个人签名包只能在其描述文件允许的设备上使用；免费 Personal Team 的签名通常约 7 天，到期需重新签名并安装。具体有效期见随包说明。其他用户需使用自己的 Apple 账号重新构建签名。

**个人签名 IPA 内含 Apple 要求的开发者证书、团队和设备注册信息，仅供私下保存，不要上传公开 GitHub。** 当前未提供 App Store / TestFlight 分发。

### 从源码构建

Mac：安装完整 Xcode，完成首次启动配置，在项目根目录执行：

```sh
./scripts/build-mac.sh
open 'build/流音.app'
```

脚本生成当前 Mac 架构的临时签名 Release 应用。也可以打开 `Liuyin.xcodeproj`，选择 `Liuyin` scheme 和 My Mac 运行。非默认安装位置可设置 `DEVELOPER_DIR`。

iPhone：

1. 将 `Config/Signing.local.xcconfig.example` 复制为 `Config/Signing.local.xcconfig`。
2. 在本地配置中填写自己的 Apple Team ID。首次独立安装时，在 Xcode 中设置自己的唯一 Bundle Identifier；已有安装的更新需沿用其 Bundle Identifier。
3. 打开 `Liuyin.xcodeproj`，选择 `Liuyin` scheme 和自己的 iPhone，按 Xcode 提示完成签名、设备信任和开发者模式设置，再运行。

本地签名配置已被 Git 忽略。个人签名的有效期和可用能力以 Apple 的账号规则为准。



## 验证

```sh
swift test --scratch-path .build/testing
```

联网集成检查需显式开启，会访问公开的来源平台接口和电台：

```sh
BILIAUDIO_LIVE_TESTS=1 BILIAUDIO_NETEASE_LIVE_TESTS=1 \
BILIAUDIO_NETEASE_PLAYLIST_LIVE_TESTS=1 BILIAUDIO_RADIO_LIVE_TESTS=1 \
swift test --scratch-path .build/testing
```

测试中的账号、密码和地址为合成样例或公开测试内容，不需要上传个人 Cookie。高刷新率由设备和系统调度决定，尚未验证稳定 120 FPS。

## 数据与源码发布

登录会话及 NAS 密码保存在本机 Keychain；本机设置、歌单和背景存放在应用支持目录。详情见 [隐私与本地数据](docs/PRIVACY.md)。

提交源码后可执行：

```sh
./scripts/package-source.sh
```

输出 `dist/Liuyin-source-0.1.0.zip` 和 SHA-256 校验文件。归档不含 Git 历史、个人签名配置、证书、日志、构建产物、用户资料库或内部实测笔记。上传 GitHub 时，将这个包解压后的项目文件作为新仓库的首次提交；不要把本地运行目录或旧仓库历史一起上传。详见 [发布说明](docs/RELEASE.md)。

## 作者与许可

作者：jake。开源许可证尚未指定。
