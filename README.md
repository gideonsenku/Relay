# Relay

<p align="center">
  <img src="icon.png" width="120" alt="Relay Icon" />
</p>

<p align="center">
  <strong>BoxJS iOS 客户端</strong><br/>
  一个美观、原生的 BoxJS 管理工具
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-iOS_15+-blue" />
  <img src="https://img.shields.io/badge/swift-5.0-orange" />
  <img src="https://img.shields.io/badge/version-1.1.0-green" />
  <img src="https://img.shields.io/badge/license-GPL--2.0-lightgrey" />
</p>

## 功能特性

- **收藏应用** — 图标网格展示收藏的应用，长按进入编辑模式，拖拽排序
- **应用订阅** — 通过地址、粘贴 JSON 或 `relay://import` 链接添加订阅，支持刷新、删除和拖拽排序
- **应用详情** — 卡片式设置页，支持单选、多选、开关、文本、数字等各类设置项，一键保存和运行脚本
- **会话管理** — 创建、切换、关联多组会话，保存和恢复应用数据，支持导入会话
- **AI 助手** — 接入你自己的模型服务（OpenAI 兼容接口 / Anthropic），用自然语言查询和修改 BoxJS 数据、生成和运行脚本；可发送图片和文件、导出文件，写入和运行类操作需要确认，也可以按操作设为总是允许或总是拒绝
- **全局备份** — 一键备份 / 恢复全部数据，支持 JSON 文件导入导出、重命名和查看详情
- **iCloud 同步** — 备份自动存到 iCloud，换设备或重装代理工具后一键恢复；AI 助手配置、工具权限、头像在设备间同步，API Key 走 iCloud 钥匙串，新设备自动填入 BoxJS 地址
- **全局搜索** — 按名称和 ID 实时模糊搜索应用
- **脚本执行与编辑** — 内置 JavaScript 控制台，运行远程或自定义脚本，查看输出与异常
- **数据查看器** — 查询、浏览和编辑 BoxJS 存储的键值数据，支持模糊搜索和应用标签
- **代理环境切换** — 在首页切换 BoxJS 当前使用的代理工具环境
- **壁纸与主题色** — 跟随 BoxJS 中设置的背景图和主题色，浅色 / 深色外观分别适配
- **数据容错** — 订阅和数据里的字段格式不规范时，按网页端的规则宽松解析，不影响其余内容显示
- **偏好设置** — 通知静默、查询提醒、Surge HTTP-API 等选项
- **意见反馈** — 邮件反馈时自动附上运行日志
- **深色模式与 Liquid Glass** — 完整的深色模式；iOS 26+ 使用 Liquid Glass 与系统导航栏的柔和滚动边缘，低版本自动回退

## 支持的代理工具

| 工具 | 状态 |
|------|------|
| Loon | ✅ |
| Surge | ✅ |
| Shadowrocket | ✅ |
| Quantumult X | ✅ |
| Stash | ✅ |

Relay 通过 HTTP 连接代理工具中运行的 BoxJS，欢迎页内置各工具的 BoxJS 安装指引。

## 技术栈

- **UI 框架**: SwiftUI，少量 UIKit 桥接（标签页容器、Quick Look、分享面板等）
- **架构模式**: MVVM + Combine，网络层 async/await
- **网络层**: Moya / Alamofire
- **依赖管理**: Swift Package Manager（Xcode 内置集成）

### 主要依赖

