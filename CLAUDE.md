# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 项目概述

芸窗（Yunchuang）——不剧透的 AI 阅读器，Flutter 应用，支持 EPUB/PDF/TXT 阅读、笔记管理、AI 对话、TTS 朗读、词典查询、生词本、翻译。仅支持 Android、Windows 两端。

## 常用命令

```powershell
# 安装依赖
flutter pub get

# 代码生成（修改 database tables 或 DAO 后必须运行）
dart run build_runner build

# Windows 运行
.\build_windows.ps1

# Android 运行
flutter run -d android

# 静态分析
flutter analyze

# 运行测试
flutter test
```

## 架构分层

```
UI (Pages/Widgets)
  ↓
State (Riverpod providers)
  ↓
Business Logic (Services)
  ↓
Data Access (Drift DAOs)
  ↓
Database (SQLite via Drift ORM + FTS5 全文搜索)
```

**Services**：`BookService`、`NoteService`、`SearchService`、`TtsService`、`BackupService`、`WebDavService`、`DictionaryService`、`TranslationService`、`VocabularyService`、`ScreenBrightnessService`

**DAOs**：`BookDao`、`NoteDao`、`ProgressDao`、`AiDao`、`CollectionDao`、`DictionaryDao`、`VocabularyDao`、`BookTtsSettingsDao`、`BookReadingSettingsDao`

## 阅读器架构（重点）

`ReaderPage`（`ConsumerStatefulWidget`）是阅读器入口，组合多个部件：

- `ReaderController`（`ChangeNotifier`，非 Riverpod provider）— 阅读器中心状态：当前章节索引、章内位置、阅读时长计时器、听书高亮（`TtsHighlight`）。`bookProgress` getter 综合章节索引与章内位置，供书架进度条与持久化百分比共用。
  - **性能设计**：章内位置额外通过 `scrollPositionListenable`（`ValueNotifier`）暴露，高频滚动更新走 ValueNotifier 而非 `notifyListeners()`，避免大范围重建。改动此处需同步检查 `test/pages/reader_performance_test.dart`。
- **章内位置一律是字符比例**（读到的字 ÷ 本章正文长度），滚动、翻页、书签、定位、听书断点同一套坐标，切换阅读模式不跑偏。滚动模式由 `ReaderScrollController`（`reader_scroll_controller.dart`）换算：位置取视口顶部那一行的字，恢复时先把目标字所在的列表项布局出来、再按它的真实偏移跳过去，定位期间正文用 `HiddenWhileRestoring` 藏起来。**不要再用 `pixels / maxScrollExtent`**：`ListView.builder` 的 `maxScrollExtent` 是拿已布局项的平均高度外推的估计值，布局越往后它越变，按比例跳会一帧帧重跳——打开书时正文上下抽动、最后停的段落也不对，就是这个原因。见 `test/pages/reader_scroll_restore_test.dart`。
  - 段内的位置是按段落高度**线性插值**的，存取用同一套算法所以不漂，但不精确到行：按比例跳过去，目标那一行可能差出一行、落到视口上面。所以跳到具体文字（搜索结果、AI 引用、笔记）时，`_applyLocator` 给 `jumpToFraction` 传 `focusOffset`，落定后把那一行挪到正文区往下五分之一处（和听书跟读一样）；恢复阅读进度、返回上一个位置只有位置，不传。
- 正文底色统一由 `reader_highlights.dart` 叠层：听书段落、听书句子、定位目标，三种阅读器共用，颜色只在这里定。
- `FormatReader` 抽象 + `ReadingMode` 枚举（`scroll` / `page`）— 两种阅读模式。`paged_reader.dart` 实现分页渲染与仿真书脊翻页，`paragraph_layout.dart` 负责段落排版计算。
- 三个格式 Reader：`txt_reader`、`epub_reader`（flutter_html）、`pdf_reader`（SyncfusionPdfViewer，用 `GlobalKey<PdfReaderState>` 暴露跳页 API）。
- `ImmersiveReaderShell`、`ReaderToolbar`、`QuickSettingsPanel`、`TtsControlPanel` — 沉浸式 UI 层，通过 `GlassPageRoute` 推入。
- `ReaderNavigationHistory` — 章节跳转历史，支持返回上一个阅读位置。
- `reader_data_loader.dart` / `reader_overlays.dart` / `reader_toc_sheet.dart` — 从 `reader_page.dart` 拆出的数据加载、浮层、目录。目录的全书进度滑杆直接定位长篇章节；章节切换时先加载目标章，再并行预热邻章，避免 AI 面板等待邻章读取。

