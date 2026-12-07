// src/engine/state_machine.odin
// 编辑器状态机与命令分发器：统一调度 33 个快捷键命令、可逆交互栈、Undo/Redo 与查找替换操作

package engine

import "core:fmt"
import "core:strconv"
import "core:strings"

// 最大 Undo 历史记录条数
MAX_UNDO_HISTORY :: 200

// 释放大纲条目切片及其内部字符串
free_outline_items :: proc(items: []OutlineItem) {
	for item in items {
		if len(item.name) > 0 do delete(item.name)
	}
	if len(items) > 0 do delete(items)
}

// 克隆选区切片
clone_selections :: proc(sels: []SelectionRange, allocator := context.allocator) -> []SelectionRange {
	out := make([]SelectionRange, len(sels), allocator)
	copy(out, sels)
	return out
}

// 初始化编辑器完整状态
create_editor_state :: proc(initial_text: string, lang: ^LanguageSemantics) -> EditorState {
	state := EditorState{
		text = strings.clone(initial_text),
		selections = make([]SelectionRange, 1),
		editor_focused = true,
		active_overlay = .None,
		has_column_anchor = false,
		bindings = create_default_bindings(),
		has_selection_modifier = true,
		selection_modifier = .Shift,
		last_triggered_command = "就绪",
		language_index = 0,
	}
	state.selections[0] = collapsed(0)
	state.outline = sync_outline_state(state.text, state.selections, lang, false)
	return state
}

// 释放编辑器持有的全部堆内存
destroy_editor_state :: proc(state: ^EditorState) {
	delete(state.text)
	delete(state.selections)
	free_outline_items(state.outline.items)
	delete(state.selection_history)
	delete(state.bracket_history)
	for occ in state.occurrence_history {
		delete(occ)
	}
	delete(state.occurrence_history)
	for snap in state.undo_stack {
		delete(snap.text)
		delete(snap.selections)
	}
	delete(state.undo_stack)
	for snap in state.redo_stack {
		delete(snap.text)
		delete(snap.selections)
	}
	delete(state.redo_stack)
	if len(state.find_query) > 0 do delete(state.find_query)
	if len(state.replace_query) > 0 do delete(state.replace_query)
	if len(state.goto_line_input) > 0 do delete(state.goto_line_input)
}

// 清空指定栈以外的可逆导航历史
clear_transient_stacks :: proc(state: ^EditorState, keep: enum { None, Column, Selection, Bracket, Occurrence }) {
	if keep != .Column {
		state.has_column_anchor = false
	}
	if keep != .Selection {
		clear(&state.selection_history)
	}
	if keep != .Bracket {
		clear(&state.bracket_history)
	}
	if keep != .Occurrence {
		for occ in state.occurrence_history {
			delete(occ)
		}
		clear(&state.occurrence_history)
	}
}

// 重新同步大纲列表（先释放旧列表再重新提取）
refresh_outline :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	free_outline_items(state.outline.items)
	state.outline = sync_outline_state(state.text, state.selections, lang, state.active_overlay == .Outline)
}

// 记录当前文本与选区至 Undo 栈并清空 Redo 栈
push_undo :: proc(state: ^EditorState) {
	for snap in state.redo_stack {
		delete(snap.text)
		delete(snap.selections)
	}
	clear(&state.redo_stack)

	if len(state.undo_stack) >= MAX_UNDO_HISTORY {
		oldest := state.undo_stack[0]
		delete(oldest.text)
		delete(oldest.selections)
		ordered_remove(&state.undo_stack, 0)
	}
	append(&state.undo_stack, UndoSnapshot{
		text = strings.clone(state.text),
		selections = clone_selections(state.selections),
	})
}

// 替换当前文本内容并清理所有可逆栈
commit_text_edit :: proc(state: ^EditorState, res: TextEditResult, lang: ^LanguageSemantics, label: string) {
	push_undo(state)
	delete(state.text)
	delete(state.selections)
	state.text = res.text
	state.selections = res.selections
	clear_transient_stacks(state, .None)
	refresh_outline(state, lang)
	state.last_triggered_command = label
	state.last_extend_selection = false
}

