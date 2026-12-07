// src/engine/types.odin
// 编辑器核心数据结构定义：与 UI 和渲染完全解耦的纯 Odin 类型系统

package engine

// 键盘修饰键枚举
KeyModifier :: enum {
	Ctrl,  // Control 键
	Alt,   // Option / Alt 键
	Shift, // Shift 键
	Meta,  // Command / Super 键
}

// 修饰键集合（使用 Odin 原生 bit_set 高效比较与去重）
ModifierSet :: bit_set[KeyModifier]

// 与平台无关的物理键码枚举（对应 USB HID / SDL Scancode 物理按键）
PhysicalKey :: enum {
	None,         // 无效或未绑定
	Escape,       // Esc 键
	Return,       // 回车键
	Tab,          // Tab 键
	Backspace,    // 退格键
	Delete,       // Forward Delete 键
	Space,        // 空格键
	Left,         // 左方向键
	Right,        // 右方向键
	Up,           // 上方向键
	Down,         // 下方向键
	Home,         // Home 键
	End,          // End 键
	PageUp,       // PageUp 键
	PageDown,     // PageDown 键
	Slash,        // 斜杠键 /
	Backslash,    // 反斜杠键 \
	LeftBracket,  // 左方括号 [
	RightBracket, // 右方括号 ]
	Semicolon,    // 分号 ;
	Apostrophe,   // 单引号 '
	Comma,        // 逗号 ,
	Period,       // 句点 .
	Minus,        // 减号 -
	Equals,       // 等号 =
	Grave,        // 反引号 `
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12, // 功能键
	A, B, C, D, E, F, G, H, I, J, K, L, M,             // 字母键 A-M
	N, O, P, Q, R, S, T, U, V, W, X, Y, Z,             // 字母键 N-Z
	Digit0, Digit1, Digit2, Digit3, Digit4,            // 数字键 0-4
	Digit5, Digit6, Digit7, Digit8, Digit9,            // 数字键 5-9
}

// 单个快捷键绑定定义
KeyBinding :: struct {
	key:       PhysicalKey, // 物理键码
	modifiers: ModifierSet, // 所需修饰键集合
}

// 快捷键所属分组（用于右侧设置面板分类展示）
CommandGroup :: enum {
	GeneralControl, // 通用控制
	CursorWordNav,  // 光标与词导航
	LineEditing,    // 行编辑
	MultiCursor,    // 多光标
	AstAndBrackets, // AST 与括号
	FindAndReplace, // 查找与替换
}

// 33 个 IDEA 风格编辑器核心命令 ID
CommandId :: enum {
	CollapseToSingleCursor,     // 取消选区/多光标
	MoveToLineStart,            // 跳到行首（Smart Home）
	MoveToLineEnd,              // 跳到行尾
	MoveToFileStart,            // 跳到文件头
	MoveToFileEnd,              // 跳到文件尾
	MoveWordLeft,               // 前跳一个词
	MoveWordRight,              // 后跳一个词
	GotoLine,                   // 跳转到指定行
	DeleteLine,                 // 删除当前行
	DuplicateLine,              // 复制行到下方
	SplitLine,                  // 折成两行但光标不变
	JoinLines,                  // 合并相邻两行
	InsertLineBelow,            // 下方插入新行
	InsertLineAbove,            // 上方插入新行
	MoveLineUp,                 // 向上移动行
	MoveLineDown,               // 向下移动行
	ToggleLineComment,          // 注释/取消注释
	FormatCode,                 // 格式化代码
	CloneCaretBelow,            // 向下增/收列光标
	CloneCaretAbove,            // 向上增/收列光标
	SelectNextOccurrence,       // 选中下一个匹配
	UnselectOccurrence,         // 回退上一个匹配
	SelectAllOccurrences,       // 选中全部匹配
	ExpandSelection,            // AST 扩大选区
	ShrinkSelection,            // AST 缩小选区
	JumpToEnclosingOpenBracket, // 跳到外层左括号
	JumpToInnerBracket,         // 内收左括号
	JumpToMatchingBracket,      // 跳到匹配括号
	ShowOutline,                // 显示大纲
	PrevOutlineItem,            // 上一个大纲字段
	NextOutlineItem,            // 下一个大纲字段
	OpenFind,                   // 打开查找条
	OpenReplace,                // 打开替换条
}