**分页度量要扣光标位**：翻页模式的正文是 `SelectableText`，底下的 `RenderEditable` 排版前先从宽度里扣掉 3 像素（1 像素间隙 + 2 像素光标宽）。`paged_reader` 量行时用同样的宽度；不扣的话一行恰好排满时渲染端要多断一行，一页多出好几行，页底的字被挤出页外、翻页后也看不到。之前的「两行余量」就是为这个没查清的差异留的，现在保留只是为了不顺带改变每页字数。标题是普通 `Text`，不扣。

**翻页模式的鼠标和键盘**：PageView 默认不接鼠标拖动（拖动留给选字），纵向滚轮它也不管，所以 `PagedReader` 自己处理——滚轮在翻页区的 `Listener.onPointerSignal` 里累计到 30 像素翻一页（Windows 一格默认 100），横向滚动仍交给 PageView；方向键、PageUp/PageDown、空格用包在翻页区外的 `CallbackShortcuts`。**快捷键不能挂成全局的，也不能挂在应用顶层**：点过正文后焦点在那页的 SelectableText 上，方向键会被应用顶层的 `DefaultTextEditingShortcuts` 拿去挪光标；挂在翻页区这一层，按键冒泡时先到这里。Shift + 方向键不拦，留给扩选文字。见 `test/pages/paged_reader_input_test.dart`。

**段首缩进只补不足的部分**（`paragraphIndentPrefix`）：中文 TXT 常见每段自带两个全角空格，分章时整章 trim 又只去掉了第一段的，照加缩进就成了「每章第一段两格、后面四格」。原文一个字不动，前缀按原文已有的缩进少加，字符偏移不受影响。度量和渲染必须传同一段文本。

正文 Reader 只把系统安全区与用户配置的「正文顶部留白」计入内容 inset。沉浸式工具栏是覆盖层，不再把整段工具栏高度注入 `MediaQuery`；否则用户将留白调为 0 时仍会看到一段无法解释的空白。

阅读进度持久化由 `ProgressDao` 负责，章节切换、滚动防抖、退出时保存位置等逻辑在 `reader_page.dart` 中协调。

## 路由设计

GoRouter + `StatefulShellRoute.indexedStack` 管理四个底部 Tab：Shelf(`/`)、Notes(`/notes`)、Stats(`/stats`)、Settings(`/settings`)。

子页面（阅读器、搜索、AI 对话、设置详情页）不走 GoRouter 路由表，而是通过 `Navigator.of(context, rootNavigator: true).push(GlassPageRoute(...))` 命令式推入。`GlassPageRoute` 是自定义的淡入淡出 `PageRoute`，给页面铺一层 `PreferredAppBackground`，所以是 `opaque: true`——动画结束后下面那页不再绘制，它的流动渐变也随 TickerMode 一起停。页面自己画背景的（阅读器，要画在纸张主题里）传 `paintsOwnBackground: true`。

## 状态管理

使用 Riverpod 2.x（`flutter_riverpod`）。主要 provider：

- `booksProvider` (`AsyncNotifierProvider`) — 书籍列表 + 导入/删除操作
- `preferencesProvider` (`NotifierProvider`) — 全局阅读偏好（字体大小、行高、主题、屏幕方向）
- `bookReadingSettingsProvider` — 按书籍覆盖的阅读设置
- `ttsServiceProvider` (`ChangeNotifierProvider`) — TTS 引擎单例
- `allNotesProvider` / `allTagsProvider` (`FutureProvider`) — 全局笔记和标签
- `notesForBookProvider` (`FutureProvider.family`) — 按书籍筛选笔记
- `translationProvider`、`spoilerProtectionProvider`、`readingStatsProvider`

Provider 覆盖链：`main()` 中通过 `overrideWithValue` 注入 `SharedPreferences`、`TtsMediaSession`、`AiPersonaSelectionStore`。

## 启动流程

`main()` 顺序敏感：
1. `BackupService.applyPendingRestore()` — 必须在数据库打开前执行，失败时显示 `_StartupFailureApp` 而非崩溃
2. `SharedPreferences.getInstance()`
3. Android 平台初始化 `AudioService`（TTS 媒体会话通知），失败仅记日志不阻断启动

## 数据库

Drift ORM（`drift` + `sqlite3_flutter_libs`），数据库文件 `reading_offline.db` 在应用文档目录（**沿用旧名，不随项目更名**，理由见 `BackupService._databaseName` 注释）。**当前 `schemaVersion = 21`**。

**21 张实体表**：

| 分组 | 表 |
|------|-----|
| 书籍 | `books`、`chapters`、`reading_progress`、`reading_sessions`、`book_collections`、`book_collection_items` |
| 按书设置 | `book_tts_settings`、`book_reading_settings` |
| 笔记 | `notes`、`tags`、`note_tags`、`note_relations` |
| AI | `ai_providers`、`ai_conversations`、`ai_messages`、`ai_skills`、`ai_personas` |
| 词典/生词 | `dictionary_sources`、`dictionary_entries`、`dictionary_aliases`、`vocabulary_entries` |

