// src/ui/editor_view.odin
// 主编辑器画布渲染与鼠标/滚轮/IME交互：行号、高亮、配对括号、同词全篇标注、多选区与多光标

package ui

import "../engine"
import "core:fmt"
import "core:strings"
import sdl3 "vendor:sdl3"

// 界面交互与滚动临时状态
EditorUIState :: struct {
	scroll_x:          f32,              // 代码区水平滚动偏移
	scroll_y:          f32,              // 代码区垂直滚动偏移
	sidebar_scroll_y:  f32,              // 右侧 Keymap 面板滚动偏移
	outline_scroll_y:  f32,              // 大纲弹窗列表滚动偏移
	dragging:          bool,             // 是否正在鼠标拖选
	drag_anchor:       int,              // 鼠标拖选锚点字节偏移
	last_click_ticks:  u64,              // 上次点击毫秒时间戳（用于双击选词）
	last_click_offset: int,              // 上次点击字节偏移
	ime_preedit:       string,           // 输入法预编辑组合文本
	blink_start_ticks: u64,              // 光标闪烁基准时刻
	recording_active:  bool,             // 是否正在录制单个快捷键
	recording_cmd:     engine.CommandId, // 正在录制的命令 ID
	find_focus_field:  enum { Find, Replace }, // 查找/替换条当前聚焦的输入框
	mouse_x:           f32,              // 当前鼠标 X 坐标
	mouse_y:           f32,              // 当前鼠标 Y 坐标
	mouse_down:        bool,             // 鼠标左键是否按下
}

// 计算主代码编辑区矩形（排除顶部工具栏、底部状态栏与右侧 Keymap 面板）
get_editor_area_rect :: proc(win_w, win_h: f32) -> Rect {
	return Rect{
		x = 0,
		y = TOOLBAR_HEIGHT,
		w = max(240, win_w - SIDEBAR_WIDTH),
		h = max(160, win_h - TOOLBAR_HEIGHT - STATUS_HEIGHT),
	}
}

// 计算代码文本视口矩形（扣除左侧行号槽）
get_code_viewport_rect :: proc(editor_rect: Rect) -> Rect {
	return Rect{
		x = editor_rect.x + GUTTER_WIDTH,
		y = editor_rect.y,
		w = max(100, editor_rect.w - GUTTER_WIDTH),
		h = editor_rect.h,
	}
}

// 将文档内某字节偏移换算为相对于代码区原点的像素坐标
offset_to_xy :: proc(atlas: ^FontAtlas, text: string, bounds: []engine.LineBound, offset: int) -> (px: f32, py: f32) {
	line, _ := engine.line_and_column(offset, text)
	b := bounds[line]
	safe_off := clamp(offset, b.start, b.end)
	prefix := text[b.start:safe_off]
	px = measure_text_width(atlas, prefix, .Code)
	py = f32(line) * LINE_HEIGHT
	return px, py
}

// 将屏幕像素坐标转换为文档 UTF-8 字节偏移
xy_to_offset :: proc(atlas: ^FontAtlas, ui: ^EditorUIState, editor_rect: Rect, text: string, mx, my: f32) -> int {
	bounds := engine.compute_line_bounds(text, context.temp_allocator)
	rel_y := my - editor_rect.y - CODE_PAD_Y + ui.scroll_y
	line_idx := clamp(int(rel_y / LINE_HEIGHT), 0, len(bounds) - 1)
	b := bounds[line_idx]
	line_text := text[b.start:b.end]
	rel_x := mx - (editor_rect.x + GUTTER_WIDTH + CODE_PAD_X) + ui.scroll_x
	local_byte := find_byte_offset_at_x(atlas, line_text, rel_x, .Code)
	return b.start + local_byte
}