// 语言能力裁剪标记（决定快捷键是否启用）
LanguageFeature :: enum {
	Comment, // 行注释能力
	Outline, // 大纲提取能力
	Ast,     // AST 语法树能力
	Format,  // 代码格式化能力
}

// 命令元数据规范
CommandSpec :: struct {
	id:                       CommandId,       // 命令枚举标识
	group:                    CommandGroup,    // 所属功能分组
	title:                    string,          // 中文展示名称
	default_binding:          KeyBinding,      // macOS 默认快捷键
	supports_shift_selection: bool,            // 是否支持叠加选区控制符扩选
	requires_editor_focus:    bool,            // 是否要求编辑器处于聚焦状态
	has_required_feature:     bool,            // 是否存在前置语言能力依赖
	required_feature:         LanguageFeature, // 所需的语言能力
}

// 闭开 UTF-8 字节区间 [start, end)
TextRange :: struct {
	start: int, // 起始字节偏移
	end:   int, // 结束字节偏移
}

// 有方向的选区或光标（anchor 为锚点，active 为活动光标端）
SelectionRange :: struct {
	anchor: int, // 选区固定端字节偏移
	active: int, // 选区活动端字节偏移
}

// 行边界描述符（UTF-8 字节闭开区间，不含换行符）
LineBound :: struct {
	start: int, // 行首字节偏移
	end:   int, // 行尾字节偏移
}

// 文本编辑返回值（供纯函数操作与格式化器使用）
TextEditResult :: struct {
	text:       string,           // 更新后的文档文本
	selections: []SelectionRange, // 更新后的选区集合
}

// 可逆列光标锚点（记录起始行、延伸头行与目标视觉列号）
ColumnCaretAnchor :: struct {
	anchor_line:   int, // 起始行索引（0-based）
	head_line:     int, // 当前延伸头行索引（0-based）
	target_column: int, // 目标字符列号（按码点计数）
}

// 大纲符号种类
OutlineItemKind :: enum {
	Interface, // 接口 / trait / type alias
	Class,     // 类 / impl
	Struct,    // 结构体
	Function,  // 顶层函数
	Method,    // 类或结构体方法
	Property,  // 字段或属性
	Variable,  // 顶层变量或常量
}

// 单条大纲符号记录
OutlineItem :: struct {
	name:   string,          // 符号名称
	kind:   OutlineItemKind, // 符号类别
	depth:  int,             // 嵌套缩进层级
	offset: int,             // 声明起始字节偏移
	line:   int,             // 声明起始行号（0-based）
}

// 大纲浮层状态
OutlineState :: struct {
	open:         bool,          // 是否显示大纲弹窗
	items:        []OutlineItem, // 当前文档全部大纲条目
	active_index: int,           // 当前光标所在条目的索引（-1 表示无）
}

// 当前激活的交互浮层（决定 Esc 优先关闭浮层还是折叠多光标）
ActiveOverlay :: enum {
	None,     // 无浮层
	Find,     // 查找条
	Replace,  // 查找与替换条
	GotoLine, // 跳转行输入条
	Outline,  // 大纲弹窗
}

// 语法高亮令牌语义类别（与 C 桥接层保持一致）
TokenKind :: enum u32 {
	Normal          = 0,  // 普通代码文本
	Keyword         = 1,  // 关键字
	Type            = 2,  // 类型与构造器
	Function        = 3,  // 函数与方法
	String          = 4,  // 字符串字面量
	Number          = 5,  // 数字字面量
	Comment         = 6,  // 注释
	Operator        = 7,  // 运算符
	Property        = 8,  // 属性与修饰符
	Punctuation     = 9,  // 标点符号
	VariableBuiltin = 10, // 内置与参数变量
	Constant        = 11, // 常量与转义字符
}