**4 张 FTS5 虚拟表**：`books_fts`（title, author, description）、`notes_fts`（selected_text, content）、`chapters_fts`（content，即正文）、`chapters_trigram`（content，`tokenize='trigram'`）。均使用 external content 模式，每张表 3 个触发器、共 12 个同步。FTS5 表无法在 `@DriftDatabase` 中声明，由 `createFtsTables()` 用 `customStatement` 手动创建；trigram 那张另有 `createChaptersTrigram()` 单独建，迁移时只补它——顺手重建其他 FTS 表会在 v4 之前的老库上炸（那时 `chapters` 还没有 `content` 列）。

**搜索有两条后端，`SearchService` 按查询语种路由**：FTS5 的默认 `unicode61` 分词器把连续的汉字 / 假名 / 谚文当作**一个 token**，`MATCH "计算机"` 永远匹配不到《深入理解计算机系统》——这不是查询写法问题，改 MATCH 表达式无解。因此 `SearchPlan.forQuery()` 检测到这些文字时改走 `AppDatabase.searchBooksLike/searchNotesLike/searchChaptersLike`（`LIKE '%q%'`），空格分词的语种仍走带索引、bm25 排序的 FTS 路径。

正文搜索在 LIKE 之外还有一层 `chapters_trigram` 前置过滤：trigram 分词器按三字滑窗建索引，能把子串搜索变成索引查找。它只收窄候选集，最终判定仍由 LIKE 负责，所以分词器的边界行为不影响结果正确性。**三字以下的查询用不了它**（trigram 要三个字符起），两字中文词只能退回全表扫描——这个短板消不掉。实测 3000 章规模下 26ms → 4ms，代价是正文部分 +67% 体积。改搜索相关代码时必须跑 `test/services/search_service_test.dart`，其中的中文用例就是为这个坑设的。

表定义在 `lib/database/tables/`，DAO 在 `lib/database/daos/`，**修改后必须运行 `dart run build_runner build`** 重新生成 `.g.dart`。

**迁移约定**：`onUpgrade` 中每步用 `if (from < N)` 判断，涉及建表时配合 `_tableExists()` 检查，保证幂等。

**删书会让库变大，必须显式压缩**。FTS5 外部内容表删行时不是就地移除，而是往索引里**追加**一条删除标记。实测一本 1500 章、300 万字的书，删掉之后库从 57MB 涨到 90MB 且不会自己缩回去；加了 `chapters_trigram` 之后更严重（trigram 条目数是普通 FTS 的三倍）。`AppDatabase.compact()` 先对四张 FTS 表跑 `optimize` 再 `VACUUM`——**两步缺一不可**：只 VACUUM 只降到 88MB（删除标记是活数据），只 optimize 还是 90MB（腾出的页不还给系统），两步一起才回到 0.34MB。开销 695ms + 22ms，几乎全在 optimize，且跟索引规模走而不是跟删了多少走，所以 `BookService` 用 50 万字的门槛决定要不要跑。见 `test/database/compaction_test.dart`。

## 应用图标

`tool/make_icon.py` 生成全部图标文件：Android 的传统 `ic_launcher.png`、自适应图标的前景 / 背景 PNG 与 `mipmap-anydpi-v26/ic_launcher.xml`、Windows 的 `app_icon.ico`，外加 `tool/icon.png` 这张 1024 主图。改图标改脚本再跑一遍，不要手改 mipmap 里的 PNG。没用 `flutter_launcher_icons`：它要 `image ^4`，和 `epubx` 依赖的 `image 3.x` 冲突。

## 第三方依赖（third_party/）

有两样依赖放进了仓库，构建时不联网下载，详细说明见 `third_party/README.md`：

- `third_party/flutter_tts`：4.2.5 加补丁，通过 `dependency_overrides` 引用。原版 Windows 插件在注册时就创建系统语音对象，系统语音运行时出问题就抛异常，应用启动即退出。补丁改为失败时返回 `tts_unavailable`，下次调用时重试。改动只在 `windows/flutter_tts_plugin.cpp`，都标了 `[yunchuang]`。升级 flutter_tts 前先看上游修没修。
- `third_party/sqlite3`：sqlite3 包构建钩子要用的预编译库，包括 Windows x64、Android 三种 ABI 和 CI 用的 Linux x64。`hooks.user_defines` 让钩子读这里，不从 GitHub 下载：下载地址写死在钩子里，换不了镜像，GitHub 在这边又时常连不上。钩子会按包里记录的 SHA-256 校验文件。因此 sqlite3 在 `pubspec.yaml` 里精确钉死了版本：和 drift 一样，CI 上 lock 会作废，不钉就会解析出别的版本，哈希对不上（v1.0.4 发版前 CI 就这样挂过一次）。升级时先改钉住的版本号，跑 `flutter pub get`，再跑 `.\tool\fetch_sqlite3.ps1`：GitHub 连不上时它会依次换镜像，下载的文件都要通过哈希校验。