// 确保主光标保持在可视窗口内（任何键盘导航/编辑/跳转后调用）
ensure_primary_caret_visible :: proc(atlas: ^FontAtlas, ui: ^EditorUIState, win_w, win_h: f32, state: ^engine.EditorState) {
	if len(state.selections) == 0 do return
	editor_rect := get_editor_area_rect(win_w, win_h)
	code_rect := get_code_viewport_rect(editor_rect)
	bounds := engine.compute_line_bounds(state.text, context.temp_allocator)
	px, py := offset_to_xy(atlas, state.text, bounds, state.selections[0].active)

	// 垂直可见性夹紧
	view_top := ui.scroll_y
	view_bottom := ui.scroll_y + code_rect.h - CODE_PAD_Y * 2
	if py < view_top {
		ui.scroll_y = max(0, py)
	} else if py + LINE_HEIGHT > view_bottom {
		ui.scroll_y = max(0, py + LINE_HEIGHT - (code_rect.h - CODE_PAD_Y * 2))
	}

	// 水平可见性夹紧
	max_scroll_y := max(f32(0), f32(len(bounds)) * LINE_HEIGHT + CODE_PAD_Y * 2 - code_rect.h)
	ui.scroll_y = clamp(ui.scroll_y, 0, max_scroll_y)

	view_left := ui.scroll_x
	view_right := ui.scroll_x + code_rect.w - CODE_PAD_X * 2 - 24
	if px < view_left {
		ui.scroll_x = max(0, px - 24)
	} else if px > view_right {
		ui.scroll_x = max(0, px - (code_rect.w - CODE_PAD_X * 2 - 36))
	}
}

// 将主光标像素位置同步给 SDL3，使 macOS 中文输入法候选框精确贴近光标
sync_ime_text_input_area :: proc(window: ^sdl3.Window, atlas: ^FontAtlas, ui: ^EditorUIState, win_w, win_h: f32, state: ^engine.EditorState) {
	if window == nil || len(state.selections) == 0 do return
	editor_rect := get_editor_area_rect(win_w, win_h)
	bounds := engine.compute_line_bounds(state.text, context.temp_allocator)
	px, py := offset_to_xy(atlas, state.text, bounds, state.selections[0].active)
	screen_x := editor_rect.x + GUTTER_WIDTH + CODE_PAD_X + px - ui.scroll_x
	screen_y := editor_rect.y + CODE_PAD_Y + py - ui.scroll_y
	area := sdl3.Rect{
		x = i32(clamp(screen_x, 0, win_w - 40)),
		y = i32(clamp(screen_y, 0, win_h - 40)),
		w = 2,
		h = i32(LINE_HEIGHT),
	}
	_ = sdl3.SetTextInputArea(window, &area, 0)
}

// 绘制跨行或行内字节区间的高亮背景矩形
draw_range_highlight :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	text: string,
	bounds: []engine.LineBound,
	code_x, code_y: f32,
	r: engine.TextRange,
	fill_col: Color,
	border_col: Color = Color{0, 0, 0, 0},
) {
	if r.end <= r.start do return
	sl, _ := engine.line_and_column(r.start, text)
	el, _ := engine.line_and_column(r.end, text)
	for line_idx := sl; line_idx <= el; line_idx += 1 {
		b := bounds[line_idx]
		seg_start := max(r.start, b.start)
		seg_end := min(r.end, b.end)
		x0 := code_x + measure_text_width(atlas, text[b.start:seg_start], .Code)
		x1 := code_x + measure_text_width(atlas, text[b.start:seg_end], .Code)
		// 若选区跨过本行换行符，向右追加半字符提示宽度
		if line_idx < el && seg_end == b.end {
			x1 += 8.0
		}
		if x1 <= x0 do x1 = x0 + 4.0
		rect := Rect{
			x = x0,
			y = code_y + f32(line_idx) * LINE_HEIGHT + 1,
			w = x1 - x0,
			h = LINE_HEIGHT - 2,
		}
		fill_rect(renderer, rect, fill_col)
		if border_col.a > 0 {
			stroke_rect(renderer, rect, border_col)
		}
	}
}

