// src/engine/keymap.odin
// 33 条 IDEA 风格快捷键规范表、物理按键匹配引擎与冲突检测逻辑

package engine

import "core:fmt"
import "core:strings"

// 分组展示顺序表
COMMAND_GROUP_ORDER := [?]CommandGroup{
	.GeneralControl,
	.CursorWordNav,
	.LineEditing,
	.MultiCursor,
	.AstAndBrackets,
	.FindAndReplace,
}

// 分组中文标题映射
COMMAND_GROUP_LABELS := [CommandGroup]string{
	.GeneralControl = "通用控制",
	.CursorWordNav  = "光标与词导航",
	.LineEditing    = "行编辑",
	.MultiCursor    = "多光标",
	.AstAndBrackets = "AST 与括号",
	.FindAndReplace = "查找与替换",
}

// 辅助构造快捷键绑定（无上下文要求，可用于全局常量表初始化）
kb :: proc "contextless" (key: PhysicalKey, modifiers: ModifierSet) -> KeyBinding {
	return KeyBinding{key = key, modifiers = modifiers}
}

// 33 条命令的完整规范声明（与 keyshorts spec 严格对齐）
COMMAND_SPECS := [CommandId]CommandSpec{
	.CollapseToSingleCursor = {
		id = .CollapseToSingleCursor,
		group = .GeneralControl,
		title = "取消选区/多光标",
		default_binding = kb(.Escape, {}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.MoveToLineStart = {
		id = .MoveToLineStart,
		group = .CursorWordNav,
		title = "跳到行首",
		default_binding = kb(.Left, {.Meta}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.MoveToLineEnd = {
		id = .MoveToLineEnd,
		group = .CursorWordNav,
		title = "跳到行尾",
		default_binding = kb(.Right, {.Meta}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.MoveToFileStart = {
		id = .MoveToFileStart,
		group = .CursorWordNav,
		title = "跳到文件头",
		default_binding = kb(.Up, {.Meta}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.MoveToFileEnd = {
		id = .MoveToFileEnd,
		group = .CursorWordNav,
		title = "跳到文件尾",
		default_binding = kb(.Down, {.Meta}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.MoveWordLeft = {
		id = .MoveWordLeft,
		group = .CursorWordNav,
		title = "前跳一个词",
		default_binding = kb(.Left, {.Alt}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.MoveWordRight = {
		id = .MoveWordRight,
		group = .CursorWordNav,
		title = "后跳一个词",
		default_binding = kb(.Right, {.Alt}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.GotoLine = {
		id = .GotoLine,
		group = .CursorWordNav,
		title = "跳转到指定行",
		default_binding = kb(.G, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = false,
	},
	.DeleteLine = {
		id = .DeleteLine,
		group = .LineEditing,
		title = "删除当前行",
		default_binding = kb(.Y, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.DuplicateLine = {
		id = .DuplicateLine,
		group = .LineEditing,
		title = "复制行到下方",
		default_binding = kb(.D, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.SplitLine = {
		id = .SplitLine,
		group = .LineEditing,
		title = "折成两行但光标不变",
		default_binding = kb(.Return, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.JoinLines = {
		id = .JoinLines,
		group = .LineEditing,
		title = "合并相邻两行",
		default_binding = kb(.J, {.Shift, .Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.InsertLineBelow = {
		id = .InsertLineBelow,
		group = .LineEditing,
		title = "下方插入新行",
		default_binding = kb(.Return, {.Shift}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.InsertLineAbove = {
		id = .InsertLineAbove,
		group = .LineEditing,
		title = "上方插入新行",
		default_binding = kb(.Return, {.Shift, .Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.MoveLineUp = {
		id = .MoveLineUp,
		group = .LineEditing,
		title = "向上移动行",
		default_binding = kb(.Up, {.Alt}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.MoveLineDown = {
		id = .MoveLineDown,
		group = .LineEditing,
		title = "向下移动行",
		default_binding = kb(.Down, {.Alt}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.ToggleLineComment = {
		id = .ToggleLineComment,
		group = .LineEditing,
		title = "注释/取消注释",
		default_binding = kb(.Slash, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
		has_required_feature = true,
		required_feature = .Comment,
	},
	.FormatCode = {
		id = .FormatCode,
		group = .LineEditing,
		title = "格式化代码",
		default_binding = kb(.L, {.Alt, .Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
		has_required_feature = true,
		required_feature = .Format,
	},
	.CloneCaretBelow = {
		id = .CloneCaretBelow,
		group = .MultiCursor,
		title = "向下增/收列光标",
		default_binding = kb(.Down, {.Ctrl, .Shift}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.CloneCaretAbove = {
		id = .CloneCaretAbove,
		group = .MultiCursor,
		title = "向上增/收列光标",
		default_binding = kb(.Up, {.Ctrl, .Shift}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.SelectNextOccurrence = {
		id = .SelectNextOccurrence,
		group = .MultiCursor,
		title = "选中下一个匹配",
		default_binding = kb(.G, {.Ctrl}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.UnselectOccurrence = {
		id = .UnselectOccurrence,
		group = .MultiCursor,
		title = "回退上一个匹配",
		default_binding = kb(.G, {.Ctrl, .Shift}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.SelectAllOccurrences = {
		id = .SelectAllOccurrences,
		group = .MultiCursor,
		title = "选中全部匹配",
		default_binding = kb(.G, {.Ctrl, .Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.ExpandSelection = {
		id = .ExpandSelection,
		group = .AstAndBrackets,
		title = "AST 扩大选区",
		default_binding = kb(.E, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.ShrinkSelection = {
		id = .ShrinkSelection,
		group = .AstAndBrackets,
		title = "AST 缩小选区",
		default_binding = kb(.E, {.Shift, .Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.JumpToEnclosingOpenBracket = {
		id = .JumpToEnclosingOpenBracket,
		group = .AstAndBrackets,
		title = "跳到外层左括号",
		default_binding = kb(.LeftBracket, {.Meta}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.JumpToInnerBracket = {
		id = .JumpToInnerBracket,
		group = .AstAndBrackets,
		title = "内收左括号",
		default_binding = kb(.LeftBracket, {.Shift, .Meta}),
		supports_shift_selection = false,
		requires_editor_focus = true,
	},
	.JumpToMatchingBracket = {
		id = .JumpToMatchingBracket,
		group = .AstAndBrackets,
		title = "跳到匹配括号",
		default_binding = kb(.RightBracket, {.Meta}),
		supports_shift_selection = true,
		requires_editor_focus = true,
	},
	.ShowOutline = {
		id = .ShowOutline,
		group = .AstAndBrackets,
		title = "显示大纲",
		default_binding = kb(.F12, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = false,
		has_required_feature = true,
		required_feature = .Outline,
	},
	.PrevOutlineItem = {
		id = .PrevOutlineItem,
		group = .AstAndBrackets,
		title = "上一个大纲字段",
		default_binding = kb(.Up, {.Ctrl}),
		supports_shift_selection = false,
		requires_editor_focus = true,
		has_required_feature = true,
		required_feature = .Outline,
	},
	.NextOutlineItem = {
		id = .NextOutlineItem,
		group = .AstAndBrackets,
		title = "下一个大纲字段",
		default_binding = kb(.Down, {.Ctrl}),
		supports_shift_selection = false,
		requires_editor_focus = true,
		has_required_feature = true,
		required_feature = .Outline,
	},
	.OpenFind = {
		id = .OpenFind,
		group = .FindAndReplace,
		title = "查找",
		default_binding = kb(.F, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = false,
	},
	.OpenReplace = {
		id = .OpenReplace,
		group = .FindAndReplace,
		title = "替换",
		default_binding = kb(.R, {.Meta}),
		supports_shift_selection = false,
		requires_editor_focus = false,
	},
}

// 生成默认的 macOS 键位绑定数组
create_default_bindings :: proc() -> [CommandId]KeyBinding {
	bindings: [CommandId]KeyBinding
	for cmd in CommandId {
		bindings[cmd] = COMMAND_SPECS[cmd].default_binding
	}
	return bindings
}

// 判断两个键位绑定是否相同
is_same_binding :: proc(a, b: KeyBinding) -> bool {
	if a.key == .None || b.key == .None do return false
	return a.key == b.key && a.modifiers == b.modifiers
}

// 判断某命令在当前语言能力下是否启用（能力驱动快捷键裁剪）
is_command_enabled_for_language :: proc(cmd: CommandId, lang: ^LanguageSemantics) -> bool {
	if lang == nil do return true
	spec := COMMAND_SPECS[cmd]
	if !spec.has_required_feature do return true
	switch spec.required_feature {
	case .Comment:
		return len(lang.comment_prefix) > 0
	case .Outline:
		return lang.supports_outline
	case .Ast:
		return lang.supports_ast
	case .Format:
		return lang.supports_format
	}
	return true
}

// 精确匹配：按键与修饰键集合完全一致
matches_exact_binding :: proc(binding: KeyBinding, event: KeyEventInput) -> bool {
	if binding.key == .None do return false
	return binding.key == event.key && binding.modifiers == event.modifiers
}

// 剥离跳转选中控制符后的匹配（例如 ⇧⌘← 剥离 Shift 后命中 ⌘←）
matches_with_selection_modifier :: proc(binding: KeyBinding, event: KeyEventInput, sel_mod: KeyModifier) -> bool {
	if binding.key == .None do return false
	if binding.key != event.key do return false
	if sel_mod in binding.modifiers do return false
	if !(sel_mod in event.modifiers) do return false
	stripped := event.modifiers - {sel_mod}
	return stripped == binding.modifiers
}

// 物理键盘事件匹配入口：先精确匹配，再尝试剥离选中控制符匹配可扩选跳转命令
match_command :: proc(
	bindings: [CommandId]KeyBinding,
	has_sel_mod: bool,
	sel_mod: KeyModifier,
	event: KeyEventInput,
	lang: ^LanguageSemantics = nil,
) -> (MatchedCommand, bool) {
	if event.is_composing do return {}, false

	// 第一轮：精确匹配全部已启用命令（确保 ⇧⌘[ 先命中内收括号而不是拆成 ⌘[ + Shift）
	for cmd in CommandId {
		if !is_command_enabled_for_language(cmd, lang) do continue
		if matches_exact_binding(bindings[cmd], event) {
			return MatchedCommand{command_id = cmd, extend_selection = false}, true
		}
	}

	// 第二轮：剥离“跳转时同时选中”控制符后匹配光标跳转命令
	if has_sel_mod {
		for cmd in CommandId {
			if !is_command_enabled_for_language(cmd, lang) do continue
			if !COMMAND_SPECS[cmd].supports_shift_selection do continue
			if matches_with_selection_modifier(bindings[cmd], event, sel_mod) {
				return MatchedCommand{command_id = cmd, extend_selection = true}, true
			}
		}
	}

	return {}, false
}

// 检测指定命令当前绑定是否与同语言下其他启用命令冲突
find_conflicts :: proc(
	bindings: [CommandId]KeyBinding,
	target: CommandId,
	lang: ^LanguageSemantics = nil,
	allocator := context.allocator,
) -> []CommandId {
	if !is_command_enabled_for_language(target, lang) do return nil
	target_binding := bindings[target]
	if target_binding.key == .None do return nil

	conflicts := make([dynamic]CommandId, allocator)
	for cmd in CommandId {
		if cmd == target do continue
		if !is_command_enabled_for_language(cmd, lang) do continue
		if is_same_binding(bindings[cmd], target_binding) {
			append(&conflicts, cmd)
		}
	}
	return conflicts[:]
}

// 将物理键码转为可读短标签（用于按键徽章展示）
physical_key_label :: proc(key: PhysicalKey) -> string {
	switch key {
	case .None:         return "未绑定"
	case .Escape:       return "Esc"
	case .Return:       return "Enter"
	case .Tab:          return "Tab"
	case .Backspace:    return "Bksp"
	case .Delete:       return "Del"
	case .Space:        return "Space"
	case .Left:         return "Left"
	case .Right:        return "Right"
	case .Up:           return "Up"
	case .Down:         return "Down"
	case .Home:         return "Home"
	case .End:          return "End"
	case .PageUp:       return "PgUp"
	case .PageDown:     return "PgDn"
	case .Slash:        return "/"
	case .Backslash:    return "\\"
	case .LeftBracket:  return "["
	case .RightBracket: return "]"
	case .Semicolon:    return ";"
	case .Apostrophe:   return "'"
	case .Comma:        return ","
	case .Period:       return "."
	case .Minus:        return "-"
	case .Equals:       return "="
	case .Grave:        return "`"
	case .F1:  return "F1"
	case .F2:  return "F2"
	case .F3:  return "F3"
	case .F4:  return "F4"
	case .F5:  return "F5"
	case .F6:  return "F6"
	case .F7:  return "F7"
	case .F8:  return "F8"
	case .F9:  return "F9"
	case .F10: return "F10"
	case .F11: return "F11"
	case .F12: return "F12"
	case .A: return "A"
	case .B: return "B"
	case .C: return "C"
	case .D: return "D"
	case .E: return "E"
	case .F: return "F"
	case .G: return "G"
	case .H: return "H"
	case .I: return "I"
	case .J: return "J"
	case .K: return "K"
	case .L: return "L"
	case .M: return "M"
	case .N: return "N"
	case .O: return "O"
	case .P: return "P"
	case .Q: return "Q"
	case .R: return "R"
	case .S: return "S"
	case .T: return "T"
	case .U: return "U"
	case .V: return "V"
	case .W: return "W"
	case .X: return "X"
	case .Y: return "Y"
	case .Z: return "Z"
	case .Digit0: return "0"
	case .Digit1: return "1"
	case .Digit2: return "2"
	case .Digit3: return "3"
	case .Digit4: return "4"
	case .Digit5: return "5"
	case .Digit6: return "6"
	case .Digit7: return "7"
	case .Digit8: return "8"
	case .Digit9: return "9"
	}
	return "?"
}

// 格式化修饰键短文本（macOS 简洁符号风）
modifier_label :: proc(mod: KeyModifier) -> string {
	switch mod {
	case .Ctrl:  return "Ctrl"
	case .Alt:   return "Opt"
	case .Shift: return "Shift"
	case .Meta:  return "Cmd"
	}
	return ""
}

// 将完整绑定格式化为界面展示字符串（如 "Cmd+Shift+["）
format_binding_label :: proc(binding: KeyBinding, allocator := context.allocator) -> string {
	if binding.key == .None {
		return strings.clone("未设置", allocator)
	}
	b := strings.builder_make(allocator)
	if .Ctrl in binding.modifiers  do strings.write_string(&b, "Ctrl+")
	if .Alt in binding.modifiers   do strings.write_string(&b, "Opt+")
	if .Shift in binding.modifiers do strings.write_string(&b, "Shift+")
	if .Meta in binding.modifiers  do strings.write_string(&b, "Cmd+")
	strings.write_string(&b, physical_key_label(binding.key))
	return strings.to_string(b)
}

// 生成命令冲突提示文本（返回空串表示无冲突）
format_conflict_summary :: proc(
	bindings: [CommandId]KeyBinding,
	target: CommandId,
	lang: ^LanguageSemantics = nil,
	allocator := context.allocator,
) -> string {
	conflicts := find_conflicts(bindings, target, lang, context.temp_allocator)
	if len(conflicts) == 0 do return ""
	return fmt.aprintf("与「%s」冲突", COMMAND_SPECS[conflicts[0]].title, allocator = allocator)
}