`third_party/**` 不参与 `flutter analyze`。

## 数据目录

数据库、书籍、封面、词典、背景图都放在 `appDataDirectory()`（`utils/app_data_directory.dart`）返回的目录下，默认是系统文档目录。设了环境变量 `YUNCHUANG_DATA_DIR` 就用它——README 的截图就是这样在一个空目录 + Gutenberg 公版书上截的，没有碰真实书库。不要在各处直接调 `getApplicationDocumentsDirectory()`，新代码走这个函数（或各 Service 的 `appDirectoryProvider` 注入）。

**偏好不跟着走**：`SharedPreferences` 在 Windows 上固定是 `%APPDATA%\YARIZM\芸窗\shared_preferences.json`，隔离实例和正式安装共用一份（`ai_persona_checkpoints/` 也在那个目录）。手测前先备份这个文件，测完放回去。自动化手测（codex + cua-driver 之类）启动应用必须带着这个环境变量：cua 的 `launch_app` 直接起 exe 不会设它，会打开真实书库——给驱动进程本身设上环境变量，它起的子进程就都继承了。

## 支持的格式

| 类型 | 格式 | 解析器 | 阅读器 Widget |
|------|------|--------|--------------|
| 书籍 | TXT | `parsers/txt_parser.dart` | `txt_reader.dart` |
| 书籍 | EPUB | `parsers/epub_parser.dart` (epubx) | `epub_reader.dart` (flutter_html) |
| 书籍 | PDF | `parsers/pdf_parser.dart` (syncfusion) | `pdf_reader.dart` (syncfusion) |
| 笔记导入 | 微信读书 HTML | `parsers/weread_importer.dart` | — |
| 笔记导入 | Kindle Clippings | `parsers/kindle_importer.dart` | — |
| 笔记导入 | CSV | `parsers/csv_importer.dart` | — |
| 笔记导入 | JSON | `parsers/json_importer.dart` | — |
| 词典 | StarDict | `services/stardict_parser.dart` | `pages/settings/dictionary_page.dart` |

所有笔记导入器输出统一的 `ImportedNote` 模型。

**TXT 分章**（`parsers/txt_parser.dart`）先认「强标题」（`第一章 开始`：章节标记后紧跟分隔符或行尾）。一本书里强标题 ≥ 2 个时，不再接受没有分隔符的弱匹配——正文里「第三章的内容……」这种句子会把一章劈成两半，还会造出没有正文的空章。弱标题书（`第一章开始`）改用另一组判据：带句号、分号、引号，或者标记后直接接「的/里/中/内容」这类叙述词的，都不算标题。只有标题、没有正文的块在解析时丢弃（整本都没有正文时保留），卷首目录因此不会变成一串空章。

**裸数字开头的行要接得上编号才算标题**（`_selectHeadings`）。一本书只认一种主要的标题写法，参考的是开源阅读（Legado）：它给每本书只挑一条目录规则，从不混用。之前裸数字行只要达到「第X章」数量的一成就整批收进来，网游、竞技小说里「1：0，先下一城！」「16强之后，……」这类正文行就成了一个个假章节（v1.0.5 修）。现在的规则：

- 有「第X章」结构时，数字行只用来补编号的空缺。前一章是 N，它就得是 N+1，而且要小于下一个「第X章」的编号，比如「第一话 → 2 → 3 → 第四话」。
- 整本用裸数字做标题时，取编号接得上的最长一串，相邻两个差 1～20 都算接上；隔着「第X卷」可以从 1 重新编。几串一样长时，取干净标题多的；还一样，取后出现的，这样卷首目录会让给正文。
  - 干净的标题指单独一个数字，或者数字、分隔符再加一个不带句子标点的短标题。
- 怎么判断数字才是主结构：干净的数字标题接成的那一串，计数要比「第X章」多。计数方法同 Legado：和上一个计入的标题隔开 1000 字以上才算一次。
- 冒号后面紧跟数字的（「1：0」「3:30」）是比分或时间，不算标题。

**换章节时，挂在章节上的东西要跟着搬**（`BookService._replaceChapters`）。章节是导入时切好存进库的，分章规则改了，已经导入的书不会自己变。有两个入口会重切：书架长按 TXT 书选「重新分章」（`resplitBook`，用应用里存的那份文件），以及重新导入同一个文件时选「替换文件」。