// 仅更新光标/选区位置（不修改文本）
apply_selection_change :: proc(
	state: ^EditorState,
	next_sels: []SelectionRange,
	lang: ^LanguageSemantics,
	label: string,
	extend: bool,
	keep: enum { None, Column, Selection, Bracket, Occurrence } = .None,
) {
	delete(state.selections)
	state.selections = next_sels
	clear_transient_stacks(state, keep)
	refresh_outline(state, lang)
	state.last_triggered_command = label
	state.last_extend_selection = extend
}

// 执行撤销（Cmd+Z）
undo_edit :: proc(state: ^EditorState, lang: ^LanguageSemantics) -> bool {
	if len(state.undo_stack) == 0 do return false
	append(&state.redo_stack, UndoSnapshot{
		text = strings.clone(state.text),
		selections = clone_selections(state.selections),
	})
	snap := pop(&state.undo_stack)
	delete(state.text)
	delete(state.selections)
	state.text = snap.text
	state.selections = normalize_selections(snap.selections, state.text)
	delete(snap.selections)
	clear_transient_stacks(state, .None)
	refresh_outline(state, lang)
	state.last_triggered_command = "撤销"
	return true
}

// 执行重做（Cmd+Shift+Z）
redo_edit :: proc(state: ^EditorState, lang: ^LanguageSemantics) -> bool {
	if len(state.redo_stack) == 0 do return false
	append(&state.undo_stack, UndoSnapshot{
		text = strings.clone(state.text),
		selections = clone_selections(state.selections),
	})
	snap := pop(&state.redo_stack)
	delete(state.text)
	delete(state.selections)
	state.text = snap.text
	state.selections = normalize_selections(snap.selections, state.text)
	delete(snap.selections)
	clear_transient_stacks(state, .None)
	refresh_outline(state, lang)
	state.last_triggered_command = "重做"
	return true
}

// 在全部光标位置插入普通文本（支持输入法提交与粘贴）
insert_text_at_carets :: proc(state: ^EditorState, insert_str: string, lang: ^LanguageSemantics, label := "输入文本") {
	res := replace_selections(state.text, state.selections, insert_str)
	commit_text_edit(state, res, lang, label)
}

// 在全部光标位置按 Enter 插入换行并自动继承当前行缩进
newline_at_carets :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	norm := normalize_selections(state.selections, state.text, context.temp_allocator)
	bounds := compute_line_bounds(state.text, context.temp_allocator)
	b := strings.builder_make()
	cursor := 0
	next_sels := make([]SelectionRange, len(norm), context.temp_allocator)

	for sel, i in norm {
		r := to_ordered_range(sel, state.text)
		line, _ := line_and_column(r.start, state.text)
		indent_len := leading_indent_bytes(state.text, bounds[line])
		indent := state.text[bounds[line].start : bounds[line].start + indent_len]
		strings.write_string(&b, state.text[cursor:r.start])
		strings.write_byte(&b, '\n')
		strings.write_string(&b, indent)
		next_sels[i] = collapsed(strings.builder_len(b))
		cursor = r.end
	}
	strings.write_string(&b, state.text[cursor:])

	new_text := strings.to_string(b)
	res := TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text),
	}
	commit_text_edit(state, res, lang, "换行")
}

// 多光标退格删除
backspace_at_carets :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	res := delete_backward(state.text, state.selections)
	commit_text_edit(state, res, lang, "退格删除")
}

// 多光标向后删除
delete_forward_at_carets :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	res := delete_forward(state.text, state.selections)
	commit_text_edit(state, res, lang, "向后删除")
}

// 复制当前选区对应的剪贴板文本（IDEA 惯例：无选区时复制光标所在整行）
copy_at_carets :: proc(state: ^EditorState, allocator := context.allocator) -> string {
	return extract_clipboard_text(state.text, state.selections, allocator)
}

