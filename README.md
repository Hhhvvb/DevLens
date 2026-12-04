# DevLens

**在同一个 AI 会话里结对读代码。**

DevLens 是一个 iOS 源码问答工具。你可以在会话里导入公开 GitHub 仓库，或上传源码和文档，让 AI 找到相关实现，再点开来源核对。想让队友一起看，就邀请对方加入原会话。队友可以查看已有问答和引用，并接着提问。

[体验示例](#体验示例) · [项目功能](#项目功能) · [工作原理](#工作原理) · [快速开始](#快速开始) · [项目结构](#项目结构)

## 体验示例

以 Python HTTP 客户端 HTTPX 为例。先导入仓库，问客户端遇到 HTTP 302 时的默认行为，再邀请好友在原会话里追问怎样只为一次请求开启跳转。 [示例仓库 encode/httpx](https://github.com/encode/httpx)

| 导入 GitHub 仓库 | 一个人先问 | 打开源码片段 |
| :---: | :---: | :---: |
| [<img src="docs/images/httpx-01-import.png" width="240" alt="在会话内粘贴 encode/httpx 的 GitHub 仓库地址">](docs/images/httpx-01-import.png) | [<img src="docs/images/httpx-02-chat.png" width="240" alt="消息附有 HTTPX 仓库卡片，回答下方可查看本轮来源">](docs/images/httpx-02-chat.png) | [<img src="docs/images/httpx-03-source.png" width="240" alt="源码详情显示 httpx/_client.py 的路径和原始行号">](docs/images/httpx-03-source.png) |

| 邀请好友加入 | 好友接受邀请 | 好友在原会话追问 |
| :---: | :---: | :---: |
| [<img src="docs/images/httpx-04-invite.png" width="240" alt="会话所有者确认邀请好友，并看到共享历史消息和引用源码的提示">](docs/images/httpx-04-invite.png) | [<img src="docs/images/httpx-05-accept.png" width="240" alt="好友在会话邀请列表中可接受或拒绝邀请">](docs/images/httpx-05-accept.png) | [<img src="docs/images/httpx-06-follow-up.png" width="240" alt="好友视角中，追问如何只让一次 GET 请求跟随跳转，DevLens 给出调用示例和来源">](docs/images/httpx-06-follow-up.png) |

1. **导入仓库。** 在聊天输入区点「+ → 导入 GitHub 仓库」，粘贴仓库首页地址，等资料卡片显示「已加入会话」。
2. **问一个具体问题。**「用 `httpx.Client()` 创建客户端后，调用 `client.get()` 遇到 HTTP 302，默认会自动跳转吗？」点「查看来源」可打开本轮检索到的文件片段。示例中的回答也指出了构造函数的默认值定义未被检索到。
3. **在原会话里继续问。** 点聊天页右上角的邀请按钮，选择好友。好友在「会话 → 会话邀请」接受后，追问「如果只想让刚才那一次 GET 请求自动跳转，应该怎么写？」DevLens 给出 `client.get(url, follow_redirects=True)`，并说明这个参数只影响本次请求。

[用两个账号体验共享会话](docs/DEVELOPMENT.md#体验共享会话)

## 项目功能

[![DevLens 功能导图，包含共享会话、源码问答、流式回答、账号与好友](docs/images/devlens-features.png)](docs/images/devlens-features.png)

- **共享会话**。会话所有者可以邀请好友。接受邀请后，好友可以查看已有问答和参考源码，也可以继续提问。App 在前台同步会话变更和未读数。
- **导入会话资料**。可从输入区导入公开 GitHub 仓库，或多选上传本地文件。后端异步解析并建立索引，App 显示导入状态，并在提问消息下展示新加入的资料卡片。
- **源码与文档问答**。来源页保留当轮提供给模型的片段。源码显示文件路径和原始行号，带页码的文档可按页定位。
- **流式回答**。聊天页逐步显示 Markdown 和代码块，支持复制代码或中途停止。离开 App 时，运行中的后端 worker 可以继续生成，重新进入会话就能看到最新进度。

## 工作原理

[![DevLens 工作原理图，两位成员通过 FastAPI 同步问答，生成 worker 从 SQLite 领取任务、从 Chroma 检索源码并调用 DeepSeek](docs/images/devlens-architecture.png)](docs/images/devlens-architecture.png)

1. **准备会话资料。** FastAPI 登记上传或 GitHub 导入任务。文件导入 worker 读取本地上传的文件，或下载公开仓库默认分支的指定提交，解析和切分后将片段及向量写入 Chroma，并把索引关联到会话。 [文件导入](backend/source_import_service.py)
2. **创建生成任务。** UIKit 客户端把问题和会话历史提交给 `/v1/generations`。FastAPI 检查会话访问权限，确定该会话使用的索引，再把任务和消息持久化到 SQLite。同一个请求可以用原 `request_id` 重试。 [生成入口](backend/main.py#L683)
3. **检索并生成。** 生成 worker 用当前问题和最近的历史问题辅助检索。检索结合关键词与向量相似度，用 RRF 合并候选，再用 CrossEncoder 重排。命中的片段连同对话上下文交给 DeepSeek，worker 持续保存回答进度。 [生成流程](backend/generation_worker.py) · [检索实现](backend/code_retriever.py) · [历史问题如何参与检索](backend/retrieval_service.py)
4. **同步问答进度。** 聊天页可以订阅生成任务的 SSE 快照，重连后收到最新版本。共享会话通过另一条 SSE 通道通知成员客户端有更新，客户端再从服务端读取消息。 [任务快照](backend/main.py#L795) · [会话更新](backend/main.py#L1120)

检索在本地运行，命中的源码或文档片段会连同问题和对话上下文发送给 DeepSeek。 [模型上下文](backend/llm_service.py#L23)

## 快速开始

准备一台 Mac，安装 Xcode 27、iOS 27 模拟器运行时和 Python 3.12，并准备 DeepSeek API Key。检索模型首次运行时会下载到本地。首次注册需要 Mailpit 收取本地验证邮件。

### 1. 安装后端依赖

从仓库根目录执行以下命令。

```bash
cd backend
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
```

在 `backend/.env` 中设置密钥。该文件已被 Git 忽略。

```dotenv
DEEPSEEK_API_KEY=你的密钥
```

### 2. 建立源码索引并启动服务

以下命令均在 `backend/` 下运行。新开终端后，先执行 `source .venv/bin/activate`。

| 顺序 | 命令 | 就绪标志 |
| --- | --- | --- |
| 1. Chroma | `chroma run --path .chroma --host 127.0.0.1 --port 8001` | 保持终端运行 |
| 2. 建索引 | `python build_index.py` | 输出索引片段数量后退出 |
| 3. API | `python -m uvicorn main:app --reload --env-file .env --host 0.0.0.0 --port 8000` | 出现 `Application startup complete` |
| 4. 生成 worker | `python generation_worker.py` | 出现「后台执行器已就绪」 |
| 5. 文件导入 worker | `python source_import_worker.py` | 出现「文件导入执行器已就绪」 |

建索引的终端可以接着运行 API。Chroma、API 和 worker 各自保持运行。打开 [健康检查](http://127.0.0.1:8000/health)，确认返回 `"status": "ok"`。

### 3. 在模拟器里完成第一次问答

1. 首次注册时，用 Homebrew 安装 Mailpit（`brew install mailpit`），在独立终端运行 `mailpit --listen 127.0.0.1:8025 --smtp 127.0.0.1:1025`。已有验证账号可以直接登录。
2. 用 Xcode 打开 `ios/DevLens/DevLens.xcodeproj`，选择 iPhone 模拟器，按 `⌘R`。
3. 在登录页点「创建账号」，提交后打开 [Mailpit 收件箱](http://127.0.0.1:8025) 复制验证 Token。回到 App 验证邮箱，然后登录。
4. 在「会话」点「新建」，按[体验示例](#体验示例)导入 `encode/httpx`。导入完成后发送示例问题，看到回答后点「查看来源」，打开片段核对文件路径和原始行号。

如果 Mailpit 收件箱无法打开，先确认 `mailpit` 命令仍在运行，再从 Mac 浏览器打开收件箱。如果导入或回答一直排队，分别查看文件导入 worker 或生成 worker 的终端。用 iPhone 真机时，按开发指南调整 API 监听地址和 App 配置。 [真机配置](docs/DEVELOPMENT.md#iphone-真机)

## 项目结构

```text
DevLens/
├── ios/DevLens/
│   ├── DevLens.xcodeproj
│   └── DevLens/
│       ├── Views/             # UIKit 聊天、会话、好友与源码页面
│       ├── ViewModels/        # 生成任务、会话事件与账号状态
│       ├── Services/          # API、SSE、Markdown 与认证
│       └── Storage/           # 本地会话缓存与登录凭据
├── backend/
│   ├── main.py                # FastAPI 路由与 SSE
│   ├── conversation_store.py  # 会话、成员、邀请与已读位置
│   ├── generation_store.py    # 持久化生成任务和会话消息
│   ├── generation_worker.py   # 执行任务并保存生成进度
│   ├── source_import_worker.py  # 领取文件和 GitHub 导入任务
│   ├── source_import_service.py  # 解析资料、建索引并关联会话
│   ├── build_index.py         # 构建 Chroma 源码索引
│   ├── code_retriever.py      # 混合检索与重排
│   ├── llm_service.py         # 构造上下文并调用 DeepSeek
│   └── tests/
└── docs/
    ├── DEVELOPMENT.md        # 本地开发与接口指南
    └── images/                # iOS 模拟器截图与项目示意图
```

[开发指南](docs/DEVELOPMENT.md)包含双账号演示、真机配置、索引更新、后端接口和测试。服务启动后也可以查看 [FastAPI 接口文档](http://127.0.0.1:8000/docs)。

## 已完成功能

### 会话资料导入

- **导入公开 GitHub 仓库。** 从「+」菜单粘贴仓库首页地址。后台按导入时解析到的提交下载源码并建立索引，完成后显示「已加入会话」。
- **上传本地文件。** 支持多个源码文件、UTF-8 文本、ZIP，以及 PDF、图片和部分 Office 文档。文档使用 Docling 提取文字，PDF 和图片支持 OCR。导入完成后，新资料会在提问消息下显示，也可供同一会话后续检索。 [文件解析](backend/source_import_parser.py) · [文档解析](backend/document_parser.py)

### 聊天与源码阅读

- **浏览流式回答。** 生成时自动跟随最新内容，向上浏览旧消息时暂停跟随，滑回底部附近后恢复。也可以点「回到最新」直接返回。输入区支持键盘避让，拖动或点按消息列表可收起键盘。
- **阅读和复制回答。** AI 回答支持 Markdown 标题、强调、列表、引用和代码块。代码块显示语言并可单独复制，长按消息可以复制整条内容。生成状态和错误提示独立于正文显示。
- **查看参考源码。** 可以从回答打开来源列表，按文件路径和原始行号查看当轮参考的片段。源码详情支持文本选择、复制、动态字体和系统浅色或深色外观。

### 账号与共享会话

- **账号与好友。** 在 App 内完成注册、邮箱验证和登录，也可设置头像。在「我的 → 好友」可按邮箱发起好友申请，也可处理收到的申请。
- **从个人会话开始协作。** 会话所有者可以邀请好友加入。发送前，App 会提示好友接受后可查看历史消息和参考源码。好友可以在「会话 → 会话邀请」接受或拒绝，接受后可接着原来的讨论提问。
- **区分成员与未读消息。** 会话列表分为「个人」和「共享」，聊天里用「我」、成员昵称和「DevLens」区分发言者。App 在前台同步会话和未读数，浏览到最新消息后自动记录已读位置。

### 生成任务与恢复

- **停止和中断处理。** 可以中途停止生成并继续提问。生成停止或异常中断时，界面保留已有回答，并显示对应状态。
- **重新进入时接上进度。** SQLite 保存会话消息、成员关系和生成任务，iOS 按账号缓存会话。离开 App 后，服务端 worker 仍可继续生成，重新打开会话时通过 SSE 获取最新快照。创建请求可复用原 `request_id` 重试。
- **管理多轮上下文。** 问答会携带相关历史，检索也会参考近期问题。历史消息有条数和长度限制，达到限制后可以新建会话继续。

## 当前代码库问答范围

默认索引用于尚未导入资料的会话，覆盖 DevLens 仓库里的三份源码。会话导入资料后，问答会检索该会话已关联的资料索引。 [`SOURCE_FILES`](backend/repo_context.py#L9-L13)

- [`backend/main.py`](backend/main.py)
- [`ios/DevLens/DevLens/Services/Networking/APIClient.swift`](ios/DevLens/DevLens/Services/Networking/APIClient.swift)
- [`ios/DevLens/DevLens/ViewModels/QuestionViewModel.swift`](ios/DevLens/DevLens/ViewModels/QuestionViewModel.swift)

### 分块与检索

源码先按最多 **40 行**切分，相邻片段重叠 **8 行**，过长的片段按模型输入限制继续拆分。源码保留文件路径和原始行号，文档片段保留文件名及可用页码。`intfloat/multilingual-e5-small` 在本地 CPU 生成向量，片段和向量保存在 Chroma 的 `backend/.chroma`。向量模型和重排模型在首次使用时下载。 [分块实现](backend/repo_context.py#L57) · [建索引脚本](backend/build_index.py)

1. 对单个查询，每个索引的关键词检索和向量检索默认各取最多 **6 个候选**。关键词排序按词项重合计数。
2. 用 RRF 合并各索引的候选，再用 `cross-encoder/mmarco-mMiniLMv2-L12-H384-v1` 重排。
3. 最终最多 **3 个片段**与问题和对话上下文一同交给 DeepSeek。多轮问答会额外选取最多两个不同的近期历史问题，合并这些查询的结果后再确定最终片段。

[混合检索](backend/code_retriever.py) · [历史问题如何参与检索](backend/retrieval_service.py)

### 来源与更新索引

「查看来源」显示当轮实际提供给模型的片段。同一文件可以出现多次，每个片段都有自己的行号范围。结果可能漏检或排序不准，回答中的引用需要结合源码核对。检索结果为空时，后端直接返回说明，省去模型调用。[生成与提示词](backend/llm_service.py)

要更新默认索引，保持 Chroma 运行，先停止 API、生成 worker 和查询程序。在 `backend/` 中激活虚拟环境，运行 `python build_index.py`，再启动服务。导入的 GitHub 索引对应导入时的提交，可以在新会话里再次导入仓库来检索更新后的版本。 [更新和验证索引](docs/DEVELOPMENT.md#更新或单独验证索引)