- 换章节要删旧章节。外键会把阅读进度、笔记（含书签、高亮）、生词的章节号置空。之前「替换文件」就停在这一步：书回到第一章，笔记全都没了位置。
- 现在先按原文找回位置，再挂到新章节上（`chapter_relocation.dart`）：
  - 先拿旧章节的整段正文去新章节里找。被误切出来的章节是原封不动并进新章节的，整段找到了就知道它从哪儿开始，偏移直接加上去。
  - 不能只拿位置附近一小段去找：「叮！系统提示……」这种句子一章里会出现好几次，假章节并回去以后，前面常有一模一样的一段（手测时就落错过）。
  - 整段找不到，说明新规则把旧章节切开了，这时才用位置附近的一小段原文找。前后都取、只取后面、只取前面轮着试，因为跨过新标题的那段在哪一章里都没有。
  - 搜到多处时，同名章节优先；其次取离「按比例估算的序号」最近的那章。
  - 先在附近逐章找（同名的章、估算序号前后 60 章），找不到才扫全书，挑出来的结果和直接扫全书一样。实测 920 万字、挂 200 条笔记：每条都扫全书要 11 秒，先在附近找只要 18 毫秒。
  - 重新分章这本书在桌面上一共要 21 秒，基本都花在删旧章节、写新章节时同步两套全文索引上（导入同一本书要 10 秒），所以进度框里提示了要等。
  - 找不到原文时，阅读进度和书签退到同名章节的开头；笔记、生词宁可不挂，也不挂错。
- 偏移的单位不一样：书签的 `positionStart` 是章内比例乘以 10000；笔记和生词的是字符偏移。
- AI 对话里旧回答的引用存的是旧章节 id，重切后跳不回去，没有处理。

**番外和序章、尾声这类不带「第」的标题**由 `_keywordHeadingPattern` 认：这个词单独成行，或者后面先跟编号、分隔符再接小标题（「番外一 春日宴」「番外2：重逢」「【番外】雪夜」「序章 风起」「尾声：归来」）。词后面直接接字的是正文（「番外一直没写完」「门外传来」「前言不搭后语」），逗号也不算分隔符。第一个标题之前的文字不进任何章节，所以序章认不出来时整段序章会丢，尾声、番外认不出来则并进上一章。整本只有番外（≥ 2 个，单独下载的番外合集）时按番外分章；「第101章番外一」这种标记贴着番外的写法按强标题算。

**空章节不是加载中**：`ReaderPage` 把「数据库里读出来是空串」和「还没读出来」分开记（`_emptyChapterIndexes`），前者显示「本章暂无正文」和翻页按钮，后者才转圈。之前一律当加载中，作者把两个章节标题连着写时那一章会永远转圈。见 `test/pages/reader_empty_chapter_test.dart`。

**EPUB 正文转文本**（`models/html_text_document.dart`）按 HTML 的空白规则走：源码里的换行折成一个空格，两边都是汉字时连空格也不要（浏览器的段落分隔符规则），只有 `<pre>` 里的换行才保留；段落边界只认 `<p>`/`<br>`/块级元素。Gutenberg 一类 EPUB 的 XHTML 按固定宽度硬换行，之前把换行当换行，每一行都成了一段。

**EPUB 封面**按规范找：EPUB3 的 `properties="cover-image"`、EPUB2 的 `<meta name="cover">` 指向的 manifest 项，都没有再退到文件名带 cover 的图（`EpubParser.findCoverBytes`）。之前依赖 epubx 的 `CoverImage`，它只认 EPUB2 且要把图解码一遍，而且拿到之后取的是 `Images` 里的第一张——插图本的封面会变成随便哪张插图。

## AI 集成

### Provider 层

三个 AI Provider 实现共同的抽象类（`ai_provider.dart`），配置存储在 `ai_providers` 表：

- `OpenAIProvider` — `/chat/completions`，支持 SSE 流式
- `OllamaProvider` — `/api/chat`，支持流式 + `/api/tags` 健康检查
- `DifyProvider` — `/chat-messages`，支持流式

`AIService` 作为工厂类，从数据库读取默认 provider 配置并实例化。`type` 里的 `openai` 和 `custom` 都走 `OpenAIProvider`——Claude（`api.anthropic.com/v1`）、Gemini（`…/v1beta/openai`）、DeepSeek、通义千问、Kimi、智谱、硅基流动、OpenRouter 全是 OpenAI 兼容接口。

**接入模板**（`ai_provider_templates.dart`）：常见服务商的端点、建议模型、拿 Key 的地址，表单里「从模板填入」用。模型名核对于 2026-09，**会过期**——表单的模型框还能「从服务端拉取模型列表」（`AIService.listModels`：OpenAI 兼容的 `GET /models`、Ollama 的 `/api/tags`），这才是长期可靠的路。更新模板时去各家文档核实 id，别凭记忆写。

