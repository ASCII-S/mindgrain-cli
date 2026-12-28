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

菜单栏常驻的复习小窗，按 ⌃⌥R 呼出。只需要 Xcode 命令行工具：

```bash
app/build.sh --install && open ~/Applications/Mindgrain.app
```

第一次打开时选择已初始化的知识库。设置在 `~/.config/mindgrain/app.yml`，可以换成任何支持 ACP 的 agent：

```yaml
vault: /path/to/vault
agent:
  command: [agy, acp]
  model: gemini-helium-low   # 可不写
```

应用和 CLI 用同一份进度，可以混着用。

## 结构

- `src/commands.ts`：全部规则。CLI（`src/cli.ts`）和常驻服务（`src/serve.ts`）都调用它。
- `skills/`：在各个 agent 里使用时的对话方式。
- `src/agent.ts`：ACP 客户端。`app/`：只有界面和快捷键，通过 `mindgrain serve` 使用核心。

检查：`pnpm typecheck && pnpm test`

名称暂定，公开发布前再查商标。
