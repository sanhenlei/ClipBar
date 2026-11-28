# ClipBar

macOS 剪贴板历史 + 常用内容收藏工具。纯 Swift（SwiftUI + AppKit），状态栏常驻，使用 [Sparkle 2](https://sparkle-project.org) 实现自动更新。

## 安装

从 [Releases](https://github.com/sanhenlei/ClipBar/releases/latest) 下载 `ClipBar.dmg`，拖入 Applications 即可。应用为 ad-hoc 签名（无开发者证书），首次打开若被 Gatekeeper 拦截，右键 → 打开一次即可；后续更新通过应用菜单「检查更新」自动完成。

## 功能

### 剪贴板历史
- 后台自动记录复制过的文本 / 图片（0.5s 轮询，上限可设 10–500 条）
- 类型筛选（全部 / 文字 / 图片）、关键词搜索
- 一键复制、收藏到收藏页、图片预览大图、单条删除

### 主界面（三栏同屏）
- 左：收藏分类树；中：收藏内容；右：剪贴板历史栏（300pt 宽，可点按钮收起）
- 收藏与历史同屏，历史 ★ 收藏时默认落到当前选中分类

### 收藏
- 多级分类树：新建 / 重命名 / 删除 / 拖拽移动，分类搜索
- 三种条目：
  - **文本**：标题 + 内容，点击卡片复制
  - **图片**：缩略图预览，点击复制图片
  - **服务器账号**：名称 / IP / 用户 / 密码，逐字段点击复制，密码默认遮蔽、可点眼睛显示
- 条目置顶、拖拽重排、跨分类移动
- 数据与 uTools 插件 `clip-favs-data.json` 同 schema，可直接导入 / 导出互通

### 窗口与交互
- 全局热键呼出 / 隐藏面板（默认 ⌘⇧V，可自定义录制）
- 固定模式：悬浮置顶；取消固定：普通层级可被遮挡，热键唤出时自动置前
- ⌘W 关闭窗口不退出程序；状态栏图标随时唤回
- 设置：热键、历史条数、分类文字大小、卡片文字大小（即时生效）

## 技术说明

| 文件 | 职责 |
|---|---|
| `Sources/ClipBar/ClipBar.swift` | App 入口（accessory 无 Dock 图标）、NSPanel 悬浮面板、Carbon 全局热键、状态栏菜单、⌘W 监听 |
| `Sources/ClipBar/History.swift` | 剪贴板监控（NSPasteboard changeCount 轮询）+ 历史数据（UserDefaults 持久化）+ 历史页 UI |
| `Sources/ClipBar/Store.swift` | 收藏数据层：分类树、条目 CRUD、排序、导入导出（JSON 文件持久化，兼容 uTools） |
| `Sources/ClipBar/FavoritesView.swift` | 收藏页 UI：分类树、卡片、凭据组、拖放重排 |
| `Sources/ClipBar/FavDialogs.swift` | 新建 / 编辑弹窗（文本、服务器账号、图片） |
| `Sources/ClipBar/SettingsSheet.swift` | 设置面板 |
| `Sources/ClipBar/Common.swift` | 剪贴板写入、日期格式化、热键辅助等工具 |

- 最低系统：macOS 13+
- 构建：`scripts/make-app.sh`（release 构建 + 更新 `ClipBar.app`；Info.plist / 图标为包内静态资源）
- 打包 DMG：`scripts/make-dmg.sh`
- 自动更新：Sparkle 2（SPM 引入）；发版只需打 tag（`v2.2`），GitHub Actions 自动构建、EdDSA 签名、生成 appcast 并发布 Release

## 已知限制

- 服务器密码明文存储在本地 JSON（与 uTools 数据格式保持兼容的代价），勿把导出文件提交到公开仓库
- 历史图片条目无法按关键词搜索（存储为 base64）
- 剪贴板监控无法区分来源应用，密码管理器复制的密码也会进历史

## 后续方向（建议）

- 忽略指定应用（如密码管理器）的复制记录
- 收藏 + 历史全局统一搜索

## License

[MIT](LICENSE)