// 剪切当前选区（IDEA 惯例：无选区时剪切光标所在整行）
// 文本变更压入撤销历史，返回的剪贴板文本分配在临时内存上，调用方需立即写入系统剪贴板
cut_at_carets :: proc(state: ^EditorState, lang: ^LanguageSemantics) -> string {
	clipboard := extract_clipboard_text(state.text, state.selections, context.temp_allocator)
	has_selection := false
	for sel in state.selections {
		if sel.anchor != sel.active {
			has_selection = true
			break
		}
	}
	commit_text_edit(state, cut_text(state.text, state.selections), lang, has_selection ? "剪切" : "剪切整行")
	return clipboard
}

// 缩进或反缩进（Tab / Shift+Tab）
indent_at_carets :: proc(state: ^EditorState, outdent: bool, lang: ^LanguageSemantics) {
	if !outdent {
		has_multiline := false
		for sel in state.selections {
			r := to_ordered_range(sel, state.text)
			sl, _ := line_and_column(r.start, state.text)
			el, _ := line_and_column(r.end, state.text)
			if r.end > r.start && sl != el {
				has_multiline = true
				break
			}
		}
		if !has_multiline {
			insert_text_at_carets(state, "  ", lang, "缩进")
			return
		}
	}

	lines := split_lines_dyn(state.text, context.temp_allocator)
	target_lines := unique_selected_lines(state.text, state.selections, context.temp_allocator)
	delta_map := make(map[int]int, len(target_lines), context.temp_allocator)
	for idx in target_lines {
		if outdent {
			removed := 0
			for removed < 2 && removed < len(lines[idx]) && lines[idx][removed] == ' ' {
				removed += 1
			}
			if removed == 0 && len(lines[idx]) > 0 && lines[idx][0] == '\t' {
				removed = 1
			}
			lines[idx] = lines[idx][removed:]
			delta_map[idx] = -removed
		} else {
			lines[idx] = strings.concatenate({"  ", lines[idx]}, context.temp_allocator)
			delta_map[idx] = 2
		}
	}

	new_text := strings.join(lines[:], "\n")
	next_sels := make([]SelectionRange, len(state.selections), context.temp_allocator)
	for sel, i in state.selections {
		al, ac := line_and_column(sel.anchor, state.text)
		cl, cc := line_and_column(sel.active, state.text)
		da := delta_map[al]
		dc := delta_map[cl]
		next_sels[i] = SelectionRange{
			anchor = offset_at(al, max(0, ac + da), new_text),
			active = offset_at(cl, max(0, cc + dc), new_text),
		}
	}
	res := TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text),
	}
	commit_text_edit(state, res, lang, outdent ? "减少缩进" : "增加缩进")
}

// 关闭当前浮层
close_overlay :: proc(state: ^EditorState) {
	state.active_overlay = .None
	state.outline.open = false
	state.editor_focused = true
}

// 跳转到输入行号（由 GotoLine 输入条确认触发）
confirm_goto_line :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	trimmed := strings.trim_space(state.goto_line_input)
	if line_num, ok := strconv.parse_int(trimmed); ok && line_num > 0 {
		next_sels := goto_line(state.text, line_num)
		close_overlay(state)
		apply_selection_change(state, next_sels, lang, "跳转到指定行", false)
	}
}

// 选中某一条大纲符号并跳转到声明处
select_outline_item :: proc(state: ^EditorState, index: int, lang: ^LanguageSemantics) {
	if index < 0 || index >= len(state.outline.items) do return
	target := state.outline.items[index]
	next_sels := make([]SelectionRange, 1)
	next_sels[0] = collapsed(target.offset)
	close_overlay(state)
	apply_selection_change(state, next_sels, lang, "大纲跳转", false)
}