// 渲染主代码编辑器画布（背景、行号、高亮层、代码文本、配对括号、选区与闪烁多光标）
render_editor_view :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	state: ^engine.EditorState,
	lang: ^engine.LanguageSemantics,
	win_w, win_h: f32,
	now_ticks: u64,
) {
	editor_rect := get_editor_area_rect(win_w, win_h)
	code_rect := get_code_viewport_rect(editor_rect)
	fill_rect(renderer, editor_rect, COL_BG_ROOT)

	bounds := engine.compute_line_bounds(state.text, context.temp_allocator)
	norm := engine.normalize_selections(state.selections, state.text, context.temp_allocator)
	primary := norm[0]
	primary_line, _ := engine.line_and_column(primary.active, state.text)

	// 确定可视行范围以实现高效裁剪渲染
	first_vis := clamp(int((ui.scroll_y - CODE_PAD_Y) / LINE_HEIGHT), 0, len(bounds) - 1)
	last_vis := clamp(int((ui.scroll_y + code_rect.h) / LINE_HEIGHT) + 1, 0, len(bounds) - 1)

	code_origin_x := code_rect.x + CODE_PAD_X - ui.scroll_x
	code_origin_y := code_rect.y + CODE_PAD_Y - ui.scroll_y

	// 1. 先绘制代码视口内的各高亮背景层
	set_clip_rect(renderer, code_rect)

	// 当前行高亮背景
	for line_idx := first_vis; line_idx <= last_vis; line_idx += 1 {
		is_caret_line := false
		for sel in norm {
			l, _ := engine.line_and_column(sel.active, state.text)
			if l == line_idx {
				is_caret_line = true
				break
			}
		}
		if is_caret_line {
			fill_rect(renderer, Rect{
				x = code_rect.x,
				y = code_origin_y + f32(line_idx) * LINE_HEIGHT,
				w = code_rect.w,
				h = LINE_HEIGHT,
			}, COL_ACTIVE_LINE)
		}
	}

	// 同词全篇匹配高亮（取主选区非跨行文本或光标处单词）
	occ_needle := ""
	pr := engine.to_ordered_range(primary, state.text)
	if pr.end > pr.start {
		cand := state.text[pr.start:pr.end]
		if !strings.contains_rune(cand, '\n') && len(cand) > 0 {
			occ_needle = cand
		}
	} else if wr, ok := engine.word_range_at(primary.active, state.text); ok {
		occ_needle = state.text[wr.start:wr.end]
	}
	if len(occ_needle) > 0 {
		occ_ranges := engine.search_ranges(occ_needle, state.text, context.temp_allocator)
		if len(occ_ranges) > 1 {
			for mr in occ_ranges {
				draw_range_highlight(renderer, atlas, state.text, bounds, code_origin_x, code_origin_y, mr, COL_OCCURRENCE)
			}
		}
	}

	// 查找/替换命中高亮
	if (state.active_overlay == .Find || state.active_overlay == .Replace) && len(state.find_query) > 0 {
		matches := engine.search_ranges(state.find_query, state.text, context.temp_allocator)
		for mr, idx in matches {
			// 显式分支避免 Odin -o:speed 对 [4]u8 颜色常量三元表达式的误优化
			col := COL_FIND_MATCH
			if idx == state.active_find_index {
				col = COL_FIND_ACTIVE
			}
			draw_range_highlight(renderer, atlas, state.text, bounds, code_origin_x, code_origin_y, mr, col)
		}
	}

	// 配对括号高亮（自动通过 Tree-sitter 非代码区间跳过注释和字符串里的假括号）
	non_code: []engine.TextRange
	if lang != nil && lang.supports_ast && lang.get_non_code_ranges != nil {
		non_code = lang.get_non_code_ranges(lang.user_data, state.text, context.temp_allocator)
	}
	for check_pos in ([2]int{primary.active, primary.active - 1}) {
		if check_pos < 0 || check_pos >= len(state.text) || engine.is_in_non_code(check_pos, non_code) do continue
		ch := state.text[check_pos]
		if engine.is_open_bracket(ch) || engine.is_close_bracket(ch) {
			if match_pos, ok := engine.find_matching_bracket_offset(primary.active, state.text, non_code); ok {
				draw_range_highlight(renderer, atlas, state.text, bounds, code_origin_x, code_origin_y, engine.TextRange{start = check_pos, end = check_pos + 1}, COL_BRACKET_BG, COL_BRACKET_BORDER)
				draw_range_highlight(renderer, atlas, state.text, bounds, code_origin_x, code_origin_y, engine.TextRange{start = match_pos, end = match_pos + 1}, COL_BRACKET_BG, COL_BRACKET_BORDER)
			}
			break
		}
	}

	// 选区矩形渲染
	for sel in norm {
		if sel.anchor != sel.active {
			r := engine.to_ordered_range(sel, state.text)
			draw_range_highlight(renderer, atlas, state.text, bounds, code_origin_x, code_origin_y, r, COL_SELECTION)
		}
	}

	// 2. 获取并绘制可视区 Tree-sitter 语法高亮文本
	var_spans: []engine.HighlightSpan
	if lang != nil && lang.get_highlights != nil {
		var_spans = lang.get_highlights(lang.user_data, state.text, context.temp_allocator)
	}
	for line_idx := first_vis; line_idx <= last_vis; line_idx += 1 {
		b := bounds[line_idx]
		line_text := state.text[b.start:b.end]
		ly := code_origin_y + f32(line_idx) * LINE_HEIGHT
		if len(var_spans) > 0 {
			draw_highlighted_line(atlas, line_text, b.start, var_spans, code_origin_x, ly)
		} else {
			draw_text(atlas, line_text, code_origin_x, ly, .Code, token_color(.Normal))
		}
	}

	// 3. 输入法组合态预编辑文本（带下划线显示在主光标处）
	if len(ui.ime_preedit) > 0 {
		px, py := offset_to_xy(atlas, state.text, bounds, primary.active)
		pre_w := measure_text_width(atlas, ui.ime_preedit, .Code)
		sx := code_origin_x + px
		sy := code_origin_y + py
		fill_rect(renderer, Rect{x = sx, y = sy + 1, w = pre_w + 2, h = LINE_HEIGHT - 2}, Color{45, 58, 82, 235})
		draw_text(atlas, ui.ime_preedit, sx, sy, .Code, COL_TEXT_PRIMARY)
		draw_line(renderer, sx, sy + LINE_HEIGHT - 2, sx + pre_w, sy + LINE_HEIGHT - 2, COL_ACCENT_BLUE)
	}

	// 4. 绘制闪烁多光标
	elapsed := now_ticks - ui.blink_start_ticks
	caret_visible := !state.editor_focused || ((elapsed / 530) % 2 == 0)
	if caret_visible {
		pre_shift := len(ui.ime_preedit) > 0 ? measure_text_width(atlas, ui.ime_preedit, .Code) : 0
		for sel, idx in norm {
			px, py := offset_to_xy(atlas, state.text, bounds, sel.active)
			cx := code_origin_x + px + (idx == 0 ? pre_shift : 0)
			cy := code_origin_y + py + 2
			// 显式分支规避 -o:speed 下 [4]u8 常量三元赋值偶发 alpha=0 导致光标不可见
			caret_col := COL_CARET_SECONDARY
			if idx == 0 {
				caret_col = COL_CARET_PRIMARY
			}
			if !state.editor_focused do caret_col.a = 110
			fill_rect(renderer, Rect{x = cx, y = cy, w = 2.0, h = LINE_HEIGHT - 4}, caret_col)
		}
	}

	// 垂直滚动条指示器
	total_h := f32(len(bounds)) * LINE_HEIGHT + CODE_PAD_Y * 2
	if total_h > code_rect.h {
		thumb_h := max(f32(28), code_rect.h * (code_rect.h / total_h))
		ratio := ui.scroll_y / max(f32(1), total_h - code_rect.h)
		thumb_y := code_rect.y + ratio * (code_rect.h - thumb_h)
		fill_rect(renderer, Rect{x = code_rect.x + code_rect.w - 6, y = thumb_y, w = 4, h = thumb_h}, Color{110, 116, 128, 120})
	}
	clear_clip_rect(renderer)

	// 5. 绘制左侧行号栏（Gutter）
	gutter_rect := Rect{x = editor_rect.x, y = editor_rect.y, w = GUTTER_WIDTH, h = editor_rect.h}
	set_clip_rect(renderer, gutter_rect)
	fill_rect(renderer, gutter_rect, COL_BG_ROOT)
	draw_line(renderer, gutter_rect.x + gutter_rect.w - 1, gutter_rect.y, gutter_rect.x + gutter_rect.w - 1, gutter_rect.y + gutter_rect.h, COL_BORDER)
	for line_idx := first_vis; line_idx <= last_vis; line_idx += 1 {
		ly := code_origin_y + f32(line_idx) * LINE_HEIGHT
		if line_idx == primary_line {
			fill_rect(renderer, Rect{x = gutter_rect.x, y = ly, w = gutter_rect.w - 1, h = LINE_HEIGHT}, COL_ACTIVE_LINE)
		}
		num_str := fmt.aprintf("%d", line_idx + 1, allocator = context.temp_allocator)
		num_w := measure_text_width(atlas, num_str, .Small)
		col := COL_GUTTER_TEXT
		if line_idx == primary_line {
			col = COL_GUTTER_ACTIVE
		}
		draw_text(atlas, num_str, gutter_rect.x + GUTTER_WIDTH - 12 - num_w, ly + 2, .Small, col)
	}
	clear_clip_rect(renderer)
}