// 单条语法高亮片段
HighlightSpan :: struct {
	start: int,       // 起始字节偏移
	end:   int,       // 结束字节偏移
	kind:  TokenKind, // 高亮颜色类别
}

// 语言语义端口（可拔插抽象：由 Tree-sitter 或纯文本实现）
LanguageSemantics :: struct {
	id:              string, // 语言标识（如 "typescript", "plain_text"）
	label:           string, // 界面展示名称
	comment_prefix:  string, // 行注释前缀（空串表示不支持注释）
	supports_outline: bool,  // 是否支持大纲提取
	supports_ast:     bool,  // 是否支持 AST 作用域与非代码区间
	supports_format:  bool,  // 是否支持格式化
	sample_code:     string, // 切换到该语言时的默认示例代码
	user_data:       rawptr, // 语言插件上下文指针
	// 获取当前文本大纲条目
	get_outline_items: proc(user_data: rawptr, text: string, allocator := context.allocator) -> []OutlineItem,
	// 获取覆盖指定选区的 AST 作用域区间
	get_ast_scopes:    proc(user_data: rawptr, text: string, target: TextRange, allocator := context.allocator) -> []TextRange,
	// 获取注释与字符串等非代码区间
	get_non_code_ranges: proc(user_data: rawptr, text: string, allocator := context.allocator) -> []TextRange,
	// 获取全篇语法高亮片段
	get_highlights:    proc(user_data: rawptr, text: string, allocator := context.allocator) -> []HighlightSpan,
	// 格式化文档并回算选区
	format_document:   proc(user_data: rawptr, text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult,
}

// 键盘事件输入抽象
KeyEventInput :: struct {
	key:          PhysicalKey, // 物理按键
	modifiers:    ModifierSet, // 按下的修饰键集合
	is_composing: bool,        // 是否处于输入法组合态
}

// 快捷键匹配结果
MatchedCommand :: struct {
	command_id:       CommandId, // 命中的命令 ID
	extend_selection: bool,      // 是否因叠加选中控制符而延伸选区
}

// 撤销/重做历史快照
UndoSnapshot :: struct {
	text:       string,           // 文档文本备份
	selections: []SelectionRange, // 光标选区备份
}

// 完整编辑器应用状态
EditorState :: struct {
	text:                   string,               // 当前文档 UTF-8 文本
	selections:             []SelectionRange,     // 规范化排序后的光标/选区列表
	editor_focused:         bool,                 // 主编辑区是否拥有输入焦点
	active_overlay:         ActiveOverlay,        // 当前激活的浮层类型
	outline:                OutlineState,         // 大纲列表状态
	has_column_anchor:      bool,                 // 是否正在进行可逆列扩展
	column_caret_anchor:    ColumnCaretAnchor,    // 可逆列光标锚点状态
	selection_history:      [dynamic]SelectionRange,   // Cmd+E 扩选历史栈
	bracket_history:        [dynamic]SelectionRange,   // Cmd+[ 括号跳转历史栈
	occurrence_history:     [dynamic][]SelectionRange, // Ctrl+G 匹配项历史栈
	bindings:               [CommandId]KeyBinding,     // 当前键位绑定表
	has_selection_modifier: bool,                 // 是否启用跳转同时选中控制符
	selection_modifier:     KeyModifier,          // 跳转时同时选中控制符（默认 Shift）
	last_triggered_command: string,               // 最近执行的操作标题（用于状态栏展示）
	last_extend_selection:  bool,                 // 最近执行是否携带选区延展
	undo_stack:             [dynamic]UndoSnapshot,// 撤销栈
	redo_stack:             [dynamic]UndoSnapshot,// 重做栈
	find_query:             string,               // 当前查找关键词
	replace_query:          string,               // 当前替换文本
	active_find_index:      int,                  // 当前高亮的查找结果索引
	goto_line_input:        string,               // 跳转行输入文本
	language_index:         int,                  // 当前选中的语言索引
}
