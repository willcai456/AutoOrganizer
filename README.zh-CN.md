# Auto Organizer（自动整理）

[English](README.md) · **简体中文**

**专为在 Mac 上运行 [Emby](https://emby.media) 的用户打造的配套应用。** Auto Organizer 会监视你的下载文件夹，
识别每个下载完成的内容（电影还是剧集、华语 / 外语 / 儿童），按 Emby 能识别的方式改名，再移入对应的 Emby 媒体库。
拿不准的内容会放进「待审核」列表，由你确认。

> **仅支持 Mac。** Auto Organizer 是原生 SwiftUI 应用，需要 macOS 14 或更高版本。适合在一台运行 Emby Server 的 Mac
> （例如作为家庭服务器的 Mac mini）上使用，媒体文件放在本机或外接硬盘上。

它是 **[Media Scout](https://github.com/willcai456/MediaScout)** 的搭档：
**Media Scout 负责找片 → Auto Organizer 负责整理 → Emby 负责播放。** 两个应用也都可以单独使用。

## 功能

- **自动归类。** 片名和分类都能明确识别时，下载完成的内容会自动移入 Emby 的电影或剧集库；其余的进入待审核列表，
  并显示建议结果和判断依据。
- **安全第一。** 每次移动都先完整规划再执行；绝不覆盖已有文件；不碰尚未下载完成的内容；移动过程有日志记录，
  中途中断会在下次启动时报告并回滚。
- **剧集整理更准确。** 新的一集会合并进已有的剧集文件夹，即使文件夹名略有不同也能认出；重复的集数会留待审核，不会被直接丢弃。
- **结合 Emby 判断。** 填写 Emby API 密钥后，会对照片库里已有的内容（包括外文名、原名）来判断。
- **夸克网盘检查（可选）。** 通过 macOS「辅助功能」读取夸克网盘的「来自：分享」文件夹，自动开始下载新的分享。默认为演练模式（只读不下载）。
- **菜单栏应用 + 网页面板。** 在后台按计划运行；家人可以在家里的网络上用手机打开网页，查看状态、处理待审核内容。

## 系统要求

- macOS 14 Sonoma 或更高版本（Apple 芯片或 Intel 均可）
- Emby Server，通常运行在同一台 Mac 上
- 编译需要命令行工具（`xcode-select --install`）
- 可选：夸克网盘 Mac 版；`ffprobe`（`brew install ffmpeg`），用于识别音轨语言

## 安装

```bash
git clone https://github.com/willcai456/AutoOrganizer.git
cd AutoOrganizer
Tools/build_app.sh --install
```

会编译出 `AutoOrganizer.app` 并复制到「应用程序」文件夹。

## 首次启动：选择你的文件夹

应用没有任何预设文件夹。第一次打开时会直接进入 **Settings（设置）**：

1. **Download sources（下载来源）：** 点 **Choose…** 选择夸克网盘的下载文件夹；点 **Add source folder** 添加其他存放
   已下载内容的文件夹（例如 Media Scout 的交接文件夹）。
2. **Emby libraries（Emby 媒体库）：** 为六个媒体库各选一个文件夹（华语 / 外语 / 儿童 × 电影 / 剧集），
   也就是你的 Emby 媒体库所指向的文件夹。
3. 可选：填写 Emby 服务器地址和 API 密钥（Emby → 设置 → 高级 → API 密钥）。
4. 点 **Save（保存）**。所有文件夹都设置好之前，应用不会扫描或移动任何文件。

如需使用夸克检查，还要授予「辅助功能」权限（Settings → Quark → Request Accessibility access）。

安全规则、夸克检查、网页面板和开发说明等详细内容，见 **[详细说明（英文）](docs/GUIDE.md)**。

## 开发

```bash
swift build
Tools/test.sh
```

## 免责声明

Auto Organizer 只会移动和重命名你 Mac 上已有的文件。请确保你有权下载和保存相关影视内容。本项目与 Emby、夸克均无关联。

## 许可证

[MIT](LICENSE)