// 查找条跳至上一个或下一个匹配项
step_find_match :: proc(state: ^EditorState, dir: int, lang: ^LanguageSemantics) {
	matches := search_ranges(state.find_query, state.text, context.temp_allocator)
	if len(matches) == 0 {
		state.active_find_index = -1
		return
	}
	if state.active_find_index < 0 || state.active_find_index >= len(matches) {
		state.active_find_index = dir >= 0 ? 0 : len(matches) - 1
	} else {
		state.active_find_index = (state.active_find_index + dir + len(matches)) % len(matches)
	}
	m := matches[state.active_find_index]
	next_sels := make([]SelectionRange, 1)
	next_sels[0] = SelectionRange{anchor = m.start, active = m.end}
	apply_selection_change(state, next_sels, lang, dir >= 0 ? "下一匹配项" : "上一匹配项", false)
}

// 替换当前高亮匹配项并自动跳到下一处
replace_current_match :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	matches := search_ranges(state.find_query, state.text, context.temp_allocator)
	if len(matches) == 0 do return
	idx := clamp(state.active_find_index, 0, len(matches) - 1)
	m := matches[idx]
	target := make([]SelectionRange, 1, context.temp_allocator)
	target[0] = SelectionRange{anchor = m.start, active = m.end}
	res := replace_selections(state.text, target, state.replace_query)
	commit_text_edit(state, res, lang, "替换当前项")
	next_matches := search_ranges(state.find_query, state.text, context.temp_allocator)
	if len(next_matches) > 0 {
		state.active_find_index = idx % len(next_matches)
		nm := next_matches[state.active_find_index]
		sel := make([]SelectionRange, 1)
		sel[0] = SelectionRange{anchor = nm.start, active = nm.end}
		apply_selection_change(state, sel, lang, "替换当前项", false)
	} else {
		state.active_find_index = -1
	}
}

// 替换全篇所有匹配项
replace_all_matches :: proc(state: ^EditorState, lang: ^LanguageSemantics) {
	matches := search_ranges(state.find_query, state.text, context.temp_allocator)
	if len(matches) == 0 do return
	targets := make([]SelectionRange, len(matches), context.temp_allocator)
	for m, i in matches {
		targets[i] = SelectionRange{anchor = m.start, active = m.end}
	}
	res := replace_selections(state.text, targets, state.replace_query)
	commit_text_edit(state, res, lang, fmt.aprintf("全部替换 (%d 处)", len(matches), allocator = context.temp_allocator))
	state.active_find_index = -1
}