// 处理编辑器画布内的鼠标左键按下（支持单点定位、双击选词、Shift 扩选与 Alt+点击增删多光标）
handle_editor_mouse_down :: proc(
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	state: ^engine.EditorState,
	lang: ^engine.LanguageSemantics,
	editor_rect: Rect,
	mx, my: f32,
	mods: engine.ModifierSet,
	now_ticks: u64,
) {
	if state.active_overlay == .Outline {
		engine.close_overlay(state)
	}
	state.editor_focused = true
	ui.blink_start_ticks = now_ticks
	clicked_off := xy_to_offset(atlas, ui, editor_rect, state.text, mx, my)

	// Alt/Option + 点击：增删多光标
	if .Alt in mods {
		norm := engine.normalize_selections(state.selections, state.text, context.temp_allocator)
		existing_idx := -1
		for sel, i in norm {
			if sel.active == clicked_off && sel.anchor == clicked_off {
				existing_idx = i
				break
			}
		}
		if existing_idx >= 0 && len(norm) > 1 {
			next := make([]engine.SelectionRange, len(norm) - 1)
			k := 0
			for sel, i in norm {
				if i == existing_idx do continue
				next[k] = sel
				k += 1
			}
			engine.apply_selection_change(state, next, lang, "移除光标", false)
		} else {
			next := make([]engine.SelectionRange, len(norm) + 1)
			copy(next, norm)
			next[len(norm)] = engine.collapsed(clicked_off)
			engine.apply_selection_change(state, engine.normalize_selections(next, state.text), lang, "添加光标", false)
			delete(next)
		}
		return
	}

	// Shift + 点击：从主锚点延展选区
	if .Shift in mods {
		primary := state.selections[0]
		next := make([]engine.SelectionRange, 1)
		next[0] = engine.SelectionRange{anchor = primary.anchor, active = clicked_off}
		engine.apply_selection_change(state, next, lang, "扩展选区", true)
		return
	}

	// 双击：快速选中当前单词
	if now_ticks - ui.last_click_ticks <= 350 && abs(clicked_off - ui.last_click_offset) <= 2 {
		if wr, ok := engine.word_range_at(clicked_off, state.text); ok {
			next := make([]engine.SelectionRange, 1)
			next[0] = engine.SelectionRange{anchor = wr.start, active = wr.end}
			engine.apply_selection_change(state, next, lang, "双击选中单词", false)
			ui.last_click_ticks = 0
			return
		}
	}

	ui.last_click_ticks = now_ticks
	ui.last_click_offset = clicked_off
	ui.dragging = true
	ui.drag_anchor = clicked_off

	next := make([]engine.SelectionRange, 1)
	next[0] = engine.collapsed(clicked_off)
	engine.apply_selection_change(state, next, lang, "定位光标", false)
}
