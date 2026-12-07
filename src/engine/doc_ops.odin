// src/engine/doc_ops.odin
// 纯函数文档与多光标演算：精确处理 UTF-8 偏移、智能行首、词边界、行编辑、多光标列扩展、括号栈与 AST 扩选

package engine

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// 将字节偏移限制在 [0, len(text)] 范围内并对齐到有效 UTF-8 字符边界
clamp_offset :: proc(offset: int, text: string) -> int {
	n := len(text)
	if offset <= 0 do return 0
	if offset >= n do return n
	// 若恰好落在 UTF-8 续字节（10xxxxxx）上，则向左回退至首字节
	pos := offset
	for pos > 0 && (text[pos] & 0xC0) == 0x80 {
		pos -= 1
	}
	return pos
}

// 构造折叠的单点光标
collapsed :: proc(offset: int) -> SelectionRange {
	return SelectionRange{anchor = offset, active = offset}
}

// 将有方向的选区规范为 [start, end) 闭开区间
to_ordered_range :: proc(sel: SelectionRange, text: string) -> TextRange {
	a := clamp_offset(sel.anchor, text)
	b := clamp_offset(sel.active, text)
	if a <= b do return TextRange{start = a, end = b}
	return TextRange{start = b, end = a}
}

// 向左移动一个 UTF-8 码点并返回新字节偏移
step_utf8_left :: proc(text: string, offset: int) -> int {
	pos := clamp_offset(offset, text)
	if pos <= 0 do return 0
	pos -= 1
	for pos > 0 && (text[pos] & 0xC0) == 0x80 {
		pos -= 1
	}
	return pos
}

// 向右移动一个 UTF-8 码点并返回新字节偏移
step_utf8_right :: proc(text: string, offset: int) -> int {
	pos := clamp_offset(offset, text)
	if pos >= len(text) do return len(text)
	_, width := utf8.decode_rune_in_string(text[pos:])
	if width <= 0 do width = 1
	return min(len(text), pos + width)
}

// 规范化选区列表：钳位、按起点排序、合并重叠或重复的光标与选区
normalize_selections :: proc(selections: []SelectionRange, text: string, allocator := context.allocator) -> []SelectionRange {
	if len(selections) == 0 {
		res := make([]SelectionRange, 1, allocator)
		res[0] = collapsed(0)
		return res
	}

	clamped := make([]SelectionRange, len(selections), context.temp_allocator)
	for sel, i in selections {
		clamped[i] = SelectionRange{
			anchor = clamp_offset(sel.anchor, text),
			active = clamp_offset(sel.active, text),
		}
	}

	// 按有序区间起点升序排列
	slice.sort_by(clamped, proc(a, b: SelectionRange) -> bool {
		as := min(a.anchor, a.active)
		ae := max(a.anchor, a.active)
		bs := min(b.anchor, b.active)
		be := max(b.anchor, b.active)
		if as != bs do return as < bs
		return ae < be
	})

	merged := make([dynamic]SelectionRange, allocator)
	for cur in clamped {
		if len(merged) == 0 {
			append(&merged, cur)
			continue
		}
		last := merged[len(merged) - 1]
		ps, pe := min(last.anchor, last.active), max(last.anchor, last.active)
		cs, ce := min(cur.anchor, cur.active), max(cur.anchor, cur.active)
		prev_empty := ps == pe
		cur_empty := cs == ce

		overlaps := false
		if prev_empty && cur_empty {
			overlaps = ps == cs
		} else if prev_empty || cur_empty {
			overlaps = cs >= ps && ce <= pe
		} else {
			overlaps = cs <= pe
		}

		if !overlaps {
			append(&merged, cur)
		} else {
			ns := min(ps, cs)
			ne := max(pe, ce)
			backward := last.active < last.anchor || cur.active < cur.anchor
			merged[len(merged) - 1] = backward ? SelectionRange{anchor = ne, active = ns} : SelectionRange{anchor = ns, active = ne}
		}
	}
	return merged[:]
}

// 计算文档所有行的字节起止边界
compute_line_bounds :: proc(text: string, allocator := context.allocator) -> []LineBound {
	bounds := make([dynamic]LineBound, allocator)
	line_start := 0
	for i := 0; i < len(text); i += 1 {
		if text[i] == '\n' {
			append(&bounds, LineBound{start = line_start, end = i})
			line_start = i + 1
		}
	}
	append(&bounds, LineBound{start = line_start, end = len(text)})
	return bounds[:]
}

// 计算某字节偏移对应的 0-based 行号与字符列号（按 UTF-8 码点计列）
line_and_column :: proc(offset: int, text: string) -> (line: int, column: int) {
	safe := clamp_offset(offset, text)
	bounds := compute_line_bounds(text, context.temp_allocator)
	for b, idx in bounds {
		if safe >= b.start && safe <= b.end {
			col := utf8.rune_count_in_string(text[b.start:safe])
			return idx, col
		}
	}
	last_idx := len(bounds) - 1
	last_b := bounds[last_idx]
	return last_idx, utf8.rune_count_in_string(text[last_b.start:last_b.end])
}

// 根据 0-based 行号与码点列号反算对应的 UTF-8 字节偏移
offset_at :: proc(line: int, column: int, text: string) -> int {
	bounds := compute_line_bounds(text, context.temp_allocator)
	safe_line := clamp(line, 0, len(bounds) - 1)
	b := bounds[safe_line]
	if column <= 0 do return b.start
	pos := b.start
	col := 0
	for pos < b.end && col < column {
		_, w := utf8.decode_rune_in_string(text[pos:b.end])
		if w <= 0 do w = 1
		pos += w
		col += 1
	}
	return pos
}

