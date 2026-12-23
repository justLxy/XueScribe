# 雪笺 XueScribe

在 Mac 上，听课看双语字幕，开会跟上每一句。

![雪笺会议模式示例，左侧是双语转录，右侧是回答建议](Resources/Brand/Meeting.png)

## 上课，开会，随时问一句

- **转录**　听英文课选 Nemotron。原文先出现，中文紧随其后。往上滚就能回看，点「回到最新」继续跟听。
- **会议**　中英文混着说，选 X-ASR。系统音频标为「对方」，麦克风标为「我」。按 **⌥⌘A**，根据刚才的对话生成回答建议。遇到算法题会给出思路和可复制的代码。回答里的标题、分点、表格、公式和代码会排好版显示。
- **问答**　输入问题，或贴一张课件截图。这个模式不采集音频。

按 **⌥⌘S** 显示或隐藏窗口。转录记录和会议中的 AI 回答自动保存在 `~/Library/Application Support/XueScribe/Transcripts/`。

## 留在 Mac 上的，和发到云端的

Nemotron 和 X-ASR 每次选一个，英译中统一用 Hy-MT3 1.8B。首次使用会下载约 2 GB 的模型，之后本地字幕可离线使用。

选用 AssemblyAI 时，音频会发往云端。使用 AI 回答时，问题、相关转录和截图可能发给所选服务。添加的参考资料也可能提前上传或缓存。

## 本地构建

需要 Apple 芯片、macOS 15 或更高版本，以及 Xcode 命令行工具。首次构建从仓库里的旧版应用包取出运行库，并从 GitHub 下载排公式用的 SwaTex。

```sh
[ -d XueScribe.app/Contents/Resources/Runtime ] || ditto -x -k XueScribe.zip .
./build.sh
open XueScribe.app
```

运行回归测试用 `Tests/run-tests.sh`。
