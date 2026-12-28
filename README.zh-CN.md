<div align="center">

# ReadPop

**在 macOS 任意软件里选中文字或文件（EPUB / Markdown / TXT），按 `⌃S`，弹出极简原生悬浮窗实时跟读。**

[![CI](https://github.com/StudentWenhua/ReadPop/actions/workflows/ci.yml/badge.svg)](https://github.com/StudentWenhua/ReadPop/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Swift Native](https://img.shields.io/badge/Swift-Native%20AppKit-F05138?logo=swift&logoColor=white)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

[English](README.md) · [TTS 引擎配置](docs/PROVIDERS.md) · [参与贡献](CONTRIBUTING.md)

</div>

<p align="center">
  <img src="docs/assets/demo.gif" alt="ReadPop 实时跟读、EPUB 与资料库演示" width="760" />
</p>
<p align="center">
  <img src="docs/assets/light.png" alt="ReadPop 浅色模式 — 阅读与章节导航" width="375" />
  <img src="docs/assets/dark.png" alt="ReadPop 深色模式 — 内置资料库" width="375" />
</p>

**ReadPop** 是一款极轻量的纯原生 Swift / AppKit macOS 听读工具。无 Electron 臃肿体积、无 Python 启动器、无后台常驻、无订阅付费——在任意软件里选中文字或在 Finder 选中文件（`.epub` / `.md` / 各类纯文本），按 **`Control + S`** 立刻弹出悬浮跟读窗，支持跨章连续滚动与逐句视觉居中高亮，点击顶栏书签即可加入内置「**资料库**」自动记忆章节与句子进度，听完按 **`Esc`** 彻底退出。

---

## 30 秒快速上手

### 1. 一键安装（自动绑定 `Control + S`）

需要 **macOS 14+** 与 Xcode 命令行工具（`xcode-select --install`，**无需**安装完整 Xcode）。

```bash
# 1. 安装默认的免费神经网络语音引擎（若改用 OpenAI / 本地 TTS 则可跳过）
uv tool install edge-tts
# 或：pipx install edge-tts

# 2. 克隆、本地编译（约 4 秒）、注册原生系统服务并自动绑定 Control + S / Control + Shift + S
git clone https://github.com/StudentWenhua/ReadPop.git
cd ReadPop
./scripts/install.sh
export PATH="$HOME/.local/bin:$PATH"  # 让当前终端能找到 readpop
```

`install.sh` 会自动本地编译 `~/Applications/ReadPop.app`、软链 `~/.local/bin/readpop`、注册原生 macOS 服务与文档类型（`LSHandlerRank = Alternate`，不劫持默认打开方式）、**自动绑定 `Control + S`（`⌃S`，选字/选文件朗读）与 `Control + Shift + S`（`⌃⇧S`，剪贴板文字/文件朗读）**，并执行 `readpop --doctor` 自检确认就绪。

### 2. 怎么用？

1. 在**任意软件**中**选中文字**或在 Finder **选中文件**（`.epub`、`.md`、纯文本）按 **`Control + S`（`⌃S`）**——或**复制文字 / 文件后按 `Control + Shift + S`（`⌃⇧S`）**直接朗读剪贴板；也支持直接拖入文件、Finder「打开方式」，或通过 Spotlight 打开 **ReadPop** 浏览「资料库」。
2. 悬浮跟读窗即刻弹出并开始朗读。
3. 按 **`空格`** 暂停/继续、**点击任意句子**直接跳转、点击右上角书签/资料库图标收藏与续播、按 **`[` / `]`** 调 `0.5×`–`3.0×` 倍速、点顶栏 **`⋯`** 调字号（`12–28 pt`）/切界面语言/打开配置，听完按 **`Esc`** 彻底关闭、后台零残留。

> [!NOTE]
> **如果刚装完在当前已打开的软件里按 `⌃S` 或 `⌃⇧S` 暂未触发**：切换一次窗口或重开该软件，让 macOS 刷新已注册的服务快捷键即可。若遇到某些 Electron 面板或特殊 PDF 阅读器未将选区传给系统服务，复制文字后直接按 **`Control + Shift + S`（`⌃⇧S`）**（或在终端运行 `readpop --clipboard`）即可朗读剪贴板。

<details>
<summary><strong>想修改或手动核对全局快捷键？</strong></summary>

#### 方式 A — 终端一行命令改绑（最快捷）

```bash
readpop --bind-shortcut "control+l"
readpop --bind-shortcut "control+shift+l" --clipboard
```

#### 方式 B — 在 macOS 系统设置中手动修改

1. 终端一行命令直达键盘设置（或手动打开 **系统设置 → 键盘**）：
   ```bash
   open "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
   ```
2. 点击 **键盘快捷键…**，在弹出窗口左侧选择 **服务（Services）**。
3. 展开 **`文本（Text）`** 找到 **`ReadPop`**（`⌃S`），展开 **`通用（General）`** 找到 **`ReadPop Clipboard`**（`⌃⇧S`），确认左侧勾选框已开启。
4. **双击该行最右侧的快捷键区域**（显示 `⌃S`、`⌃⇧S` 或 `无 / none` 的位置），按下想要的新组合键，然后点击右下角 **完成（Done）**。
5. 切换一次窗口使新快捷键生效。

> **切勿绑定单纯的 `Option + 字母`（如 `⌥S`）**：macOS 文本输入层会将其优先拦截为特殊符号（如 `ß`），导致服务无法触发。推荐保留 `Control + S`（`⌃S`），两键顺手且不与 `⌘S` 保存冲突。
>
> 苹果官方说明：[在 Mac 上的 App 中使用服务（Apple 支持）](https://support.apple.com/zh-cn/guide/mac-help/mchlp1012/mac)。

</details>

---

## 为什么选择 ReadPop？

| 方案 | 全局划词朗读 | 自然神经网络音色 | 逐句高亮与播控 | 资源占用 | 成本 |
| :--- | :---: | :---: | :---: | :--- | :--- |
| macOS 自带朗读 | 支持 | 偏机械（系统音色） | 基础高亮 | 系统内置 | 免费 |
| Speechify / NaturalReader | 支持 | 支持 | 支持 | 较重客户端 + 后台驻留 | 付费订阅 |
| 纯命令行 `edge-tts` | 需自写脚本 | 支持 | 无界面 / 无法暂停 | 极轻 | 免费 |
| **ReadPop** | **支持（自动绑 `⌃S` + CLI）** | **支持（可插拔引擎）** | **零抖动高亮 + EPUB 与资料库** | **~1.5 MB 原生、零常驻** | **开源（GPL-3.0）** |

## 核心特性

- **EPUB / Markdown / 超大 TXT 长资料阅读与自包含资料库**：零第三方依赖纯 Swift 实现 EPUB 2/3 及 Apple Books 解包 `.epub/` 解析（系统 `Compression` 按需懒解压 + `libxml2`）与最大 100 MB 纯文本自动分章懒加载，支持滑动窗口跨章连续无限滚动、可搜索层级目录 Popover 与内置「**资料库**」（Spotlight 或顶栏直达），手动收藏后保存独立副本，原文件移动或删除依然稳定续播。
- **纯原生 macOS 质感**：基于 `NSPanel` 与 `NSVisualEffectView` 打造，浅/深色外观动态适配、无 Dock 图标打扰（`LSUIElement`）、自动记忆窗口位置与置顶状态；顶栏极简 **`⋯`** 菜单支持调字号、即时切换 **8 种界面语言**（英 / 简中 / 繁中 / 日 / 韩 / 西 / 法 / 德）与直达配置文件。
- **零抖动居中跟读**：保留自然段落排版，已读内容温和退暗、当前句采用逐行视觉居中的圆角胶囊高亮（多行长句同样不漏行、不重排），鼠标悬停预览句界，手动滚轮翻看时自动礼让。
- **直觉化真实播控**：基于 `AVAudioPlayer` 实现瞬时 `空格` 暂停与续播、点哪句读哪句、逐句/逐段步进、`0.5×`–`3.0×` 实时变速、全语言统一极简音色名（`Emma (EN)`、`Yunxi (ZH)`、`Nanami (JA)` 等）与并行预取无缝衔接。
- **Markdown 友好清洗**：自动剥离 YAML frontmatter、Obsidian `[[双链]]`、链接、标题、表格与强调符号，对着源码也能听出顺滑正文。
- **可插拔的已验证引擎**：内置免费 `edge-tts`、标准 `openai-compatible`（OpenAI / 硅基流动 / 本地 Kokoro-FastAPI / LocalAI 等）与防注入自定义 `command` 引擎，均经离线 CI 验证。

---

## 面向 AI Agent 与自动化工作流

如果你通过 Claude Code / Codex / Cursor / Antigravity 等 AI Agent 自动检索并安装本工具，ReadPop 提供完全非交互式的安装与结构化自检：

```bash
# 非交互式一键安装（本地编译 + 注册服务 + 自动绑定 Control + S）
./scripts/install.sh

# 退出码 0 表示二进制与引擎通过本地检查；快捷键绑定需查看 services 字段
readpop --doctor --json

# 验证已安装的 CLI 能拉起窗口、热切换选区并退出
./tests/smoke_test.sh
```

**常用安装与 CLI 参数：**

```bash
./scripts/install.sh --shortcut "control+l"   # 安装时指定自定义全局快捷键
./scripts/install.sh --no-shortcut            # 跳过自动绑定系统服务快捷键
./scripts/install.sh --skip-service           # 仅安装 App 与 CLI

readpop --doctor                              # 人类可读的环境自检报告
readpop --doctor --json                       # 供 Agent / 脚本解析的 JSON 自检报告
readpop --bind-shortcut "control+l"           # 命令行一键修改划词全局快捷键
readpop --bind-shortcut "control+shift+l" --clipboard  # 修改剪贴板全局快捷键
readpop book.epub                             # 直接朗读本地 EPUB / Markdown / 纯文本文件
readpop --library                             # 直接打开资料库视图
readpop --clipboard                           # 直接朗读当前剪贴板文字或文件
readpop --text "直接朗读这段文字。"             # 直接传入文本朗读
echo "管道文本测试。" | readpop                 # 从标准输入读取（为空时回退剪贴板）
readpop --stop                                # 停止朗读并关闭悬浮窗
readpop --config                              # 打开 ~/.config/readpop/config.json
readpop --config-path                         # 打印配置文件路径
readpop --version                             # 查看版本
```

---

## 快捷键一览

| 快捷键 | 功能 |
| :--- | :--- |
| `Control + S` *（全局）* | 呼出并朗读选中文字或 Finder 选中文件 / 切换新内容 / 同内容暂停与继续 |
| `Control + Shift + S` *（全局）* | 随时随地朗读当前剪贴板里的文字或文件 |
| `空格` | 暂停 / 继续 |
| 点击任意句子 | 立即跳转到该句朗读 |
| 拖选 / 双击 + `⌘C` | 自由选中并复制文字（未选字时按 `⌘C` 复制当前高亮句，`⌘A` 全选） |
| `←` / `→` | 上一句（当前句播放超 1.8 秒先重听本句） / 下一句（无缝跨章） |
| `↑` / `↓` | 上一段 / 下一段（无缝跨章） |
| `[` / `]` | 降速 / 加速（`0.5×` – `3.0×`，步进 `0.25×`） |
| `⌘+` / `⌘-` / `⌘0` | 放大 / 缩小 / 重置字号（`12–28 pt`） |
| `⌘,` | 打开 `~/.config/readpop/config.json` |
| `Esc` / `⌘W` / `⌘Q` | 从资料库返回朗读页（`Esc`），或停止朗读并关闭窗口 |

---

## 配置与 TTS 引擎

用户偏好保存在 `~/.config/readpop/config.json`，点击顶栏 **`⋯` → 打开配置文件…**（或按 `⌘,` / 终端执行 `readpop --config`）即可编辑；也可直接在 **`⋯`** 菜单里即时切换界面语言。

```json
{
  "provider": "edge-tts",
  "voice": "zh-CN-YunxiNeural",
  "speed": 1.0,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto"
}
```

- `"language"` 支持 `"auto"`（跟随 macOS 系统语言）或 `en`、`zh-Hans`、`zh-Hant`、`ja`、`ko`、`es`、`fr`、`de`。
- 三大 TTS 引擎完整复制即用配置请参阅 **[docs/PROVIDERS.md](docs/PROVIDERS.md)**：
  1. **`edge-tts`**：安装 CLI 后免费使用，无需 API Key。
  2. **`openai-compatible`**：标准 `POST {base_url}/audio/speech`，支持 `env:VAR_NAME` 环境变量密钥，兼容 OpenAI、硅基流动、本地 Kokoro-FastAPI、LocalAI、One-API 等。
  3. **`command`**：支持安全 `argv` 参数模板与 `READPOP_*` 环境变量模式，可零侵入接入任意本地或自定义脚本引擎。

---

## 常见问题排查

<details>
<summary><strong>先跑一条 <code>readpop --doctor</code></strong></summary>

`readpop --doctor` 会一次性检查二进制路径、`config.json`、TTS 引擎、已安装的系统服务以及绑定的快捷键，若有缺失会直接给出修复命令。

</details>

<details>
<summary><strong>全局快捷键 <code>⌃S</code> 没反应</strong></summary>

1. 运行 `readpop --doctor`，确认服务已注册且已绑定 `Control + S (⌃S)`。
2. 刚安装完时，请先切换一次窗口或重开当前软件，让 macOS 刷新服务快捷键缓存。
3. 切勿绑定单纯的 `Option + 字母`（如 `⌥S`），macOS 文本区会将其拦截为特殊字符。
4. 如果软件未向系统服务提供选区，复制文字后直接按 **`Control + Shift + S`（`⌃⇧S`）**（或在终端运行 `readpop --clipboard`）即可朗读剪贴板。

</details>

<details>
<summary><strong>找不到 <code>edge-tts</code> 或网络 / 代理受限</strong></summary>

通过 `uv tool install edge-tts`（或 `pipx install edge-tts`）安装；若安装在非默认路径，在 `~/.config/readpop/config.json` 中配置 `"edge_tts_bin"` 即可。离线或网络受限环境可切换至本地 `openai-compatible`（Kokoro-FastAPI / LocalAI）或本地 `command` 引擎，详见 [docs/PROVIDERS.md](docs/PROVIDERS.md)。

</details>

---

## 卸载

```bash
./scripts/uninstall.sh                  # 卸载程序与系统服务（保留配置与资料库）
./scripts/uninstall.sh --purge-config   # 连同 ~/.config/readpop 一并删除
./scripts/uninstall.sh --purge-library  # 连同 ~/Library/Application Support/ReadPop 资料库一并删除
```

## 本地开发与测试

```bash
./scripts/build.sh        # 编译 ./build/ReadPop.app（Swift 6 严格并发零警告）
./tests/run_tests.sh      # 运行离线单测、Mock HTTP、快捷键与防泄漏测试（同 CI）
./tests/smoke_test.sh     # 运行实机拉起 / SIGUSR1 热切换 / 退出清理冒烟测试
```

详见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 使用说明

默认 `edge-tts` 引擎调用微软 Edge 在线朗读服务，仅适用于个人辅助阅读场景。如需商业或高并发使用，请配置官方授权的 `openai-compatible` 接口或本地 `command` 语音引擎。

## 开源协议

Copyright © 2026 [StudentWenhua](https://github.com/StudentWenhua)。基于 [GNU General Public License v3.0](LICENSE) 开源。