// 计算某一行行首空白缩进的字节长度
leading_indent_bytes :: proc(text: string, bound: LineBound) -> int {
	pos := bound.start
	for pos < bound.end && (text[pos] == ' ' || text[pos] == '\t') {
		pos += 1
	}
	return pos - bound.start
}

// 收集全部选区覆盖到的去重有序行索引
unique_selected_lines :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> []int {
	bounds := compute_line_bounds(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	seen := make(map[int]bool, len(norm) * 2, context.temp_allocator)
	lines := make([dynamic]int, allocator)

	for sel in norm {
		r := to_ordered_range(sel, text)
		start_line, _ := line_and_column(r.start, text)
		end_line, _ := line_and_column(r.end, text)
		// 若选区恰好结束于下一行第 0 列，则不把下一行算入受影响行
		if r.end > r.start && end_line < len(bounds) && r.end == bounds[end_line].start {
			end_line -= 1
		}
		for l := start_line; l <= max(start_line, end_line); l += 1 {
			if !seen[l] {
				seen[l] = true
				append(&lines, l)
			}
		}
	}
	slice.sort(lines[:])
	return lines[:]
}

// 字符分类（用于按词跳转与单词边界计算）
CharCategory :: enum {
	Space, // 空白字符
	Word,  // 标识符或汉字字符
	Punct, // 标点或符号
}

is_word_rune :: proc(r: rune) -> bool {
	return (r >= '0' && r <= '9') ||
		(r >= 'A' && r <= 'Z') ||
		(r >= 'a' && r <= 'z') ||
		r == '_' ||
		r == '$' ||
		r >= 0x4E00
}

is_whitespace_rune :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r == '\n' || r == '\r'
}

rune_category :: proc(r: rune) -> CharCategory {
	if is_whitespace_rune(r) do return .Space
	if is_word_rune(r) do return .Word
	return .Punct
}

// 获取光标所在位置的标识符/单词字节区间
word_range_at :: proc(offset: int, text: string) -> (TextRange, bool) {
	if len(text) == 0 do return {}, false
	safe := clamp_offset(offset, text)
	anchor := safe
	if anchor >= len(text) {
		anchor = step_utf8_left(text, len(text))
	}

	r, _ := utf8.decode_rune_in_string(text[anchor:])
	if !is_word_rune(r) && anchor > 0 {
		prev := step_utf8_left(text, anchor)
		pr, _ := utf8.decode_rune_in_string(text[prev:])
		if is_word_rune(pr) {
			anchor = prev
			r = pr
		}
	}
	if !is_word_rune(r) do return {}, false

	start := anchor
	for start > 0 {
		prev := step_utf8_left(text, start)
		pr, _ := utf8.decode_rune_in_string(text[prev:])
		if !is_word_rune(pr) do break
		start = prev
	}

	end := step_utf8_right(text, anchor)
	for end < len(text) {
		nr, w := utf8.decode_rune_in_string(text[end:])
		if !is_word_rune(nr) do break
		end += max(1, w)
	}
	return TextRange{start = start, end = end}, true
}

// 在文本中查找所有非重叠精确匹配区间
search_ranges :: proc(query: string, text: string, allocator := context.allocator) -> []TextRange {
	if len(query) == 0 || len(text) < len(query) do return nil
	results := make([dynamic]TextRange, allocator)
	pos := 0
	for pos <= len(text) - len(query) {
		idx := strings.index(text[pos:], query)
		if idx < 0 do break
		found := pos + idx
		append(&results, TextRange{start = found, end = found + len(query)})
		pos = found + max(1, len(query))
	}
	return results[:]
}

// MARK: - 光标与词导航

// IDEA Smart Home：在首个非空白字符与行首第 0 列之间往返切换
move_to_line_start :: proc(text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	bounds := compute_line_bounds(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	res := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		line, _ := line_and_column(sel.active, text)
		b := bounds[line]
		smart := b.start + leading_indent_bytes(text, b)
		target := sel.active == smart ? b.start : smart
		res[i] = extend ? SelectionRange{anchor = sel.anchor, active = target} : collapsed(target)
	}
	return normalize_selections(res, text, allocator)
}

// 跳到当前行末尾
move_to_line_end :: proc(text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	bounds := compute_line_bounds(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	res := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		line, _ := line_and_column(sel.active, text)
		target := bounds[line].end
		res[i] = extend ? SelectionRange{anchor = sel.anchor, active = target} : collapsed(target)
	}
	return normalize_selections(res, text, allocator)
}

// 跳到文件开头
move_to_file_start :: proc(text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	res := make([]SelectionRange, 1, allocator)
	if !extend {
		res[0] = collapsed(0)
		return res
	}
	norm := normalize_selections(selections, text, context.temp_allocator)
	res[0] = SelectionRange{anchor = norm[0].anchor, active = 0}
	return res
}

// 跳到文件末尾
move_to_file_end :: proc(text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	res := make([]SelectionRange, 1, allocator)
	if !extend {
		res[0] = collapsed(len(text))
		return res
	}
	norm := normalize_selections(selections, text, context.temp_allocator)
	res[0] = SelectionRange{anchor = norm[len(norm) - 1].anchor, active = len(text)}
	return res
}