// 执行 33 个核心编辑器命令之一
execute_command :: proc(
	state: ^EditorState,
	cmd: CommandId,
	extend: bool,
	lang: ^LanguageSemantics,
	line_number: int = 0,
	outline_index: int = -1,
) {
	if !is_command_enabled_for_language(cmd, lang) do return

	norm := normalize_selections(state.selections, state.text, context.temp_allocator)
	primary := norm[0]
	spec := COMMAND_SPECS[cmd]

	switch cmd {
	case .OpenFind:
		// 若当前已有单行选中文本，则顺手填入查找框提升体验
		if len(norm) == 1 && primary.anchor != primary.active {
			r := to_ordered_range(primary, state.text)
			snippet := state.text[r.start:r.end]
			if !strings.contains_rune(snippet, '\n') {
				if len(state.find_query) > 0 do delete(state.find_query)
				state.find_query = strings.clone(snippet)
			}
		}
		state.active_overlay = .Find
		state.outline.open = false
		state.editor_focused = false
		state.last_triggered_command = spec.title

	case .OpenReplace:
		state.active_overlay = .Replace
		state.outline.open = false
		state.editor_focused = false
		state.last_triggered_command = spec.title

	case .GotoLine:
		if line_number > 0 {
			next_sels := goto_line(state.text, line_number)
			close_overlay(state)
			apply_selection_change(state, next_sels, lang, spec.title, false)
		} else {
			cur_line, _ := line_and_column(primary.active, state.text)
			if len(state.goto_line_input) > 0 do delete(state.goto_line_input)
			state.goto_line_input = fmt.aprintf("%d", cur_line + 1)
			state.active_overlay = .GotoLine
			state.outline.open = false
			state.editor_focused = false
			state.last_triggered_command = spec.title
		}

	case .ShowOutline:
		if outline_index >= 0 {
			select_outline_item(state, outline_index, lang)
			return
		}
		if state.active_overlay == .Outline {
			close_overlay(state)
		} else {
			state.active_overlay = .Outline
			refresh_outline(state, lang)
			if len(state.outline.items) == 0 {
				state.active_overlay = .None
				state.outline.open = false
			}
		}
		state.last_triggered_command = spec.title

	case .CollapseToSingleCursor:
		if state.active_overlay != .None {
			close_overlay(state)
			state.last_triggered_command = "关闭浮层"
			return
		}
		has_sel := false
		for s in norm {
			if s.anchor != s.active {
				has_sel = true
				break
			}
		}
		if !has_sel && len(norm) <= 1 do return
		next_sels := make([]SelectionRange, 1)
		next_sels[0] = collapsed(primary.active)
		apply_selection_change(state, next_sels, lang, spec.title, false)

	// 光标与词导航
	case .MoveToLineStart:
		apply_selection_change(state, move_to_line_start(state.text, norm, extend), lang, spec.title, extend)
	case .MoveToLineEnd:
		apply_selection_change(state, move_to_line_end(state.text, norm, extend), lang, spec.title, extend)
	case .MoveToFileStart:
		apply_selection_change(state, move_to_file_start(state.text, norm, extend), lang, spec.title, extend)
	case .MoveToFileEnd:
		apply_selection_change(state, move_to_file_end(state.text, norm, extend), lang, spec.title, extend)
	case .MoveWordLeft:
		apply_selection_change(state, move_word_left(state.text, norm, extend), lang, spec.title, extend)
	case .MoveWordRight:
		apply_selection_change(state, move_word_right(state.text, norm, extend), lang, spec.title, extend)

	// 行编辑
	case .DeleteLine:
		commit_text_edit(state, delete_lines(state.text, norm), lang, spec.title)
	case .DuplicateLine:
		commit_text_edit(state, duplicate_lines(state.text, norm), lang, spec.title)
	case .SplitLine:
		commit_text_edit(state, split_lines_keep_caret(state.text, norm), lang, spec.title)
	case .JoinLines:
		commit_text_edit(state, join_lines(state.text, norm), lang, spec.title)
	case .InsertLineBelow:
		commit_text_edit(state, insert_line_below(state.text, norm), lang, spec.title)
	case .InsertLineAbove:
		commit_text_edit(state, insert_line_above(state.text, norm), lang, spec.title)
	case .MoveLineUp:
		commit_text_edit(state, move_lines(-1, state.text, norm), lang, spec.title)
	case .MoveLineDown:
		commit_text_edit(state, move_lines(1, state.text, norm), lang, spec.title)
	case .ToggleLineComment:
		commit_text_edit(state, toggle_line_comments(state.text, norm, lang.comment_prefix), lang, spec.title)
	case .FormatCode:
		if lang != nil && lang.supports_format && lang.format_document != nil {
			res := lang.format_document(lang.user_data, state.text, norm)
			commit_text_edit(state, res, lang, spec.title)
		}

	// 多光标
	case .CloneCaretBelow, .CloneCaretAbove:
		dir := cmd == .CloneCaretBelow ? 1 : -1
		next_sels, next_anchor := update_column_carets(dir, state.text, norm, state.has_column_anchor, state.column_caret_anchor)
		state.has_column_anchor = true
		state.column_caret_anchor = next_anchor
		apply_selection_change(state, next_sels, lang, spec.title, false, .Column)

	case .SelectNextOccurrence:
		next_sels := select_next_occurrence(state.text, norm)
		changed := len(next_sels) != len(norm)
		if !changed {
			for s, i in next_sels {
				if s.anchor != norm[i].anchor || s.active != norm[i].active {
					changed = true
					break
				}
			}
		}
		if !changed {
			delete(next_sels)
			clear_transient_stacks(state, .Occurrence)
			state.last_triggered_command = spec.title
			return
		}
		append(&state.occurrence_history, clone_selections(norm))
		apply_selection_change(state, next_sels, lang, spec.title, false, .Occurrence)

	case .UnselectOccurrence:
		next_sels: []SelectionRange
		if len(state.occurrence_history) > 0 {
			next_sels = pop(&state.occurrence_history)
		} else if len(norm) > 1 {
			next_sels = clone_selections(norm[:len(norm) - 1])
		} else if primary.anchor != primary.active {
			next_sels = make([]SelectionRange, 1)
			next_sels[0] = collapsed(primary.active)
		} else {
			return
		}
		apply_selection_change(state, next_sels, lang, spec.title, false, .Occurrence)

	case .SelectAllOccurrences:
		apply_selection_change(state, select_all_occurrences(state.text, norm), lang, spec.title, false)

	// AST 与括号与大纲跳转
	case .ExpandSelection:
		expanded := compute_expanded_selection(state.text, primary, lang)
		if expanded.anchor == primary.anchor && expanded.active == primary.active {
			clear_transient_stacks(state, .Selection)
			state.last_triggered_command = spec.title
			return
		}
		append(&state.selection_history, primary)
		next_sels := make([]SelectionRange, 1)
		next_sels[0] = expanded
		apply_selection_change(state, next_sels, lang, spec.title, false, .Selection)

	case .ShrinkSelection:
		if len(state.selection_history) == 0 {
			clear_transient_stacks(state, .Selection)
			return
		}
		prev := pop(&state.selection_history)
		next_sels := make([]SelectionRange, 1)
		next_sels[0] = prev
		apply_selection_change(state, next_sels, lang, spec.title, false, .Selection)

	case .JumpToEnclosingOpenBracket:
		non_code: []TextRange
		if lang != nil && lang.supports_ast && lang.get_non_code_ranges != nil {
			non_code = lang.get_non_code_ranges(lang.user_data, state.text, context.temp_allocator)
		}
		open_off, ok := find_enclosing_open_bracket(primary.active, state.text, non_code)
		if !ok {
			clear_transient_stacks(state, .Bracket)
			return
		}
		append(&state.bracket_history, primary)
		next_sels := make([]SelectionRange, 1)
		next_sels[0] = extend ? SelectionRange{anchor = primary.anchor, active = open_off} : collapsed(open_off)
		apply_selection_change(state, next_sels, lang, spec.title, extend, .Bracket)

	case .JumpToInnerBracket:
		if len(state.bracket_history) == 0 {
			clear_transient_stacks(state, .Bracket)
			return
		}
		prev := pop(&state.bracket_history)
		next_sels := make([]SelectionRange, 1)
		next_sels[0] = prev
		apply_selection_change(state, next_sels, lang, spec.title, false, .Bracket)

	case .JumpToMatchingBracket:
		non_code: []TextRange
		if lang != nil && lang.supports_ast && lang.get_non_code_ranges != nil {
			non_code = lang.get_non_code_ranges(lang.user_data, state.text, context.temp_allocator)
		}
		match_off, ok := find_matching_bracket_offset(primary.active, state.text, non_code)
		if !ok {
			clear_transient_stacks(state, .None)
			return
		}
		next_sels := make([]SelectionRange, 1)
		next_sels[0] = extend ? SelectionRange{anchor = primary.anchor, active = match_off} : collapsed(match_off)
		apply_selection_change(state, next_sels, lang, spec.title, extend)

	case .PrevOutlineItem:
		for i := len(state.outline.items) - 1; i >= 0; i -= 1 {
			item := state.outline.items[i]
			if item.offset < primary.active {
				next_sels := make([]SelectionRange, 1)
				next_sels[0] = collapsed(item.offset)
				apply_selection_change(state, next_sels, lang, spec.title, false)
				return
			}
		}

	case .NextOutlineItem:
		for item in state.outline.items {
			if item.offset > primary.active {
				next_sels := make([]SelectionRange, 1)
				next_sels[0] = collapsed(item.offset)
				apply_selection_change(state, next_sels, lang, spec.title, false)
				return
			}
		}
	}
}