**token 用量**（`ai_usage.dart`）：三个 Provider 都带 `onUsage` 回调，服务端返回了 usage（OpenAI 的 `usage`、流式要开 `stream_options.include_usage`；Ollama 的 `prompt_eval_count/eval_count`；Dify 的 `metadata.usage`）就报准确值，没有就按字数估（`estimateTokenCount`：中文 0.7 token / 字，其他 4 字符 / token）并标 `estimated`。`AiUsageTracker` 按 Provider 和模型代号累计今日 / 累计，存在偏好的 `aiUsage` 键里，不进数据库；旧格式仍可读取，无法归因的部分在用量页单独展示。它通过 `aiUsageTrackerProvider` 把自己接到 `AIService.usageSink` 上，所以 `MainShell.initState` 要读它一下——不在 `aiServiceProvider` 里 watch 它，否则每个用到 AI 的测试都得先准备 SharedPreferences。个别兼容服务不认 `stream_options` 会回 400，`OpenAIProvider` 会去掉重试并记住。

### Agent 层

`AIAgentService` 实现带工具调用的 agent loop（**非简单问答**）：

- **工具**（`agent_tools.dart`）：`SearchCurrentBookTool`、`ReadChapterExcerptTool`、`SearchNotesTool`、`GetCurrentReadingContextTool`
- **循环上限**：`maxToolCalls = 3`、`maxInvalidJson = 2`
- **字符预算**：`maxRequestChars = 80000`，用户 prompt 预算按 `min(48000, max(4000, 80000 - baseChars))` 动态计算；超限时保留开头/中段/结尾并通过 `AgentEvent.status` 告知用户
- **Skills**（`ai_skills` 表）：通过 `allowedToolsJson` 白名单限制单个 Skill 可用的工具；白名单非法时禁用本轮工具调用并提示
- **Personas**（`ai_personas` 表）：角色人设注入 system prompt，支持从书籍内容生成角色，生成过程可中断并通过 `CharacterPersonaCheckpointStore` 断点续做；生成后的 Markdown 人格文档可预览、编辑、保存和启用
- **剧透保护**（`spoiler_protection_provider.dart`）：限制 AI 读取当前阅读进度之后的内容，可按书覆盖全局设置

Agent planner 的规划响应是一次性 JSON，只决定调工具还是可以回答：`{"action":"final"}` 不带回答正文，回答由随后的流式请求生成，只生成一遍——规划里再写一遍正文，就是同一份回答花两份 token、首字还要等规划整段生成完。流式请求一个字都没给出（兼容服务不发 chunk，或请求失败）时，规划若仍附带了 answer 就用它，否则退回一次非流式请求；已经输出过内容再失败就照常报错，不把兜底回答拼在半截后面。

UI 在 `widgets/ai_chat_panel.dart`（阅读器内嵌）和 `pages/ai/ai_chat_page.dart`。Provider 配置在 `pages/settings/ai_provider_form.dart`，用量在 `ai_usage_page.dart`；人格预览与编辑共用 `widgets/ai_chat/persona_editor_dialog.dart`。新增 AI 面板异步任务时，必须用明确的取消入口和 `PopScope(canPop: false)` 防止返回键销毁任务上下文。

## 听书（TTS）

`TTSService`（`services/tts_service.dart`）**一次只交给引擎一个朗读单位**：一个段落，超过 300 字在句末切开；不到 30 字的短段落（对话）和后面的短段落并成一组，合起来不超过 80 字，不跨页；只有标点或空白的段落跳过。读完一段靠引擎的完成回调接下一段——很多系统引擎不报逐词进度，完成回调是唯一可靠的信号，所以朗读进度、断点续读、正文高亮都以「段」为粒度；引擎报了逐词进度时，再在段落里标出正在读的那一句。位置是字符偏移（`currentOffset`），`play(text, 比例)` 会退到句首，`playFromOffset` 不调整。

- **起点**：没有暂停中的朗读时，工具栏、朗读面板、通知栏按播放都走 `ReaderPage._startTtsFromReadingPosition`——从屏幕正中那一句的句首读；还停在章首（滚动到顶 / 第一页）就从头读。
- **跟读**：滚动模式由 `ReaderScrollController.reveal` 把正在读的段落滚到正文区上部，段落贴近底边才滚，用户正在拖动时不抢；翻页模式由 `PagedReader` 翻到高亮所在的页，并把各页起点交给 `setSpeechBreaks`，让朗读单位在页首之前的句末断开，读到下一页的内容时页面已经翻过去。见 `test/pages/reader_tts_follow_test.dart`。
- **外部语音服务**（`services/external_tts.dart`）：OpenAI 兼容的 `POST {baseUrl}/audio/speech`，返回 mp3 用 `audioplayers` 播放（先写临时文件，Windows 不一定支持直接播内存）。播一段的同时预取下一段；暂停后原地续播不重新合成。请求必须设连接超时（`externalTtsBaseOptions`），否则地址填错时要等系统 TCP 超时。Android 上 audioplayers 丢了音频焦点会自己暂停却不发事件，`PlaybackStallWatchdog` 看播放位置停没停，把状态同步成暂停。设置在 TTS 设置页，存 SharedPreferences，键都以 `externalTts` 开头——里面有 API Key，**备份整组排除**（`BackupService._credentialKeyPrefixes`），开关也在这组里，免得恢复出半配置状态。地址、模型、声音没填全时朗读继续用系统引擎。
- **Windows 系统引擎起不来**：打过补丁的插件（见「第三方依赖」）返回 `PlatformException('tts_unavailable')`，`_initializeSystemEngine` 把它换成提示改用外部语音服务的文案。之后按播放或「重试」会重新初始化，插件也会再尝试创建语音对象。

