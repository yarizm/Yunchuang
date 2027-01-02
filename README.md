<div align="center">

<img src="tool/icon.png" width="88" alt="芸窗 Yunchuang" />

# 芸窗 Yunchuang

**不剧透的 AI 阅读器**

读到第三百章，忘了这个人是谁？选中名字问 AI。<br>
它只看你读过的部分，回答附上原文出处，点一下就跳回去。

[![Release](https://img.shields.io/github/v/release/yarizm/Yunchuang?style=flat-square&labelColor=3B2A20&color=8B5A3C)](https://github.com/yarizm/Yunchuang/releases)
[![License](https://img.shields.io/github/license/yarizm/Yunchuang?style=flat-square&labelColor=3B2A20&color=6E5C50)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-3.x-8B5A3C?style=flat-square&labelColor=3B2A20&logo=flutter&logoColor=white)](https://flutter.dev/)
[![Platform](https://img.shields.io/badge/platform-Android%20%7C%20Windows-6E5C50?style=flat-square&labelColor=3B2A20)](https://github.com/yarizm/Yunchuang/releases)

**[下载](https://github.com/yarizm/Yunchuang/releases/latest)** · **[演示](#演示)** · **[功能一览](#功能一览)** · **[详细说明](FEATURES.md)** · **[开发](#开发)**

</div>

---

## 演示

<table>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/demo-ask.gif" width="280" alt="在《红楼梦》第二十四回问 AI「贾芸是谁？」：应用先在已读章节中搜索，流式给出回答并列出第十三回引用来源" /><br>
      <sub><b>问书里的人</b>：先搜索已读章节，流式回答并附原文出处</sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/demo-spoiler.gif" width="280" alt="接着问贾芸后来怎么样：严格防剧透下，AI 查不到没读的章节，只说明原因" /><br>
      <sub><b>严格防剧透</b>：追问后续情节时，未读章节不会发给模型</sub>
    </td>
  </tr>
</table>

<p align="center">
  <sub>截图和动图中的书籍为公有领域作品（《红楼梦》取自维基文库）；AI 回答来自本地模拟服务，仅用于展示界面，搜索、出处与防剧透拦截由应用实际执行。</sub>
</p>

## 为什么用芸窗

| 防剧透是硬限制 | 回答有出处 | 书在你自己手里 |
| :--- | :--- | :--- |
| AI 只能检索你读过的部分。没读到的章节在本地就被拦下，不会发给模型，不是靠提示词叮嘱它「别剧透」。想放开，可以按书改成「访问前询问」或「允许全书」。 | AI 先在书里搜索、读原文，再回答。回答下面列出用到的章节和原文片段，点一下跳回原文。 | 书籍、笔记、阅读记录都存在本机，不配 AI 也是完整的离线阅读器。要用 AI 就填自己的 Key：OpenAI 兼容接口、Claude、Gemini、DeepSeek、通义千问、Kimi、智谱、Ollama 本地模型都能接。 |

## 下载

前往 [**GitHub Releases**](https://github.com/yarizm/Yunchuang/releases/latest) 获取最新版安装包：

| 平台 | 文件名 | 系统要求 |
| :--- | :--- | :--- |
| Android | `yunchuang-<版本>-android-arm64-v8a.apk` | Android 7.0+，64 位 ARM |
| Windows | `yunchuang-<版本>-windows-x64.zip` | Windows 10+，解压即用 |

## 功能一览

| 模块 | 说明 |
| :--- | :--- |
| **阅读** | EPUB / PDF / TXT / Markdown（单文件与多章文件夹）；滚动或分页（仿真翻页、宽屏双栏分页、左右/单手/上下点击热区、音量键翻页、自动滚动、沉浸页脚状态项）；支持中文标点挤压与禁则、自定义本地 `.ttf` / `.otf` 字体、正文文本净化规则；PDF 支持原生目录大纲与暗色纸张反色 |
| **在线书源** | 兼容 SilverBullet、GitHub 仓库、OPDS 与 RSS/Atom 多书源；支持增量追更、书架下拉刷新、阅读页尾章检查新章，以及将本书笔记回写到 SilverBullet / GitHub |
| **中文 TXT / MD** | 自动识别 GBK / UTF-16 等编码；按「第 X 章 / 回」或 Markdown 标题与 YAML Frontmatter 分章；支持重新分章并保留阅读位置与笔记 |
| **AI** | 防剧透问答、划词解释与翻译、总结 / 提纲 / 续写 / **防剧透前情提要**；支持把回答沉淀为按已读边界隔离剧透的**人物/设定档案**、从书里生成人物对话、按服务商统计 Token 用量 |
| **听书** | 系统语音离线朗读与 OpenAI 兼容外部语音服务；支持**听书纠音词典**与跳过括号注释（不改正文显示与高亮偏移）；段落高亮、自动翻页、后台播放 |
| **笔记** | 四色划线与批注、标签、目录抽屉内查看与管理本书笔记/书签；**书摘金句卡片**（4 套纸张风格导出 PNG 分享/保存）；导入微信读书/Kindle/CSV/JSON；导出 Markdown/CSV 或回写书源 |
| **查词与搜索** | StarDict 离线词典与生词本；书名、笔记、正文全局检索与阅读页内本书搜索（支持仅搜已读防剧透）；选中文字可离线查前文（TXT / EPUB） |
| **统计、备份与更新** | 阅读时长、连续天数、年度热力图；WebDAV 轻量级进度/笔记增量同步（含在线书源逻辑键墓碑对齐）与一键 ZIP 全量备份；内置 GitHub Releases 检查更新 |

每一项的详细说明和更多截图见 [FEATURES.md](FEATURES.md)。

## 界面预览

<table>
  <tr>
    <td align="center" width="33%">
      <img src="screenshots/shelf.png" width="210" alt="书架" /><br>
      <sub>书架</sub>
    </td>
    <td align="center" width="33%">
      <img src="screenshots/reader.png" width="210" alt="阅读器" /><br>
      <sub>阅读器</sub>
    </td>
    <td align="center" width="33%">
      <img src="screenshots/reader-dark.png" width="210" alt="暗色纸张" /><br>
      <sub>暗色纸张</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="screenshots/ai-answer.png" width="210" alt="AI 回答与引用来源" /><br>
      <sub>AI 问答与出处</sub>
    </td>
    <td align="center" width="33%">
      <img src="screenshots/notes.png" width="210" alt="笔记" /><br>
      <sub>笔记</sub>
    </td>
    <td align="center" width="33%">
      <img src="screenshots/stats.png" width="210" alt="阅读统计" /><br>
      <sub>阅读统计</sub>
    </td>
  </tr>
</table>

## 当前限制

| 项目 | 限制 |
| :--- | :--- |
| 平台 | 当前仅支持 Android 和 Windows |
| 格式 | 暂不支持 MOBI / AZW3 / FB2 |
| 同步 | WebDAV 轻量同步支持按书籍逻辑键 / 校验和双向合并阅读进度、阅读日历时长、书签、多色划线/笔记与删除记录（可开启静默自动同步），不同步书籍原文件；全量 ZIP 备份恢复仍整体覆盖本机数据 |
| 界面 | 目前只有中文界面 |

## 开发

### 环境

| 层 | 技术 |
| :--- | :--- |
| 框架 | Flutter 3.x（Dart ≥ 3.4） |
| 状态管理 | Riverpod 2.x |
| 路由 | GoRouter |
| 数据库 | Drift + SQLite + FTS5 |
| 测试 | `flutter_test` + `mocktail`（单元测试与组件测试覆盖核心流程） |

### 本地运行

```bash
flutter pub get
flutter run -d android   # Android
flutter run -d windows   # Windows
```

构建时不需要连 GitHub：SQLite 的预编译库和打过补丁的 `flutter_tts` 已放在 `third_party/`，原因和更新方法见 [third_party/README.md](third_party/README.md)。升级 `sqlite3` 包之后，运行 `.\tool\fetch_sqlite3.ps1` 更新预编译库；GitHub 连不上时，脚本会自动改用镜像下载。

生成的 `*.g.dart` 已随仓库提交，克隆后不需要先运行 `build_runner`。修改 `lib/database/tables/` 或 `lib/database/daos/` 中的 Drift 定义后，需要重新生成：

```bash
dart run build_runner build
```

<details>
<summary><b>Android Release 签名与自动发版</b></summary>

<br>

本地打包时，复制 `android/key.properties.example` 为 `android/key.properties`，填写 keystore 信息后执行：

```bash
flutter build apk --release
```

GitHub Actions 已配置自动发版流水线（`.github/workflows/release.yml`）：推送 `v*` 标签（或在 Actions 页面手动触发 `Release`）后，会自动校验 `pubspec.yaml` 版本号与测试，并行构建签名版 `yunchuang-<版本>-android-arm64-v8a.apk` 和 `yunchuang-<版本>-windows-x64.zip`，并附带 `SHA256SUMS.txt` 发布到 GitHub Releases。

首次使用前需在仓库 **Settings → Secrets and variables → Actions** 配置 4 个 Android 签名 Secrets：

| Secret | 说明 |
| :--- | :--- |
| `ANDROID_KEYSTORE_BASE64` | release keystore 文件的 Base64 编码 |
| `ANDROID_KEYSTORE_PASSWORD` | `storePassword` |
| `ANDROID_KEY_ALIAS` | `keyAlias` |
| `ANDROID_KEY_PASSWORD` | `keyPassword` |

在已配置好本地 `android/key.properties` 且登录 `gh` CLI 的 Windows 开发机上，可一键完成配置与发版：

```powershell
# 首次一次性上传 4 个 Android 签名 Secrets
.\tool\setup_release_secrets.ps1

# 升级版本号、提交、打 tag 并推送触发自动发版
.\tool\release.ps1 1.3.0 -Push
```

</details>

<details>
<summary><b>独立测试数据目录</b></summary>

<br>

通过环境变量 `YUNCHUANG_DATA_DIR` 指定独立的数据目录，数据库、书籍和封面都会写入该位置，适合测试新版本、调试、自动化测试和截图，不会影响真实书库。

应用偏好不在这个目录里：Windows 上仍是 `%APPDATA%\YARIZM\芸窗\shared_preferences.json`，和正常安装共用一份。测试中改了阅读或朗读设置，正式使用时也会看到；需要完全隔离时，先备份这个文件，测完再放回去。

</details>

<details>
<summary><b>项目结构</b></summary>

<br>

```text
lib/
├── main.dart / app.dart    # 应用入口与底部导航
├── database/               # Drift 表定义与 DAO
├── models/                 # 领域模型
├── providers/              # Riverpod Provider
│   └── ai/                 # AI Provider、Agent、防剧透边界
├── services/               # 书籍 / 笔记 / 搜索 / TTS / 备份 / 词典 / 翻译 / 生词
├── parsers/                # 书籍解析器与笔记导入器
├── typography/             # 分页排版内核
├── pages/                  # 页面
├── widgets/                # 共享组件
├── theme/                  # 主题与自定义路由
└── utils/                  # 断句、编码检测等工具
```

</details>

---

<p align="center">
  <sub>芸香草能防蠹，古人常用来护书；「芸窗」亦是书斋的雅称。</sub><br>
  <sub>本项目基于 <a href="LICENSE">MIT License</a> 开源。</sub>
</p>
