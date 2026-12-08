# 流音 · Liuyin

一个面向 iPhone 和 Mac 的多音源纯音频播放器。作者：**jake**。

使用原生 SwiftUI 与 Liquid Glass，支持 B 站、网易云音乐、互联网电台、WebDAV NAS 和本机音频。无需自建服务，无第三方包依赖。最低系统为 iOS / macOS 26，当前验证使用 Xcode 27.2。

## 功能

- B 站官方网页登录、视频搜索、收藏夹同步及显示选择，仅提取并播放独立音轨。
- 网易云官方网页登录、歌曲与专辑搜索、每日推荐、歌单读取；按当前账号可用权限播放，试听会明确标注。
- 本机混合歌单与跨音源队列，支持单曲循环、列表循环、随机播放和队列删除。从歌单、专辑或收藏夹中点歌可连续播放整份列表。
- 网易云 / LRCLIB 歌词、翻译、LRC 导入、逐行同步与点句跳转。
- 互联网电台、WebDAV NAS、从系统文件选择器导入音频；已挂载的 SMB 共享及云盘可通过系统文件入口访问。
- B 站自动/手动音质选择、iPhone 蜂窝播放、媒体控制与后台音频配置。
- 自定义背景。Mac 点击左下角头像打开“外观与账号”弹出面板；iPhone 使用顶部账号入口。

Apple Music 音源和 AMLL 逐字歌词暂未接入。搜索当前显示前 20 项；本机歌单、背景和导入音频不跨设备同步。第三方内容的账号权益、版权及地区限制由来源平台决定。

## 在 Mac 运行

安装完整 Xcode，完成首次启动配置，在项目根目录执行：

```sh
./scripts/build-mac.sh
open 'build/流音.app'
```

脚本生成本地临时签名的 Release 应用。也可以打开 `Liuyin.xcodeproj`，选择 `Liuyin` scheme 和 My Mac 运行。非默认安装位置可设置 `DEVELOPER_DIR`。

## 在 iPhone 运行

1. 将 `Config/Signing.local.xcconfig.example` 复制为 `Config/Signing.local.xcconfig`。
2. 在本地配置中填写自己的 Apple Team ID。独立安装时，在 Xcode 中设置自己的唯一 Bundle Identifier。
3. 打开 `Liuyin.xcodeproj`，选择 `Liuyin` scheme 和自己的 iPhone，按 Xcode 提示完成签名、设备信任和开发者模式设置，再运行。

本地签名配置已被 Git 忽略。个人签名的有效期和可用能力以 Apple 的账号规则为准。

内部 Swift 模块名 `BiliAudio` / `BiliCore`、兼容用的本地存储和钥匙串标识沿用历史名称，以保持已有资料库兼容；应用对外名称为“流音”。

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
