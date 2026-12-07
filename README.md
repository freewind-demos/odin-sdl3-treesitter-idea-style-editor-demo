# Odin SDL3 Tree-sitter IDEA Style Editor Demo

## 简介

这是一个使用原生 **Odin + SDL3 + stb_truetype + Tree-sitter C 静态库** 从零构建的桌面端 IDEA 风格代码编辑器 Demo，完整对齐 33 条核心快捷键行为规范。支持 TypeScript、Python、Rust、Go 四种语言的真实 Tree-sitter AST 解析、官方 `highlights.scm` 语法高亮、代码结构大纲（`Cmd+F12` / `Ctrl+Up/Down`）、AST 逐层扩缩选区（`Cmd+E` / `Shift+Cmd+E`）、跳过注释/字符串的括号栈跳转（`Cmd+[` / `Shift+Cmd+[` / `Cmd+]`）、IDEA 可逆列扩展多光标（`Ctrl+Shift+Up/Down`）、同词多光标递增/回退/全选（`Ctrl+G` / `Ctrl+Shift+G` / `Ctrl+Cmd+G`）、内嵌查找替换、行号跳转、IDEA 无选区按行复制与剪切（多光标按行号去重、可撤销）、能力驱动快捷键裁剪（`Plain Text` 退化演示）以及右侧单个快捷键实时录制与冲突检测面板。

## 快速开始

### 环境要求

- macOS（已安装 Xcode Command Line Tools / `cc`）
- Odin（2025-12+，自带 `vendor:sdl3` 与 `vendor:stb/truetype`）
- SDL3 动态库（例如通过 Homebrew 安装 `brew install sdl3`，位于 `/usr/local/lib` 或 `/opt/homebrew/lib`）

### 运行

```bash
cd odin-sdl3-treesitter-idea-style-editor-demo
# 1. 编译 Tree-sitter 核心及四种语言解析器为静态库
bash scripts/build_treesitter.sh
# 2. 运行核心引擎与 Tree-sitter 集成测试
odin test tests
# 3. 构建并启动桌面 GUI 应用
odin build src -out:build/odin-sdl3-idea-editor -extra-linker-flags:"-L/usr/local/lib"
./build/odin-sdl3-idea-editor
```

也可以直接执行一键脚本完成编译与启动：

```bash
bash scripts/run.sh
```

## 注意事项

- 在 macOS 上通过 SDL3 的物理扫描码 `SDL_Scancode` 与修饰位 `SDL_Keymod` 捕获按键，避免按住 `Option` 键导致字符变形（如 `Opt+L`、`Opt+Y`）或系统浏览器抢占 `Cmd+F12`、`Cmd+Shift+[`、`Cmd+R` 等组合键的问题。
- 字体渲染采用 `vendor:stb/truetype` 动态加载 macOS 系统等宽字体（`Menlo.ttc` / `SFNSMono.ttf`）与中文回退字体（`PingFang.ttc` / `STHeiti Medium.ttc`），并按 Retina Display Scale 实时光栅化至 GPU 图集；中英文混排光标定位与 `SDL_SetTextInputArea` 输入法候选窗跟随均已精确对齐。
- 切换到 `Plain Text` 模式时，依赖语言语义端口的 `Cmd+/`（行注释）、`Alt+Cmd+L`（格式化）、`Cmd+F12` / `Ctrl+Up` / `Ctrl+Down`（大纲）会自动停用并在右侧 Keymap 面板中标记为「裁剪」，不再拦截按键。
- 所有自定义快捷键与“跳转选中”控制符设置统一读写当前仓库根目录下的 `keymap.json`（优先由编译期 `#directory` 向上定位仓库根，并支持从工作目录向上查找 `.git` / `README.md` 回落），不写入系统全局 `~/.config`。

## 教程