| 依赖 | 用途 |
|------|------|
| [Moya](https://github.com/Moya/Moya) | 网络抽象层 |
| [Alamofire](https://github.com/Alamofire/Alamofire) | HTTP 客户端 |
| [SDWebImageSwiftUI](https://github.com/SDWebImage/SDWebImageSwiftUI) | 图片缓存与加载 |
| [Transmission](https://github.com/nathantannar4/Transmission) | 页面推入与缩放转场 |
| [HighlighterSwift](https://github.com/smittytone/HighlighterSwift) | AI 回复中的代码高亮 |
| [DominantColors](https://github.com/DenDmitriev/DominantColors) | 从壁纸提取主色 |

## 项目结构

```
Relay/
├── Models/            # 数据模型：JSONValue 与宽松解析、BoxDataResp、AppModel、会话、AI 对话
├── Views/             # SwiftUI 视图
│   ├── Home/          # 收藏应用主页、搜索
│   ├── Subscribe/     # 应用订阅
│   ├── Profile/       # 个人中心、备份、偏好设置
│   ├── AppDetail/     # 应用详情、会话、数据查看
│   ├── Assistant/     # AI 助手：对话、历史、设置、工具权限
│   └── Components/    # 共享组件：标签栏、Markdown、代码块等
├── ViewModels/        # BoxJsViewModel（全局状态）、AssistantViewModel（AI 对话循环）
├── Services/          # 网络服务层
│   ├── BoxJSAPI       # Moya TargetType 定义
│   ├── ApiRequest     # API 请求门面
│   ├── NetworkProvider# 请求、错误信封检查与解析
│   ├── Assistant/     # 模型接口（OpenAI Chat / Responses、Anthropic）、工具、文件存储
│   └── Cloud/         # iCloud 容器中的备份与设置文件
├── Managers/          # ApiManager、AssistantSettings、CloudSync（iCloud）、主题与壁纸取色、Toast、日志
├── Helpers/           # 钥匙串、Markdown 解析、附件导入、震动反馈等
├── Extension/         # 扩展与通用修饰器
└── Vendor/            # 第三方源码（MeshTransform）
```

## 构建与运行

### 环境要求

- Xcode 15.4+（iOS 26 的 Liquid Glass 效果需要 Xcode 26 及以上编译）
- iOS 15.0+
- Swift 5.0

### 步骤

1. 克隆仓库
   ```bash
   git clone https://github.com/gideonsenku/Relay.git
   cd Relay
   ```

2. 用 Xcode 打开项目
   ```bash
   open Relay.xcodeproj
   ```

3. 等待 SPM 自动拉取依赖，选择目标设备后运行

### 配置 BoxJS 地址

首次启动时在欢迎页填写 BoxJS 后端地址（默认 `https://boxjs.com`，需要代理工具正在运行并已安装 BoxJS），之后可以在「我的」页面右上角的设置中修改。

### 配置 AI 助手

在「AI」标签页点击「去配置」，选择接口协议（OpenAI Chat Completions / OpenAI Responses / Anthropic），填写服务地址、API Key 和模型即可。API Key 只保存在本机钥匙串；助手读取的 BoxJS 数据会发送给你配置的模型服务。

### iCloud 同步

在「我的」›「iCloud 同步」中开启。需要在系统设置中登录 Apple 账户并为 Relay 打开 iCloud 云盘。数据存在你自己的 iCloud 中，Relay 没有服务器。

### 测试

```bash
Tools/ModelTests/run.sh        # 数据模型解析（无需模拟器）
Tools/AssistantTests/run.sh    # AI 接口格式、流式解析、Markdown（无需模拟器）
Tools/CloudTests/run.sh        # iCloud 备份与设置的存储和合并规则（无需模拟器）
Tools/E2E/run.sh               # 模拟器端到端 UI 测试，连接真实的 BoxJS 后端脚本
```

端到端测试需要 Node 18+，并把 [chavyleung/scripts](https://github.com/chavyleung/scripts) 检出在本仓库旁边（或设置 `BOXJS_SCRIPT`）。

## Roadmap

✅ **Phase 1 — 基础功能**
应用管理 / 订阅管理 / 脚本执行 / 全局备份

✅ **Phase 2 — 完整体验**
会话管理 / 全局搜索 / 数据查看器 / 脚本编辑器 / 偏好设置

✅ **Phase 3 — 体验优化**
深色模式适配 / 下拉刷新 / 版本更新提示 / BoxJS 壁纸与主题色 / 应用详情重新设计

✅ **Phase 4 — AI 助手**
接入自己的模型服务（OpenAI 兼容 / Anthropic）/ 自然语言查询和修改 BoxJS 数据 / 生成与运行脚本 / 图片与文件收发 / 按操作设置权限

✅ **Phase 5 — iCloud 同步**
备份存到 iCloud 并可在其他设备恢复 / Relay 设置多设备同步 / API Key 走 iCloud 钥匙串 / 新设备自动填入 BoxJS 地址

## API 兼容性

Relay 通过 REST API 与 BoxJS 后端通信：

- **查询**: `/query/boxdata`, `/query/data/:key`, `/query/versions`, `/query/baks/:id`
- **更新**: `/api/update`, `/api/save`, `/api/saveData`
- **订阅**: `/api/addAppSub`, `/api/addAppSubRaw`, `/api/deleteAppSub`, `/api/reloadAppSub`
- **备份**: `/api/saveGlobalBak`, `/api/impGlobalBak`, `/api/delGlobalBak`, `/api/revertGlobalBak`, `/api/updateGlobalBak`
- **脚本**: `/api/runScript`

成功时直接返回数据（通常是 `/query/boxdata` 的内容）；`/api/*` 出错时返回 `{ "code": -1, "message": "..." }`。

## License

GPL-2.0

本项目包含来自 [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS)（GPL-2.0）的代码：

- `Relay/Views/Components/RelayGlass.swift` 中的玻璃背景层，参考自 `submodules/TelegramUI/Components/GlassBackgroundComponent`
- `Relay/Vendor/MeshTransform/`，取自 `submodules/TelegramUI/Components/MeshTransform`

因 GPL-2.0 的传染性，本项目整体采用 GPL-2.0 授权（原为 MIT）。