## 主题与背景

`lib/theme/app_theme.dart` 定义 Light / Sepia / Dark 三套 Material 3 主题，`app.dart` 的 `_resolveTheme` 支持 `system` 跟随系统亮度（sepia 不参与跟随）。全局使用毛玻璃卡片（`GlassContainer`，`BackdropFilter` + `ClipRRect`）。

**全局背景**（`widgets/app_background.dart` 的 `AppBackground`）**必须挂在 `MaterialApp` 里面，不能包在外面**。包在外面就取不到 `Theme.of(context)`，颜色只能写死——这正是之前的样子：深棕底 `#2C2118` + 粉蓝渐变 + 水彩插画常驻，三套主题下一模一样，日间主题于是成了「暖白顶栏压在深棕插画上」，书架网格区更是整片露出插画。现在底色一律取 `colorScheme.surface`，装饰层只是叠加。

背景是**每个页面各画一层**（`PreferredAppBackground` 按偏好配好）：`MainShell` 一层给四个 Tab，每个 `GlassPageRoute` 一层给推入的页面，阅读器在纸张 `Theme` 里再画一层（底色就是纸张色）。`AppTheme` 把 `scaffoldBackgroundColor` 设成透明，**页面的 `Scaffold` 不要再传 `backgroundColor`**——之前 22 个页面各自铺了一层 96% 不透明的 `stableSurfaceColor`，加上 `GlassPageRoute` 再铺一层，结果就是「背景只有书架有」。`stableSurfaceColor` 留给卡片、顶栏这些需要高对比的局部面。分页阅读的 `_PageCurlSurface` 同理不铺底色。

图片层的不透明度是 `AppBackground` 持有的一个 `AnimationController`，改浓度是改它的 value。不要换成每次 build 新建 `AlwaysStoppedAnimation`：`RenderImage` 换 opacity 对象时不会 `markNeedsPaint`，这层又在自己的 `RepaintBoundary` 里，滑块拖了背景一动不动（v1.0.0 就是这个 bug）。渐变的位置按进程挂钟算，不读控制器的 value，这样多个实例在页面淡入淡出时位置一致。

四种样式（`models/reading_background.dart` 的 `AppBackgroundStyle`）：`solid` / `gradient`（由主题强调色推出）/ `illustration`（内置 `assets/home_bg.png`）/ `custom`（用户自选图）。浓度由 `backgroundIntensity` 控制，`0` 等价于纯色且完全不建装饰层。阅读器那层传 `animationEnabled: false`；被推入页面盖住的页面由 Overlay 关掉 TickerMode，动画自然停。

自定义背景图由 `services/background_image_service.dart` 管理：长边缩到 2160px，落在应用目录的 `backgrounds/` 下。**偏好里只存文件名，不存绝对路径**——文档目录的绝对路径在重装、换设备、恢复备份后都会变。目录随备份一起导出（v4 起含 `backgrounds/`，v5 起新增自定义本地字体目录 `fonts/`），和 `preferences.json` 里的配置重新对上。

设置界面的预览统一走 `reader_theme.dart` 的 `readerPreviewColors`，主题解析统一走 `AppTheme.resolve`。此前「阅读偏好」页和阅读器快捷设置各写死了一组预览色（sepia `#F5F0E1`、dark `#1E1E1E`），和三套主题真正的 surface（`#FFFBF0`、`#2D2D2D`）对不上——预览显示的从来就不是实际读到的颜色。新增预览时用这两个函数，不要再写第三份。

**正文纸张**（`ReaderPaper` + `theme/reader_theme.dart` 的 `readerThemeFor`）独立于全局主题：想黑底白字读书，不必把书架和设置页一起变暗。实现方式是给阅读器子树套一层 `Theme`，覆盖 `colorScheme` 的 surface 家族与 `textTheme`——阅读器上下几十个部件都从这两处取色，覆盖来源比给每个部件加参数省事，工具栏和目录面板也会自动跟着换。自定义底色只让用户选底色，字色由 `ReaderPaper.foregroundFor` 按对比度推，保证 WCAG AA；`textTheme` 必须一起覆盖，因为 `AppTheme` 是用 `.apply(bodyColor:)` 把字色写死进去的。

