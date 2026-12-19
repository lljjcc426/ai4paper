# AI4Paper

在 Mac 上一边读 PDF，一边和 AI 对话。左侧管理书库与历史，中间提问，右侧看原版 PDF 或逐段中英对照。用 SwiftUI、AppKit 和 PDFKit 编写。

## 开始使用

需要 macOS 15 或更新版本和 Swift 6 工具链。本机开发可以使用 Apple Command Line Tools。在仓库目录运行以下命令即可构建、安装和打开应用。

```bash
./Scripts/build.sh "$HOME/Applications/AI4Paper.app"
open "$HOME/Applications/AI4Paper.app"
```

也可以直接运行 `./Scripts/build.sh`，产物在 `dist/AI4Paper.app`。本地构建采用临时签名，未做 Apple 公证。更新前请先退出旧版。正式版同时只运行一个副本，避免两份程序覆盖同一书库。运行时不需要 Python 或第三方 Swift 包。

首次打开会显示一份两页的自制示例。点击右上方的「双语」，无需联网即可查看逐段译文。示例独立于个人书库。

## 阅读与提问

1. **添加论文**。把一个或多个 PDF 拖到对话里，或用 `⌘O` 选文件。导入后会自动建立书库副本。连续打开的文件会排队导入，切换对话后仍会添加到原对话。同名且内容相同的 PDF 复用书库副本，内容不同的版本分开保存。也可在「我的书库」批量导入，稍后再打开。
2. **选择范围**。输入框上方显示本轮随问题发送的附件。要只问一小段，可点附件上的 × 移除整篇，再选中原文，点「引用到对话」、按 `⌘J` 或拖入对话。移除附件不会关掉原文。点击原文引文可返回对应页。双语视图的引文可回到对应段落，引用中文翻译时会标注「译文」。
3. **询问图表**。在原文工具栏选择框选按钮，在一页内拖出矩形。输入框会显示图片预览。发送前可移除，所用模型需支持图片。
4. **发送问题**。回车发送，`⇧↩` 换行。快捷问题会先填入草稿，可以改写。仅附论文直接发送会请求总结，仅附引文会请求通俗解释。需要比较多篇时，可从输入框的加号菜单或书库里的「添加到当前对话」继续添加。每段对话可独立生成和停止，连接中断后可在原问题下点「重新发送」。
5. **逐段翻译**。切换「双语」后选「翻译本段」「翻译本页」或「翻译全文」。每段译文紧接原文，右键可重译。按编号匹配译文，完成一批就保存一次。全文翻译可以停止，重新开始会跳过已译段落。

按 `⌘L` 打开书库。支持标题、作者和文件名搜索，按文件名、标题、添加时间或阅读时间排序。可以切换列表和封面，给论文加星、放进文件夹或归档。右键可编辑题录。归档保留文件与译文，可移回书库。

| 快捷键 | 操作 |
| --- | --- |
| `⌘N` | 新对话 |
| `⌘,` | 模型设置 |
| `⌘\` | 收起或显示侧栏 |
| `⌘F` | 在 PDF 中查找，回车定位 |
| `⇧⌘B` | 原文与双语切换 |
| `⌘=` / `⌘-` / `⌘0` | 放大、缩小、恢复适合宽度 |

## 连接模型

- **ChatGPT 订阅**。默认通过已登录的 [Codex CLI](https://developers.openai.com/codex/cli/) 调用。打开「模型设置」检查状态，未登录时可启动浏览器登录。也可在终端用 `codex login`，用 `codex login status` 确认登录方式。模型 ID 留空时使用 CLI 默认选择。账号需有 Codex 使用权限，额度按账号计划计算。应用使用 [非交互模式](https://developers.openai.com/codex/noninteractive/)，采用只读沙盒和临时会话，关闭 shell、联网搜索等工具。身份凭据由 [Codex 登录流程](https://developers.openai.com/codex/auth/) 管理。
- **供应商 API**。可配置 OpenAI、DeepSeek、Gemini、Anthropic、OpenRouter。每家独立保存服务地址和模型 ID，预填模型可按账号权限修改。Anthropic 使用 Messages，其余使用 Chat Completions。输入自己的密钥后，可先「测试连接」再「保存并使用」。测试、提问和翻译均可能使用额度。订阅与 API 分别计费。
- **自定义 API**。填入支持流式 Chat Completions 的基础地址和模型 ID，如本机 `http://localhost:11434/v1`。本机服务可留空密钥，远程服务使用 HTTPS。图像请求还需要模型支持视觉输入。

连接设置参考 [Roppo 的模型配置](https://github.com/pythc/agent-hub/blob/main/docs/guides/models.md)。此工程直接调用本机 Codex 或所选 API，无需运行 Roppo 服务。

## 数据与边界

- 正式版书库在 `~/Library/Application Support/AI4Paper/`。`Library.json` 保存题录、会话、草稿和连接配置，`Papers/` 保存 PDF 副本及分段译文。API Key 单独保存在 macOS 钥匙串中。导入、阅读、星标和归档均保留源文件。
- 选中或导入文件不会触发模型请求。提问时发送本轮附件提取出的文字、选段、框选图片及有限的历史对话。最近 12 条历史消息最多保留末尾 18,000 个字符。已发过的文字引用可能出现在历史中，如需隔离上下文，请新开对话。翻译只发送待译段落。
- 每轮论文正文共用约 10 万字符，按附件数均分。超出时显示「节选」，优先保留问题中指明的页码（例如「第 12–14 页」）、选段页、当前页、开头和末页，并按问题词匹配补充相关页。此规则无法保证覆盖所有证据。对照回答时请核对 PDF 原页。
- 双语视图依赖 PDF 文字层，复杂分栏、表格及公式的顺序可能有偏差。部分 PDF 缺少可识别的字体编码，双语页检测到缺字会显示提示。公式和图表可切回原文框选提问。扫描件可通过框选图片提问，暂未内置整篇 OCR。框选随当轮发出，后续需要再次查看图片时请重新框选。书库只记录框选坐标，Codex 使用的临时 PNG 会在请求结束后清理。
- 书库独立保存在本机，当前不连接 Zotero 或 Scholaread 的数据库。切换供应商时，沿用的历史消息会发送到新选择的服务。

## 开发

```bash
swift test
CONFIG=debug ./Scripts/build.sh "$PWD/.build/AI4PaperDebug.app"
```

调试版使用独立的应用标识和临时书库，路径为 `$TMPDIR/AI4Paper-Development`。自动化测试使用临时目录和内置示例，不调用付费模型。

`Sources/AI4Paper` 中的 `Documents.swift` 处理 PDF 导入与分段，`Reading.swift` 组装上下文，`Connections.swift` 对接模型，`Workspace.swift` 维护书库、会话及翻译任务。其余文件负责窗口、聊天、阅读和设置界面。

`Resources/` 已包含构建所需的图标和示例。需要修改示例时才用到 Python 的 ReportLab 和 `Scripts/MakeExample.py`。图标源文件为 `Scripts/MakeIcon.swift`，用系统 `iconutil` 将生成的 `.build/AppIcon.iconset` 转为 `Resources/AppIcon.icns`。