// 分发物理键盘事件到状态机（返回是否消费了该事件）
dispatch_key_event :: proc(state: ^EditorState, input: KeyEventInput, lang: ^LanguageSemantics) -> bool {
	if input.is_composing do return false

	// 浮层激活时，无修饰的 Escape 优先关闭浮层
	if state.active_overlay != .None && input.key == .Escape && input.modifiers == {} {
		close_overlay(state)
		state.last_triggered_command = "关闭浮层"
		return true
	}

	// 匹配用户可配置的 33 条 IDEA 快捷键
	if matched, ok := match_command(state.bindings, state.has_selection_modifier, state.selection_modifier, input, lang); ok {
		if state.active_overlay == .Outline {
			if matched.command_id == .ShowOutline {
				close_overlay(state)
				state.last_triggered_command = "关闭大纲"
				return true
			}
			return false
		}
		spec := COMMAND_SPECS[matched.command_id]
		if spec.requires_editor_focus && !state.editor_focused {
			return false
		}
		execute_command(state, matched.command_id, matched.extend_selection, lang)
		return true
	}

	if !state.editor_focused || state.active_overlay == .Outline do return false

	// 兜底处理标准编辑器快捷键（Cmd+Z/Shift+Z/A + 方向键 + 退格 + 删除 + 回车 + Tab）
	if input.modifiers == {.Meta} {
		#partial switch input.key {
		case .Z:
			return undo_edit(state, lang)
		case .A:
			next_sels := make([]SelectionRange, 1)
			next_sels[0] = SelectionRange{anchor = 0, active = len(state.text)}
			apply_selection_change(state, next_sels, lang, "全选", false)
			return true
		}
	}
	if input.modifiers == {.Meta, .Shift} && input.key == .Z {
		return redo_edit(state, lang)
	}

	if input.modifiers == {} || input.modifiers == {.Shift} {
		extend := .Shift in input.modifiers
		#partial switch input.key {
		case .Left:
			apply_selection_change(state, move_horizontally(-1, state.text, state.selections, extend), lang, extend ? "向左扩选" : "左移光标", extend)
			return true
		case .Right:
			apply_selection_change(state, move_horizontally(1, state.text, state.selections, extend), lang, extend ? "向右扩选" : "右移光标", extend)
			return true
		case .Up:
			apply_selection_change(state, move_vertically(-1, state.text, state.selections, extend), lang, extend ? "向上扩选" : "上移光标", extend)
			return true
		case .Down:
			apply_selection_change(state, move_vertically(1, state.text, state.selections, extend), lang, extend ? "向下扩选" : "下移光标", extend)
			return true
		}
	}

	if input.modifiers == {} {
		#partial switch input.key {
		case .Backspace:
			backspace_at_carets(state, lang)
			return true
		case .Delete:
			delete_forward_at_carets(state, lang)
			return true
		case .Return:
			newline_at_carets(state, lang)
			return true
		case .Tab:
			indent_at_carets(state, false, lang)
			return true
		}
	}

	if input.modifiers == {.Shift} && input.key == .Tab {
		indent_at_carets(state, true, lang)
		return true
	}

	return false
}

// 切换语言模式并载入新语言示例源码
switch_language :: proc(state: ^EditorState, new_lang_index: int, lang: ^LanguageSemantics) {
	state.language_index = new_lang_index
	close_overlay(state)
	delete(state.text)
	delete(state.selections)
	state.text = strings.clone(lang.sample_code)
	state.selections = make([]SelectionRange, 1)
	state.selections[0] = collapsed(0)
	clear_transient_stacks(state, .None)
	for snap in state.undo_stack {
		delete(snap.text)
		delete(snap.selections)
	}
	clear(&state.undo_stack)
	for snap in state.redo_stack {
		delete(snap.text)
		delete(snap.selections)
	}
	clear(&state.redo_stack)
	refresh_outline(state, lang)
	state.last_triggered_command = fmt.aprintf("切换语言: %s", lang.label, allocator = context.temp_allocator)
}