step_word_left :: proc(text: string, offset: int) -> int {
	pos := clamp_offset(offset, text)
	for pos > 0 {
		prev := step_utf8_left(text, pos)
		r, _ := utf8.decode_rune_in_string(text[prev:pos])
		if !is_whitespace_rune(r) do break
		pos = prev
	}
	if pos > 0 {
		prev := step_utf8_left(text, pos)
		r, _ := utf8.decode_rune_in_string(text[prev:pos])
		cat := rune_category(r)
		for pos > 0 {
			p2 := step_utf8_left(text, pos)
			r2, _ := utf8.decode_rune_in_string(text[p2:pos])
			if rune_category(r2) != cat do break
			pos = p2
		}
	}
	return pos
}

step_word_right :: proc(text: string, offset: int) -> int {
	pos := clamp_offset(offset, text)
	for pos < len(text) {
		r, w := utf8.decode_rune_in_string(text[pos:])
		if !is_whitespace_rune(r) do break
		pos += max(1, w)
	}
	if pos < len(text) {
		r, _ := utf8.decode_rune_in_string(text[pos:])
		cat := rune_category(r)
		for pos < len(text) {
			r2, w2 := utf8.decode_rune_in_string(text[pos:])
			if rune_category(r2) != cat do break
			pos += max(1, w2)
		}
	}
	return pos
}

// 向左跳转一个词
move_word_left :: proc(text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	norm := normalize_selections(selections, text, context.temp_allocator)
	res := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		next := step_word_left(text, sel.active)
		res[i] = extend ? SelectionRange{anchor = sel.anchor, active = next} : collapsed(next)
	}
	return normalize_selections(res, text, allocator)
}

// 向右跳转一个词
move_word_right :: proc(text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	norm := normalize_selections(selections, text, context.temp_allocator)
	res := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		next := step_word_right(text, sel.active)
		res[i] = extend ? SelectionRange{anchor = sel.anchor, active = next} : collapsed(next)
	}
	return normalize_selections(res, text, allocator)
}

// 常规左右方向键移动（支持多光标和 Shift 选区）
move_horizontally :: proc(dir: int, text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	norm := normalize_selections(selections, text, context.temp_allocator)
	res := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		if !extend && sel.anchor != sel.active {
			r := to_ordered_range(sel, text)
			res[i] = collapsed(dir < 0 ? r.start : r.end)
			continue
		}
		next := dir < 0 ? step_utf8_left(text, sel.active) : step_utf8_right(text, sel.active)
		res[i] = extend ? SelectionRange{anchor = sel.anchor, active = next} : collapsed(next)
	}
	return normalize_selections(res, text, allocator)
}

// 常规上下方向键移动（支持多光标和 Shift 选区）
move_vertically :: proc(dir: int, text: string, selections: []SelectionRange, extend: bool, allocator := context.allocator) -> []SelectionRange {
	bounds := compute_line_bounds(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	res := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		line, col := line_and_column(sel.active, text)
		target_line := clamp(line + dir, 0, len(bounds) - 1)
		target := offset_at(target_line, col, text)
		res[i] = extend ? SelectionRange{anchor = sel.anchor, active = target} : collapsed(target)
	}
	return normalize_selections(res, text, allocator)
}

// 跳转到指定 1-based 行号（落在首个非空白字符处）
goto_line :: proc(text: string, line_1_based: int, allocator := context.allocator) -> []SelectionRange {
	bounds := compute_line_bounds(text, context.temp_allocator)
	idx := clamp(line_1_based - 1, 0, len(bounds) - 1)
	b := bounds[idx]
	res := make([]SelectionRange, 1, allocator)
	res[0] = collapsed(b.start + leading_indent_bytes(text, b))
	return res
}

// MARK: - 行级编辑操作

// 辅助将文档拆为动态行切片
split_lines_dyn :: proc(text: string, allocator := context.temp_allocator) -> [dynamic]string {
	parts := strings.split(text, "\n", allocator)
	dyn := make([dynamic]string, len(parts), allocator)
	copy(dyn[:], parts)
	return dyn
}

// 删除当前光标或选区覆盖的整行（Cmd+Y）
delete_lines :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	lines := split_lines_dyn(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	target_lines := unique_selected_lines(text, norm, context.temp_allocator)
	_, primary_col := line_and_column(norm[0].active, text)

	for i := len(target_lines) - 1; i >= 0; i -= 1 {
		idx := target_lines[i]
		if len(lines) == 1 {
			lines[0] = ""
		} else {
			ordered_remove(&lines, idx)
		}
	}

	new_text := strings.join(lines[:], "\n", allocator)
	next_sels := make([dynamic]SelectionRange, len(target_lines), context.temp_allocator)
	removed := 0
	for orig_line, i in target_lines {
		adj := min(orig_line - removed, len(lines) - 1)
		removed += 1
		next_sels[i] = collapsed(offset_at(adj, primary_col, new_text))
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels[:], new_text, allocator),
	}
}

// 按 IDEA 惯例提取剪贴板文本：存在非空选区时用换行拼接各选区文本；
// 全部光标折叠时复制去重后按行号升序的整行文本，每行都带末尾换行符
extract_clipboard_text :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> string {
	norm := normalize_selections(selections, text, context.temp_allocator)
	parts := make([dynamic]string, context.temp_allocator)
	for sel in norm {
		if sel.anchor == sel.active do continue
		r := to_ordered_range(sel, text)
		append(&parts, text[r.start:r.end])
	}
	if len(parts) > 0 {
		return strings.join(parts[:], "\n", allocator)
	}

	// 完全空文档没有任何行内容可复制，直接返回空串
	if len(text) == 0 do return strings.clone("", allocator)

	// 光标所在行按行号升序去重：多个光标落在同一行时只复制一次
	bounds := compute_line_bounds(text, context.temp_allocator)
	for line in unique_selected_lines(text, norm, context.temp_allocator) {
		append(&parts, text[bounds[line].start:bounds[line].end])
	}
	return strings.concatenate({strings.join(parts[:], "\n", context.temp_allocator), "\n"}, allocator)
}