## 界面动画

设置 → 外观 →「界面动画」（偏好 `enhancedAnimations`，默认开；系统开了「移除动画」时一律不播）。开关由 `MaterialApp.builder` 里的 `AppMotion`（`theme/app_motion.dart`）往下传，各处用 `AppMotion.of(context)` 读；找不到这一层（单独测某个部件）按关闭算。

- 页面切换：`GlassPageRoute` 开着时从下方升起淡入、退出时沉下淡出。书架打开书时传 `expandFrom`（卡片的全局矩形）和 `expandColor`（纸张色），一张纸从书封处张开，正文随后露出来。
- 底部 Tab：`AnimatedBranchContainer` 替换 go_router 默认的 IndexedStack，旧页先淡出、新页再升起淡入。
- 点按：`PressScale`（卡片按下缩小、松手回弹，用 Listener 不进手势竞技场）；书架多选时选中的卡片收一点；底栏选中的图标弹一下。
- 换章：翻页模式的 `ChapterTransition`，旧章先淡出、新章再滑入淡入。页面不铺底色，两章同时以较高的不透明度画出来字会叠在一起。

**开关只改参数，不改部件树的形状。** 开关两边返回不同结构的话，用户一拨开关下面整棵子树就会被卸载重建（开关所在的外观页本身就是推入的路由）。路由的转场在 `install()` 时就定下来，之后拨开关不影响已经打开的页面。

**转场里不要缩放整页、不要给整页做淡入、不要用抗锯齿的圆角裁剪。** profile 版实测（165Hz 屏，一帧预算 6ms）：缩放让满屏汉字每帧按新大小重新光栅化，一帧 30～75ms；整页放进透明度图层每帧离屏重画，30～40ms；抗锯齿圆角裁剪同样贵。所以打开书是「不透明的页面在下、纸在上，纸张开之后自己变透明」，页面只做硬边裁剪，圆角由纸来画。路由动画的状态要听 `controller` 而不是 `animation`：推入后第一帧 Navigator 把新页面放在 offstage 给 Hero 量尺寸，这时 `animation` 代理会报一次假的 completed。打开书开头那几帧的卡顿（阅读页初始化、首次光栅化字形）关掉动画也有，不是转场带来的。见 `test/theme/app_motion_test.dart`。

## 测试

138 个测试文件，覆盖 database / models / pages / parsers / providers / services / utils / widgets。提交前应确保 `flutter analyze` 无告警、`flutter test` 全绿。

性能相关测试（`reader_performance_test.dart`、`home_shelf_performance_test.dart`）约束重建次数，修改阅读器或书架渲染逻辑时容易触发失败，需认真对待而非直接调整阈值。另见 `PERFORMANCE.md`。

## AI 面板的拆分

`widgets/ai_chat_panel.dart` 原本 2600 行，已经拆出 `widgets/ai_chat/`：

| 文件 | 内容 |
|------|------|
| `agent_source_parsing.dart` | 把工具回传的 JSON 解析成来源引用。纯函数，输入是模型给的自由格式 Map，缺字段、类型不对都要兜住 |
| `attachment_viewer.dart` | 附件全文弹层 + 分块。分块要避开代理对，切在中间会把 emoji 拆成乱码 |
| `chat_message.dart` | `ChatMsg`：历史裁剪、重试、未落库标记都挂在它身上 |
| `source_reference_list.dart` | 回复下方的来源卡片，只吃一组引用和点击回调 |
| `character_name_dialog.dart` | 生成角色人设前问角色名 |
| `persona_editor_dialog.dart` | 人格文档预览、编辑与保存草稿 |
| `persona_generated_dialog.dart` | 角色人格生成完成后的提示框：查看并编辑 / 立即启用 |
| `spoiler_choice_tile.dart` | 本书防剧透范围里的一个选项 |
| `ai_markdown_style.dart` | 回复的 Markdown 样式 |

拆出去的都是**不碰面板状态**的部分，因此各自有独立测试（`test/widgets/agent_source_parsing_test.dart`、`attachment_chunking_test.dart`、`persona_editor_dialog_test.dart` 等）。面板剩下的是状态机本身：发送循环、会话切换、人设管理、消息持久化——这些缠在 `setState` 和请求 id 上，再拆要先把状态拎出来，不是搬代码能解决的。

新增 AI 功能时：无状态的部分放 `ai_chat/` 并配测试，别再堆回面板。

## 大文件提醒

以下文件已超过合理体积，新增功能时优先考虑拆分而非继续堆积：

- `widgets/ai_chat_panel.dart`（~2160 行，已拆出上表九个文件）
- `pages/reader/reader_page.dart`（~2200 行）
- `pages/reader/paged_reader.dart`（~1100 行）