1. **关键概念与架构分工**
   - **纯 Odin 文档与状态机内核（`src/engine`）**：完全不依赖 SDL3 与 UI 框架，使用 UTF-8 字节偏移与码点列号处理文本，覆盖规范化多选区、33 条命令元数据表、物理键位匹配协议（精确匹配优先于剥离选中修饰键匹配）、冲突检测、可逆列光标、选区/括号/匹配项三套可逆历史栈以及 200 步 Undo/Redo 栈，并通过 `odin test` 零泄漏验证。
   - **Tree-sitter C 桥接与多语言端口（`third_party/ts_shim.c` & `src/lang`）**：将 Tree-sitter 核心运行时与 TypeScript、Python、Rust、Go 解析器编译为单一静态库 `build/libtree_sitter_bundle.a`，编译期内嵌官方 `highlights.scm` 查询，通过 `LanguageSemantics` 端口统一驱动语法高亮、AST 祖先作用域收集、注释/字符串非代码区间隔离以及结构大纲提取。
   - **Retina 原生自绘 UI 与实时键位录制（`src/ui` & `src/main.odin`）**：基于 SDL3 Renderer 与 `stb_truetype` 构建等宽代码画布、Gutter 行号槽、同词匹配层、配对括号层、闪烁多光标、IME 预编辑下划线、内嵌 Find/Replace 与 GotoLine 浮层、Outline 弹窗及右侧可滚动 Keymap 设置面板。

2. **核心原理**
   - **精确匹配优先与可配置跳转选中控制符**：状态机独立维护 `selection_modifier`（默认 `Shift`）。收到物理按键事件后，先遍历当前语言下所有已启用命令做精确集合匹配（确保 `Shift+Cmd+[` 优先命中“内收左括号”）；未命中且按住了选中控制符时，再剥离该控制符匹配支持延展选区的导航命令（如 `Cmd+Left` / `Alt+Right` / `Cmd+[` / `Cmd+]`），以保持 `anchor` 不变的方式延伸选区。
   - **IDEA 可逆列光标扩展**：在 `ColumnCaretAnchor` 中记录起始行 `anchor_line`、当前头行 `head_line` 与目标码点列号 `target_column`。从第 2 行连续按 `Ctrl+Shift+Down` 扩到第 4 行后，再按 `Ctrl+Shift+Up` 会把 `head_line` 从 4 收回 3，而不是在第 1 行新增光标，直到发生普通光标移动、输入或鼠标点击才清空锚点。
   - **无选区按行复制与剪切**：`extract_clipboard_text` 在存在非空选区时用 `\n` 拼接各选区文本，在全部光标折叠时改为按文档行号升序去重后逐行提取并各自带末尾 `\n`；`cut_text` 与它共用同一套提取规则，折叠态走 `delete_lines` 删除整行，存在选区时只移除选区区间，以免混在多光标里的折叠光标被额外退格；剪切路径经 `commit_text_edit` 压入撤销栈，复制只写剪贴板、不改文本与光标。
   - **Tree-sitter AST 扩选与非代码隔离**：执行 `Cmd+E` 时，先从文本层次收集单词、有效行、整行、段落、全文，再叠加无注释/字符串干扰的成对括号区间与 Tree-sitter 沿 `ts_node_parent` 向上收集的全部祖先 AST 节点（含剥离 `{}` / `()` / `[]` / 引号定界符的内部范围），选取严格包含当前选区的最小区间并压入 `selection_history`，按 `Shift+Cmd+E` 即可逐层原路缩回。

3. **关键代码解读**
   - `third_party/ts_shim.c`：ABI 安全的 C 桥接层，封装 `ts_query_cursor_next_capture` 高亮捕获、`ts_node_descendant_for_byte_range` 向上回溯 AST 作用域、非递归 `TSTreeCursor` 收集注释/字符串区间以及四语言大纲节点提取。
   - `src/engine/types.odin`、`src/engine/keymap.odin` 与 `src/engine/keymap_store.odin`：33 条命令定义、`LanguageSemantics` 能力端口、`match_command` 双轮匹配算法、`find_conflicts` 冲突检测以及仓库根 `keymap.json` 读写持久化。
   - `src/engine/doc_ops.odin` 与 `src/engine/state_machine.odin`：UTF-8 安全的 Smart Home、词边界导航、行级编辑、可逆列光标、匹配项多光标、括号跳转与 200 步 Undo/Redo 状态机。
   - `src/lang/languages.odin`：将 TypeScript、Python、Rust、Go 绑定到 Tree-sitter C 桥接层并带文本缓存，同时提供 `Plain Text` 无 AST 退化实现与花括号格式化器。
   - `src/ui/font_atlas.odin`、`src/ui/editor_view.odin` 与 `src/ui/panels.odin`：HiDPI 字体纹理图集与 CJK 回退、代码编辑器多图层渲染、鼠标拖选与 `Alt+Click` 多光标、内嵌工具条与浮层以及右侧单个快捷键实时录制面板。