// 剪切：剪贴板文本与复制共用同一套提取规则；全部光标折叠时按整行删除，
// 存在非空选区时只移除选区区间，折叠光标仅随前面的删除左移，不做额外退格
cut_text :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	norm := normalize_selections(selections, text, context.temp_allocator)
	has_selection := false
	for sel in norm {
		if sel.anchor != sel.active {
			has_selection = true
			break
		}
	}
	if !has_selection {
		return delete_lines(text, norm, allocator)
	}

	b := strings.builder_make(allocator)
	cursor := 0
	next_sels := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		r := to_ordered_range(sel, text)
		start := max(r.start, cursor)
		strings.write_string(&b, text[cursor:start])
		// 折叠光标保留自身落点：移除后位置就是当前写入位置
		next_sels[i] = collapsed(strings.builder_len(b))
		cursor = max(cursor, r.end)
	}
	strings.write_string(&b, text[cursor:])

	new_text := strings.to_string(b)
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 复制当前行到下方（Cmd+D）
duplicate_lines :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	lines := split_lines_dyn(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	target_lines := unique_selected_lines(text, norm, context.temp_allocator)
	inserted := 0
	CaretTarget :: struct { line, col: int }
	carets := make([dynamic]CaretTarget, context.temp_allocator)

	for orig_line in target_lines {
		cur_idx := orig_line + inserted
		col := 0
		for sel in norm {
			l, c := line_and_column(sel.active, text)
			if l == orig_line {
				col = c
				break
			}
		}
		inject_at(&lines, cur_idx + 1, lines[cur_idx])
		inserted += 1
		append(&carets, CaretTarget{line = cur_idx + 1, col = col})
	}

	new_text := strings.join(lines[:], "\n", allocator)
	next_sels := make([]SelectionRange, len(carets), context.temp_allocator)
	for c, i in carets {
		next_sels[i] = collapsed(offset_at(c.line, c.col, new_text))
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 折行但保持原光标位置不变（Cmd+Enter）
split_lines_keep_caret :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	norm := normalize_selections(selections, text, context.temp_allocator)
	bounds := compute_line_bounds(text, context.temp_allocator)
	b := strings.builder_make(allocator)
	cursor_pos := 0
	new_carets := make([]SelectionRange, len(norm), context.temp_allocator)

	for sel, i in norm {
		r := to_ordered_range(sel, text)
		line, _ := line_and_column(r.start, text)
		indent_len := leading_indent_bytes(text, bounds[line])
		indent := text[bounds[line].start : bounds[line].start + indent_len]
		strings.write_string(&b, text[cursor_pos:r.start])
		new_carets[i] = collapsed(strings.builder_len(b))
		strings.write_byte(&b, '\n')
		strings.write_string(&b, indent)
		cursor_pos = r.end
	}
	strings.write_string(&b, text[cursor_pos:])

	new_text := strings.to_string(b)
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(new_carets, new_text, allocator),
	}
}

