# Mindgrain

用 AI 辅助获取资料、理解和记忆，让知识真正进入大脑，而不只是存进笔记。

- 范围与路线：[SCOPE.md](SCOPE.md)

## 安装

需要 Node 24 以上。

```bash
pnpm install
ln -s "$PWD/src/cli.ts" ~/.local/bin/mindgrain
ln -s "$PWD"/skills/* <agent 的 skill 目录>/
cd <知识库> && mindgrain init          # 先看配置草稿，加 --write 保存
```

## 使用

在知识库里对 agent 说：

- “复习”“复习 某个文件夹”“今天复习了什么”“复习进度”（mindgrain-review）
- “带我读这份资料”“继续读”（mindgrain-learn）
- “给这篇笔记出题”“处理待解问题”（mindgrain-create）

文档头部的 `prerequisites` 记直接前置知识，例如 `["[[inode 是什么]]"]`。前置没学会时，依赖它的新题先不出。

文件名就是问题的卡片可以直接复习；普通笔记要先出题，问答写在文档头部。

- CLI 管排期、进度和文档头部的问答；agent 读正文、提问和评判。
- 进度在知识库的 `.mindgrain/progress.jsonl`，复习不改动文档。
- 全部命令见 `mindgrain --help`。

## Mac 应用

独立安装，核心和 Node 都打包在内。编译只需要 Xcode 命令行工具、Node 和 pnpm：

```bash
app/build.sh --install    # 装到“应用程序”
app/build.sh --dmg        # 生成安装包 app/build/Mindgrain.dmg（没有公证）
```

平时停在刘海两侧，左边是图标，右边是今天剩余的题数；鼠标移上去会变成一团跟着走的光，免得箭头被刘海挡住；点击展开，再点一下刘海、点别处或按 Esc 收回，右键可以打开设置或退出。没有刘海的屏幕上是顶部的一个小条。

| 快捷键 | 作用 |
|---|---|
| ⌃⌥R | 复习 |
| ⌥Q | 对选中的文字提问（首次使用要授权“辅助功能”） |
| ⌃⌥S | 框选截图提问（首次使用要授权“录屏”） |

快捷键可以在设置里改，立刻生效。

收下的内容先放在本机的“待整理”。聊明白后点“沉淀成卡片”，看过草稿再写进知识库，写入后可以撤回，第二天开始复习。AI 会建议挂到哪个目录的哪个分支，确认后一起写入。

“提问”页最上面可以直接问知识库（没选中文字时按 ⌥Q 也会到这里）：AI 先从笔记里找答案，每句标出出处，点编号打开原文；笔记里没有的会单独标明是补充。可以接着问，也可以沉淀成新卡片。只保留最近一次，要留下就点“先留着”。

“笔记”里可以搜索任意一篇，改内容、改题目或删除；复习时也可以点“修改”。改题目会更新所有指向它的链接，进度不丢；删除是移到废纸篓。都先看改动再确认，最近一次可以撤回。

### 更换 agent

在设置里添加任何支持 [ACP](https://agentclientprotocol.com) 的 agent，填它的启动命令即可；复习、提问、写作可以各用各的 agent 和模型。设置存在 `~/.config/mindgrain/app.yml`。

agent 只收到文字和截图、只返回文字，读写文件都由核心完成，所以换谁行为都一样。

## 结构

- `src/commands.ts`：全部规则。CLI（`src/cli.ts`）和常驻服务（`src/serve.ts`）都调用它。
- `src/notes.ts`：写文档、改名、删除的预览、写入和撤回。`src/inbox.ts`：待整理。
- `src/recall.ts`：为一个问题找出相关的笔记和段落。
- `src/agent.ts`：ACP 客户端。`src/app.ts`：应用设置。
- `skills/`：在各个 agent 里使用时的对话方式。
- `app/`：Mac 界面、快捷键、取词和截图，通过 `mindgrain serve` 使用核心。

检查：`pnpm typecheck && pnpm test`

名称暂定，公开发布前再查商标。