// 合并相邻两行（Shift+Cmd+J）
join_lines :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	lines := split_lines_dyn(text, context.temp_allocator)
	target_lines := unique_selected_lines(text, selections, context.temp_allocator)
	CaretTarget :: struct { line, col: int }
	carets := make([dynamic]CaretTarget, context.temp_allocator)
	merged := 0

	for orig_line in target_lines {
		idx := orig_line - merged
		if idx < 0 || idx >= len(lines) - 1 {
			safe_idx := clamp(idx, 0, len(lines) - 1)
			append(&carets, CaretTarget{line = safe_idx, col = utf8.rune_count_in_string(lines[safe_idx])})
			continue
		}
		first := strings.trim_right_space(lines[idx])
		second := strings.trim_left_space(lines[idx + 1])
		sep := (len(first) > 0 && len(second) > 0) ? " " : ""
		caret_col := utf8.rune_count_in_string(first)
		combined := strings.concatenate({first, sep, second}, context.temp_allocator)
		lines[idx] = combined
		ordered_remove(&lines, idx + 1)
		merged += 1
		append(&carets, CaretTarget{line = idx, col = caret_col})
	}

	new_text := strings.join(lines[:], "\n", allocator)
	next_sels := make([]SelectionRange, len(carets), context.temp_allocator)
	for c, i in carets {
		next_sels[i] = collapsed(offset_at(c.line, c.col, new_text))
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 提取单行前导缩进片段
line_indent_slice :: proc(line: string) -> string {
	pos := 0
	for pos < len(line) && (line[pos] == ' ' || line[pos] == '\t') {
		pos += 1
	}
	return line[:pos]
}

// 在当前行下方插入带同级缩进的新行（Shift+Enter）
insert_line_below :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	lines := split_lines_dyn(text, context.temp_allocator)
	target_lines := unique_selected_lines(text, selections, context.temp_allocator)
	inserted := 0
	CaretTarget :: struct { line, col: int }
	carets := make([dynamic]CaretTarget, context.temp_allocator)

	for orig_line in target_lines {
		idx := orig_line + inserted
		indent := line_indent_slice(lines[idx])
		inject_at(&lines, idx + 1, indent)
		inserted += 1
		append(&carets, CaretTarget{line = idx + 1, col = utf8.rune_count_in_string(indent)})
	}

	new_text := strings.join(lines[:], "\n", allocator)
	next_sels := make([]SelectionRange, len(carets), context.temp_allocator)
	for c, i in carets {
		next_sels[i] = collapsed(offset_at(c.line, c.col, new_text))
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 在当前行上方插入带同级缩进的新行（Shift+Cmd+Enter）
insert_line_above :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	lines := split_lines_dyn(text, context.temp_allocator)
	target_lines := unique_selected_lines(text, selections, context.temp_allocator)
	inserted := 0
	CaretTarget :: struct { line, col: int }
	carets := make([dynamic]CaretTarget, context.temp_allocator)

	for orig_line in target_lines {
		idx := orig_line + inserted
		indent := line_indent_slice(lines[idx])
		inject_at(&lines, idx, indent)
		inserted += 1
		append(&carets, CaretTarget{line = idx, col = utf8.rune_count_in_string(indent)})
	}

	new_text := strings.join(lines[:], "\n", allocator)
	next_sels := make([]SelectionRange, len(carets), context.temp_allocator)
	for c, i in carets {
		next_sels[i] = collapsed(offset_at(c.line, c.col, new_text))
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 向上或向下整体移动选区覆盖的行（Alt+Up / Alt+Down）
move_lines :: proc(dir: int, text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	lines := split_lines_dyn(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	if len(lines) <= 1 {
		return TextEditResult{text = strings.clone(text, allocator), selections = normalize_selections(norm, text, allocator)}
	}

	sel_lines := unique_selected_lines(text, norm, context.temp_allocator)
	start_line := sel_lines[0]
	end_line := sel_lines[len(sel_lines) - 1]
	delta := 0

	if dir < 0 {
		if start_line <= 0 {
			return TextEditResult{text = strings.clone(text, allocator), selections = normalize_selections(norm, text, allocator)}
		}
		// 将上方相邻行搬到选区末尾之后，实现选区整块上移
		above := lines[start_line - 1]
		ordered_remove(&lines, start_line - 1)
		inject_at(&lines, end_line, above)
		delta = -1
	} else {
		if end_line >= len(lines) - 1 {
			return TextEditResult{text = strings.clone(text, allocator), selections = normalize_selections(norm, text, allocator)}
		}
		// 将下方相邻行搬到选区起点之前，实现选区整块下移
		below := lines[end_line + 1]
		ordered_remove(&lines, end_line + 1)
		inject_at(&lines, start_line, below)
		delta = 1
	}

	new_text := strings.join(lines[:], "\n", allocator)
	next_sels := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		al, ac := line_and_column(sel.anchor, text)
		cl, cc := line_and_column(sel.active, text)
		next_sels[i] = SelectionRange{
			anchor = offset_at(al + delta, ac, new_text),
			active = offset_at(cl + delta, cc, new_text),
		}
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 切换行注释（Cmd+/）
toggle_line_comments :: proc(text: string, selections: []SelectionRange, comment_prefix: string, allocator := context.allocator) -> TextEditResult {
	norm := normalize_selections(selections, text, context.temp_allocator)
	if len(comment_prefix) == 0 {
		return TextEditResult{text = strings.clone(text, allocator), selections = normalize_selections(norm, text, allocator)}
	}

	lines := split_lines_dyn(text, context.temp_allocator)
	target_lines := unique_selected_lines(text, norm, context.temp_allocator)
	non_empty := make([dynamic]int, context.temp_allocator)
	for idx in target_lines {
		if len(strings.trim_space(lines[idx])) > 0 {
			append(&non_empty, idx)
		}
	}
	check_lines := len(non_empty) > 0 ? non_empty[:] : target_lines
	marker_with_space := strings.concatenate({comment_prefix, " "}, context.temp_allocator)

	all_commented := true
	for idx in check_lines {
		trimmed := strings.trim_left_space(lines[idx])
		if !strings.has_prefix(trimmed, comment_prefix) {
			all_commented = false
			break
		}
	}

	LineAdj :: struct { threshold_col, delta_col: int }
	adjs := make(map[int]LineAdj, len(target_lines), context.temp_allocator)

	if all_commented {
		for idx in check_lines {
			line := lines[idx]
			indent_bytes := len(line_indent_slice(line))
			indent_cols := utf8.rune_count_in_string(line[:indent_bytes])
			rest := line[indent_bytes:]
			remove_bytes := strings.has_prefix(rest, marker_with_space) ? len(marker_with_space) : len(comment_prefix)
			remove_cols := utf8.rune_count_in_string(rest[:remove_bytes])
			lines[idx] = strings.concatenate({line[:indent_bytes], line[indent_bytes + remove_bytes:]}, context.temp_allocator)
			adjs[idx] = LineAdj{threshold_col = indent_cols, delta_col = -remove_cols}
		}
	} else {
		min_indent_bytes := max(int)
		for idx in check_lines {
			ib := len(line_indent_slice(lines[idx]))
			if ib < min_indent_bytes do min_indent_bytes = ib
		}
		if min_indent_bytes == max(int) do min_indent_bytes = 0
		marker_cols := utf8.rune_count_in_string(marker_with_space)

		for idx in target_lines {
			line := lines[idx]
			pad_len := max(0, min_indent_bytes - len(line))
			pad := pad_len > 0 ? strings.repeat(" ", pad_len, context.temp_allocator) : ""
			insert_at := min(min_indent_bytes, len(line))
			threshold_col := utf8.rune_count_in_string(line[:insert_at]) + pad_len
			lines[idx] = strings.concatenate({line[:insert_at], pad, marker_with_space, line[insert_at:]}, context.temp_allocator)
			adjs[idx] = LineAdj{threshold_col = threshold_col, delta_col = pad_len + marker_cols}
		}
	}

	new_text := strings.join(lines[:], "\n", allocator)
	adjust_off := proc(off: int, orig: string, updated: string, adjs: map[int]LineAdj) -> int {
		l, c := line_and_column(off, orig)
		adj, ok := adjs[l]
		if !ok do return offset_at(l, c, updated)
		next_col := c
		if adj.delta_col > 0 {
			if c >= adj.threshold_col do next_col = c + adj.delta_col
		} else {
			if c > adj.threshold_col do next_col = max(adj.threshold_col, c + adj.delta_col)
		}
		return offset_at(l, next_col, updated)
	}

	next_sels := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		next_sels[i] = SelectionRange{
			anchor = adjust_off(sel.anchor, text, new_text, adjs),
			active = adjust_off(sel.active, text, new_text, adjs),
		}
	}
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// MARK: - 多光标文本输入与可逆列扩展

// 在所有光标/选区位置同步替换文本（用于打字、粘贴、回车与多光标退格）
replace_selections :: proc(text: string, selections: []SelectionRange, insert_str: string, allocator := context.allocator) -> TextEditResult {
	norm := normalize_selections(selections, text, context.temp_allocator)
	b := strings.builder_make(allocator)
	cursor := 0
	next_sels := make([]SelectionRange, len(norm), context.temp_allocator)

	for sel, i in norm {
		r := to_ordered_range(sel, text)
		strings.write_string(&b, text[cursor:r.start])
		strings.write_string(&b, insert_str)
		caret := strings.builder_len(b)
		next_sels[i] = collapsed(caret)
		cursor = r.end
	}
	strings.write_string(&b, text[cursor:])

	new_text := strings.to_string(b)
	return TextEditResult{
		text = new_text,
		selections = normalize_selections(next_sels, new_text, allocator),
	}
}

// 多光标退格删除（Backspace）
delete_backward :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	norm := normalize_selections(selections, text, context.temp_allocator)
	expanded := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		r := to_ordered_range(sel, text)
		if r.start == r.end {
			prev := step_utf8_left(text, r.start)
			expanded[i] = SelectionRange{anchor = prev, active = r.end}
		} else {
			expanded[i] = sel
		}
	}
	return replace_selections(text, expanded, "", allocator)
}

// 多光标向后删除（Delete）
delete_forward :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> TextEditResult {
	norm := normalize_selections(selections, text, context.temp_allocator)
	expanded := make([]SelectionRange, len(norm), context.temp_allocator)
	for sel, i in norm {
		r := to_ordered_range(sel, text)
		if r.start == r.end {
			next := step_utf8_right(text, r.end)
			expanded[i] = SelectionRange{anchor = r.start, active = next}
		} else {
			expanded[i] = sel
		}
	}
	return replace_selections(text, expanded, "", allocator)
}

// IDEA 风格可逆列光标扩展/收缩（Ctrl+Shift+Up / Down）
update_column_carets :: proc(
	dir: int,
	text: string,
	selections: []SelectionRange,
	has_anchor: bool,
	anchor_state: ColumnCaretAnchor,
	allocator := context.allocator,
) -> (next_sels: []SelectionRange, next_anchor: ColumnCaretAnchor) {
	bounds := compute_line_bounds(text, context.temp_allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	primary := norm[0]
	pl, pc := line_and_column(primary.active, text)

	base := has_anchor ? anchor_state : ColumnCaretAnchor{
		anchor_line = pl,
		head_line = pl,
		target_column = pc,
	}

	next_head := clamp(base.head_line + dir, 0, len(bounds) - 1)
	lower := min(base.anchor_line, next_head)
	upper := max(base.anchor_line, next_head)
	out := make([]SelectionRange, upper - lower + 1, allocator)

	for idx := 0; idx < len(out); idx += 1 {
		line_idx := lower + idx
		out[idx] = collapsed(offset_at(line_idx, base.target_column, text))
	}
	return out, ColumnCaretAnchor{
		anchor_line = base.anchor_line,
		head_line = next_head,
		target_column = base.target_column,
	}
}

// 选中下一个相同匹配（Ctrl+G：首次选中光标所在词，之后依次追加下一处匹配）
select_next_occurrence :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> []SelectionRange {
	norm := normalize_selections(selections, text, context.temp_allocator)
	first_r := to_ordered_range(norm[0], text)

	if len(norm) == 1 && first_r.start == first_r.end {
		word, ok := word_range_at(first_r.start, text)
		if !ok do return normalize_selections(norm, text, allocator)
		res := make([]SelectionRange, 1, allocator)
		res[0] = SelectionRange{anchor = word.start, active = word.end}
		return res
	}

	seed_idx := -1
	for sel, i in norm {
		if sel.anchor != sel.active {
			seed_idx = i
			break
		}
	}
	if seed_idx < 0 do return normalize_selections(norm, text, allocator)

	seed_r := to_ordered_range(norm[seed_idx], text)
	needle := text[seed_r.start:seed_r.end]
	matches := search_ranges(needle, text, context.temp_allocator)
	if len(matches) == 0 do return normalize_selections(norm, text, allocator)

	last_r := to_ordered_range(norm[len(norm) - 1], text)
	is_selected := proc(m: TextRange, list: []SelectionRange, txt: string) -> bool {
		for s in list {
			sr := to_ordered_range(s, txt)
			if sr.start == m.start && sr.end == m.end do return true
		}
		return false
	}

	// 先找排在当前最后一个选区之后的新匹配，再回绕到文档开头寻找
	chosen: TextRange
	found := false
	for m in matches {
		if m.start >= last_r.end && !is_selected(m, norm, text) {
			chosen = m
			found = true
			break
		}
	}
	if !found {
		for m in matches {
			if m.start < last_r.end && !is_selected(m, norm, text) {
				chosen = m
				found = true
				break
			}
		}
	}
	if !found do return normalize_selections(norm, text, allocator)

	combined := make([]SelectionRange, len(norm) + 1, context.temp_allocator)
	copy(combined, norm)
	combined[len(norm)] = SelectionRange{anchor = chosen.start, active = chosen.end}
	return normalize_selections(combined, text, allocator)
}

// 选中全篇所有相同匹配（Ctrl+Cmd+G）
select_all_occurrences :: proc(text: string, selections: []SelectionRange, allocator := context.allocator) -> []SelectionRange {
	norm := normalize_selections(selections, text, context.temp_allocator)
	ordered := to_ordered_range(norm[0], text)
	needle := ""
	if ordered.end > ordered.start {
		needle = text[ordered.start:ordered.end]
	} else if word, ok := word_range_at(ordered.start, text); ok {
		needle = text[word.start:word.end]
	}
	if len(needle) == 0 do return normalize_selections(norm, text, allocator)

	matches := search_ranges(needle, text, context.temp_allocator)
	if len(matches) == 0 do return normalize_selections(norm, text, allocator)

	out := make([]SelectionRange, len(matches), context.temp_allocator)
	for m, i in matches {
		out[i] = SelectionRange{anchor = m.start, active = m.end}
	}
	return normalize_selections(out, text, allocator)
}

// MARK: - 括号匹配、AST 扩选与大纲映射

is_open_bracket :: proc(ch: u8) -> bool {
	return ch == '(' || ch == '[' || ch == '{'
}

is_close_bracket :: proc(ch: u8) -> bool {
	return ch == ')' || ch == ']' || ch == '}'
}

matching_bracket_char :: proc(ch: u8) -> u8 {
	switch ch {
	case '(': return ')'
	case '[': return ']'
	case '{': return '}'
	case ')': return '('
	case ']': return '['
	case '}': return '{'
	}
	return 0
}

// 判断某字节偏移是否落入注释或字符串等非代码区间
is_in_non_code :: proc(idx: int, non_code: []TextRange) -> bool {
	for r in non_code {
		if idx >= r.start && idx < r.end do return true
	}
	return false
}

// 查找包裹当前光标的最内层外围左括号（自动跳过注释与字符串）
find_enclosing_open_bracket :: proc(offset: int, text: string, non_code: []TextRange) -> (int, bool) {
	close_stack := make([dynamic]u8, context.temp_allocator)
	i := min(offset, len(text)) - 1
	for i >= 0 {
		if is_in_non_code(i, non_code) {
			i -= 1
			continue
		}
		ch := text[i]
		if is_close_bracket(ch) {
			append(&close_stack, ch)
		} else if is_open_bracket(ch) {
			expected := matching_bracket_char(ch)
			if len(close_stack) > 0 && close_stack[len(close_stack) - 1] == expected {
				pop(&close_stack)
			} else {
				return i, true
			}
		}
		i -= 1
	}
	return 0, false
}

// 查找光标处括号对应的配对括号位置（自动跳过注释与字符串）
find_matching_bracket_offset :: proc(offset: int, text: string, non_code: []TextRange) -> (int, bool) {
	candidates := [2]int{offset, offset - 1}
	for pos in candidates {
		if pos < 0 || pos >= len(text) || is_in_non_code(pos, non_code) do continue
		ch := text[pos]
		if !is_open_bracket(ch) && !is_close_bracket(ch) do continue
		open_flag := is_open_bracket(ch)
		target := matching_bracket_char(ch)
		step := open_flag ? 1 : -1
		depth := 0
		idx := pos + step
		for idx >= 0 && idx < len(text) {
			if !is_in_non_code(idx, non_code) {
				cur := text[idx]
				if cur == ch {
					depth += 1
				} else if cur == target {
					if depth == 0 do return idx, true
					depth -= 1
				}
			}
			idx += step
		}
	}
	return 0, false
}

// 收集代码中的成对括号内外范围（作为扩选候选之一）
collect_bracket_pair_ranges :: proc(text: string, non_code: []TextRange, allocator := context.temp_allocator) -> []TextRange {
	StackEntry :: struct { ch: u8, start: int }
	stack := make([dynamic]StackEntry, context.temp_allocator)
	ranges := make([dynamic]TextRange, allocator)

	for i := 0; i < len(text); i += 1 {
		if is_in_non_code(i, non_code) do continue
		ch := text[i]
		if is_open_bracket(ch) {
			append(&stack, StackEntry{ch = ch, start = i})
		} else if is_close_bracket(ch) {
			expected := matching_bracket_char(ch)
			for s := len(stack) - 1; s >= 0; s -= 1 {
				if stack[s].ch == expected {
					open_start := stack[s].start
					resize(&stack, s)
					append(&ranges, TextRange{start = open_start, end = i + 1})
					if i > open_start + 1 {
						append(&ranges, TextRange{start = open_start + 1, end = i})
					}
					break
				}
			}
		}
	}
	return ranges[:]
}

// 判断文本层级候选是否与结构作用域/括号区间发生跨边界部分重叠
crosses_structural_boundary :: proc(cand: TextRange, structural: []TextRange) -> bool {
	for r in structural {
		if (r.start >= cand.start && r.start < cand.end && r.end > cand.end) ||
		   (r.start < cand.start && r.end > cand.start && r.end <= cand.end) {
			return true
		}
	}
	return false
}

// 收集词 -> 行内有效部分 -> 整行 -> 段落 -> 全文的文本层级范围（自动剔除跨 AST/括号边界的半截行或段落）
collect_text_hierarchy_ranges :: proc(
	text: string,
	sel: SelectionRange,
	structural: []TextRange = nil,
	allocator := context.temp_allocator,
) -> []TextRange {
	candidates := make([dynamic]TextRange, allocator)
	ordered := to_ordered_range(sel, text)

	if word, ok := word_range_at(ordered.start, text); ok {
		append(&candidates, word)
	}

	bounds := compute_line_bounds(text, context.temp_allocator)
	line, _ := line_and_column(ordered.start, text)
	lb := bounds[line]
	trimmed_start := lb.start + leading_indent_bytes(text, lb)
	if trimmed_start < lb.end {
		trimmed_line := TextRange{start = trimmed_start, end = lb.end}
		if !crosses_structural_boundary(trimmed_line, structural) {
			append(&candidates, trimmed_line)
		}
	}
	full_line := TextRange{start = lb.start, end = lb.end}
	if !crosses_structural_boundary(full_line, structural) {
		append(&candidates, full_line)
	}

	// 段落范围（以空行分隔连续非空行）
	para_start := line
	for para_start > 0 && len(strings.trim_space(text[bounds[para_start - 1].start : bounds[para_start - 1].end])) > 0 {
		para_start -= 1
	}
	para_end := line
	for para_end < len(bounds) - 1 && len(strings.trim_space(text[bounds[para_end + 1].start : bounds[para_end + 1].end])) > 0 {
		para_end += 1
	}
	if para_end >= para_start {
		para_range := TextRange{start = bounds[para_start].start, end = bounds[para_end].end}
		if !crosses_structural_boundary(para_range, structural) {
			append(&candidates, para_range)
		}
	}

	if len(text) > 0 {
		append(&candidates, TextRange{start = 0, end = len(text)})
	}
	return candidates[:]
}

// 计算单步扩大选区结果（Cmd+E：融合词/行/括号/Tree-sitter AST 节点/段落/全文）
compute_expanded_selection :: proc(text: string, sel: SelectionRange, lang: ^LanguageSemantics) -> SelectionRange {
	ordered := to_ordered_range(sel, text)
	non_code: []TextRange
	if lang != nil && lang.supports_ast && lang.get_non_code_ranges != nil {
		non_code = lang.get_non_code_ranges(lang.user_data, text, context.temp_allocator)
	}

	// 先收集配对括号与 AST 作用域，再用它们过滤掉跨块边界的半截行级/段落候选
	structural := make([dynamic]TextRange, context.temp_allocator)
	for r in collect_bracket_pair_ranges(text, non_code, context.temp_allocator) do append(&structural, r)
	if lang != nil && lang.supports_ast && lang.get_ast_scopes != nil {
		for r in lang.get_ast_scopes(lang.user_data, text, ordered, context.temp_allocator) do append(&structural, r)
	}

	candidates := make([dynamic]TextRange, context.temp_allocator)
	for r in collect_text_hierarchy_ranges(text, sel, structural[:], context.temp_allocator) do append(&candidates, r)
	for r in structural do append(&candidates, r)

	cur_len := ordered.end - ordered.start
	best: TextRange
	best_len := max(int)
	found := false

	// 挑选严格包含并大于当前选区的最小候选范围
	for c in candidates {
		clen := c.end - c.start
		if c.start <= ordered.start && c.end >= ordered.end && clen > cur_len && (c.start < ordered.start || c.end > ordered.end) {
			if !found || clen < best_len {
				best = c
				best_len = clen
				found = true
			}
		}
	}

	if !found do return sel
	return sel.active < sel.anchor ? SelectionRange{anchor = best.end, active = best.start} : SelectionRange{anchor = best.start, active = best.end}
}

// 根据主光标位置计算当前所处的大纲条目索引
compute_active_outline_index :: proc(items: []OutlineItem, cursor_offset: int) -> int {
	if len(items) == 0 do return -1
	active := -1
	for item, i in items {
		if item.offset <= cursor_offset {
			active = i
		} else {
			break
		}
	}
	return active
}

// 同步大纲列表与当前高亮条目标记
sync_outline_state :: proc(text: string, selections: []SelectionRange, lang: ^LanguageSemantics, open: bool, allocator := context.allocator) -> OutlineState {
	if lang == nil || !lang.supports_outline || lang.get_outline_items == nil {
		return OutlineState{open = false, active_index = -1}
	}
	items := lang.get_outline_items(lang.user_data, text, allocator)
	norm := normalize_selections(selections, text, context.temp_allocator)
	active := compute_active_outline_index(items, norm[0].active)
	return OutlineState{
		open = len(items) > 0 ? open : false,
		items = items,
		active_index = active,
	}
}
