// src/ui/panels.odin
// 顶部工具栏、状态栏、查找替换条、跳转行条、大纲弹窗与右侧实时快捷键设置面板

package ui

import "../engine"
import "../lang"
import "core:fmt"
import sdl3 "vendor:sdl3"

// 界面可点击交互动作类型
HitActionKind :: enum {
	None,
	SelectLanguage,       // 切换编程语言
	RunQuickCommand,      // 执行顶部快捷按钮命令
	Undo,                 // 撤销
	Redo,                 // 重做
	CycleSelModifier,     // 轮换跳转选中控制符
	ResetAllBindings,     // 恢复全部默认键位
	TriggerCommandRow,    // 点击侧栏命令标题直接执行命令
	RecordCommandBinding, // 点击按键徽章进入单个快捷键录制
	ResetSingleBinding,   // 重置单个命令到默认快捷键
	FocusFindInput,       // 聚焦查找输入框
	FocusReplaceInput,    // 聚焦替换输入框
	FindPrev,             // 上一个查找结果
	FindNext,             // 下一个查找结果
	ReplaceOne,           // 替换当前项
	ReplaceAll,           // 全部替换
	CloseOverlay,         // 关闭当前浮层
	ConfirmGotoLine,      // 确认跳转到指定行
	SelectOutlineItem,    // 点击大纲条目跳转
}

// 交互热区记录（渲染时同步注册，保证展示与点击坐标零偏差）
HitBox :: struct {
	rect:   Rect,             // 逻辑坐标矩形
	action: HitActionKind,    // 触发动作类别
	arg_i:  int,              // 附加整数参数（如语言索引、命令序号、大纲索引）
	cmd_id: engine.CommandId, // 关联命令 ID
}

// 面板渲染与热区注册管理器
PanelHitRegistry :: struct {
	boxes: [dynamic]HitBox, // 当帧有效可点击区域列表
}

reset_hit_boxes :: proc(reg: ^PanelHitRegistry) {
	clear(&reg.boxes)
}

push_hit_box :: proc(reg: ^PanelHitRegistry, rect: Rect, action: HitActionKind, arg_i := 0, cmd_id := engine.CommandId.CollapseToSingleCursor) {
	append(&reg.boxes, HitBox{
		rect   = rect,
		action = action,
		arg_i  = arg_i,
		cmd_id = cmd_id,
	})
}

// 从后往前命中检测（保证上层浮层优先于底层元素捕获鼠标点击）
hit_test_panels :: proc(reg: ^PanelHitRegistry, mx, my: f32) -> (HitBox, bool) {
	for i := len(reg.boxes) - 1; i >= 0; i -= 1 {
		hb := reg.boxes[i]
		if point_in_rect(mx, my, hb.rect) {
			return hb, true
		}
	}
	return {}, false
}

// 绘制带圆角风格边框的胶囊按钮
draw_pill_button :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	reg: ^PanelHitRegistry,
	x, y, h: f32,
	label: string,
	active: bool,
	disabled: bool,
	hovered: bool,
	action: HitActionKind,
	arg_i := 0,
	cmd_id := engine.CommandId.CollapseToSingleCursor,
) -> f32 {
	tw := measure_text_width(atlas, label, .Small)
	w := tw + 18
	rect := Rect{x = x, y = y, w = w, h = h}

	bg := COL_BADGE_BG
	border := COL_BORDER
	fg := COL_TEXT_PRIMARY
	if active {
		bg = COL_ACCENT_BLUE_BG
		border = COL_ACCENT_BLUE
	} else if disabled {
		bg = Color{36, 38, 42, 255}
		border = Color{50, 52, 58, 255}
		fg = COL_TEXT_DIM
	} else if hovered {
		bg = COL_HOVER_ROW
	}

	fill_rect(renderer, rect, bg)
	stroke_rect(renderer, rect, border)
	draw_text(atlas, label, x + 9, y + (h - 16) * 0.5, .Small, fg)

	if !disabled {
		push_hit_box(reg, rect, action, arg_i, cmd_id)
	}
	return x + w + 6
}

// 渲染顶部工具栏（语言切换标签 + 常用快捷操作按钮）
render_toolbar :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	reg: ^PanelHitRegistry,
	state: ^engine.EditorState,
	lang_reg: ^lang.LanguageRegistry,
	win_w: f32,
) {
	bar := Rect{x = 0, y = 0, w = win_w, h = TOOLBAR_HEIGHT}
	fill_rect(renderer, bar, COL_BG_PANEL)
	draw_line(renderer, 0, TOOLBAR_HEIGHT - 1, win_w, TOOLBAR_HEIGHT - 1, COL_BORDER)

	cur_lang := &lang_reg.languages[state.language_index]
	cx := f32(12)
	by := f32(8)
	bh := f32(26)

	// 左侧语言切换胶囊
	for i := 0; i < len(lang_reg.languages); i += 1 {
		l := &lang_reg.languages[i]
		rect_est_w := measure_text_width(atlas, l.label, .Small) + 18
		hovered := point_in_rect(ui.mouse_x, ui.mouse_y, Rect{x = cx, y = by, w = rect_est_w, h = bh})
		cx = draw_pill_button(renderer, atlas, reg, cx, by, bh, l.label, i == state.language_index, false, hovered, .SelectLanguage, i)
	}

	// 分隔竖线
	draw_line(renderer, cx + 4, 10, cx + 4, TOOLBAR_HEIGHT - 10, COL_BORDER)
	cx += 14

	// 右侧常用功能按钮（根据语言能力自动裁剪禁用）
	QuickBtn :: struct {
		label:  string,
		action: HitActionKind,
		cmd:    engine.CommandId,
	}
	btns := [?]QuickBtn{
		{label = "查找", action = .RunQuickCommand, cmd = .OpenFind},
		{label = "替换", action = .RunQuickCommand, cmd = .OpenReplace},
		{label = "跳行", action = .RunQuickCommand, cmd = .GotoLine},
		{label = "大纲", action = .RunQuickCommand, cmd = .ShowOutline},
		{label = "格式化", action = .RunQuickCommand, cmd = .FormatCode},
		{label = "撤销", action = .Undo},
		{label = "重做", action = .Redo},
	}

	for b in btns {
		disabled := false
		active := false
		if b.action == .RunQuickCommand {
			disabled = !engine.is_command_enabled_for_language(b.cmd, cur_lang)
			if b.cmd == .OpenFind && state.active_overlay == .Find do active = true
			if b.cmd == .OpenReplace && state.active_overlay == .Replace do active = true
			if b.cmd == .GotoLine && state.active_overlay == .GotoLine do active = true
			if b.cmd == .ShowOutline && state.active_overlay == .Outline do active = true
		} else if b.action == .Undo {
			disabled = len(state.undo_stack) == 0
		} else if b.action == .Redo {
			disabled = len(state.redo_stack) == 0
		}
		bw := measure_text_width(atlas, b.label, .Small) + 18
		hovered := point_in_rect(ui.mouse_x, ui.mouse_y, Rect{x = cx, y = by, w = bw, h = bh})
		cx = draw_pill_button(renderer, atlas, reg, cx, by, bh, b.label, active, disabled, hovered, b.action, 0, b.cmd)
	}
}

// 渲染底部状态栏（光标行列、多光标数量、选区字数、栈深度与最近动作）
render_status_bar :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	state: ^engine.EditorState,
	cur_lang: ^engine.LanguageSemantics,
	win_w, win_h: f32,
) {
	y := win_h - STATUS_HEIGHT
	bar := Rect{x = 0, y = y, w = win_w, h = STATUS_HEIGHT}
	fill_rect(renderer, bar, COL_BG_PANEL)
	draw_line(renderer, 0, y, win_w, y, COL_BORDER)

	norm := engine.normalize_selections(state.selections, state.text, context.temp_allocator)
	primary := norm[0]
	line, col := engine.line_and_column(primary.active, state.text)
	pr := engine.to_ordered_range(primary, state.text)

	left_msg := fmt.aprintf(
		"行 %d, 列 %d   |   %d 个光标   |   选区 %d 字节   |   %s",
		line + 1, col + 1, len(norm), pr.end - pr.start, cur_lang.label,
		allocator = context.temp_allocator,
	)
	draw_text(atlas, left_msg, 12, y + 4, .Small, COL_TEXT_MUTED)

	right_msg := fmt.aprintf(
		"动作: %s   |   AST栈:%d  括号栈:%d  匹配栈:%d",
		state.last_triggered_command,
		len(state.selection_history),
		len(state.bracket_history),
		len(state.occurrence_history),
		allocator = context.temp_allocator,
	)
	rw := measure_text_width(atlas, right_msg, .Small)
	draw_text(atlas, right_msg, max(f32(320), win_w - rw - 14), y + 4, .Small, COL_TEXT_PRIMARY)
}

// 渲染内嵌查找/替换浮层（Cmd+F / Cmd+R）
render_find_replace_bar :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	reg: ^PanelHitRegistry,
	state: ^engine.EditorState,
	editor_rect: Rect,
) {
	if state.active_overlay != .Find && state.active_overlay != .Replace do return
	is_replace := state.active_overlay == .Replace
	w := f32(430)
	h := is_replace ? f32(76) : f32(40)
	x := editor_rect.x + editor_rect.w - w - 16
	y := editor_rect.y + 10
	box := Rect{x = x, y = y, w = w, h = h}

	fill_rect(renderer, box, COL_BG_ELEVATED)
	stroke_rect(renderer, box, COL_BORDER_ACCENT)

	// 查找输入行
	find_input := Rect{x = x + 10, y = y + 7, w = 210, h = 26}
	fill_rect(renderer, find_input, COL_BG_INPUT)
	find_border := COL_BORDER
	if ui.find_focus_field == .Find {
		find_border = COL_BORDER_ACCENT
	}
	stroke_rect(renderer, find_input, find_border)
	set_clip_rect(renderer, find_input)
	if len(state.find_query) > 0 {
		draw_text(atlas, state.find_query, find_input.x + 6, find_input.y + 4, .Small, COL_TEXT_PRIMARY)
	} else {
		draw_text(atlas, "查找文本...", find_input.x + 6, find_input.y + 4, .Small, COL_TEXT_DIM)
	}
	clear_clip_rect(renderer)
	push_hit_box(reg, find_input, .FocusFindInput)

	// 匹配计数
	matches := engine.search_ranges(state.find_query, state.text, context.temp_allocator)
	cur_idx := (len(matches) > 0 && state.active_find_index >= 0) ? (state.active_find_index + 1) : 0
	cnt_str := fmt.aprintf("%d/%d", cur_idx, len(matches), allocator = context.temp_allocator)
	draw_text(atlas, cnt_str, find_input.x + find_input.w + 8, y + 11, .Small, COL_TEXT_MUTED)

	bx := x + 280
	bx = draw_pill_button(renderer, atlas, reg, bx, y + 7, 26, "上一个", false, len(matches) == 0, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{bx, y + 7, 54, 26}), .FindPrev)
	bx = draw_pill_button(renderer, atlas, reg, bx, y + 7, 26, "下一个", false, len(matches) == 0, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{bx, y + 7, 54, 26}), .FindNext)
	draw_pill_button(renderer, atlas, reg, x + w - 34, y + 7, 26, "×", false, false, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{x + w - 34, y + 7, 26, 26}), .CloseOverlay)

	// 替换输入行
	if is_replace {
		rep_input := Rect{x = x + 10, y = y + 41, w = 210, h = 26}
		fill_rect(renderer, rep_input, COL_BG_INPUT)
		rep_border := COL_BORDER
		if ui.find_focus_field == .Replace {
			rep_border = COL_BORDER_ACCENT
		}
		stroke_rect(renderer, rep_input, rep_border)
		set_clip_rect(renderer, rep_input)
		if len(state.replace_query) > 0 {
			draw_text(atlas, state.replace_query, rep_input.x + 6, rep_input.y + 4, .Small, COL_TEXT_PRIMARY)
		} else {
			draw_text(atlas, "替换为...", rep_input.x + 6, rep_input.y + 4, .Small, COL_TEXT_DIM)
		}
		clear_clip_rect(renderer)
		push_hit_box(reg, rep_input, .FocusReplaceInput)

		rx := x + 230
		rx = draw_pill_button(renderer, atlas, reg, rx, y + 41, 26, "替换", false, len(matches) == 0, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{rx, y + 41, 44, 26}), .ReplaceOne)
		draw_pill_button(renderer, atlas, reg, rx, y + 41, 26, "全部替换", false, len(matches) == 0, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{rx, y + 41, 70, 26}), .ReplaceAll)
	}
}

// 渲染跳转指定行输入条（Cmd+G）
render_goto_line_bar :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	reg: ^PanelHitRegistry,
	state: ^engine.EditorState,
	editor_rect: Rect,
) {
	if state.active_overlay != .GotoLine do return
	w := f32(280)
	h := f32(42)
	x := editor_rect.x + (editor_rect.w - w) * 0.5
	y := editor_rect.y + 14
	box := Rect{x = x, y = y, w = w, h = h}

	fill_rect(renderer, box, COL_BG_ELEVATED)
	stroke_rect(renderer, box, COL_BORDER_ACCENT)

	draw_text(atlas, "行号:", x + 10, y + 11, .Small, COL_TEXT_MUTED)
	input_r := Rect{x = x + 52, y = y + 8, w = 116, h = 26}
	fill_rect(renderer, input_r, COL_BG_INPUT)
	stroke_rect(renderer, input_r, COL_BORDER_ACCENT)
	draw_text(atlas, state.goto_line_input, input_r.x + 6, input_r.y + 4, .Small, COL_TEXT_PRIMARY)

	bx := x + 176
	bx = draw_pill_button(renderer, atlas, reg, bx, y + 8, 26, "跳转", true, false, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{bx, y + 8, 44, 26}), .ConfirmGotoLine)
	draw_pill_button(renderer, atlas, reg, x + w - 34, y + 8, 26, "×", false, false, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{x + w - 34, y + 8, 26, 26}), .CloseOverlay)
}

// 渲染文件结构大纲弹窗（Cmd+F12：无搜索框直显全部字段与符号）
render_outline_popover :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	reg: ^PanelHitRegistry,
	state: ^engine.EditorState,
	editor_rect: Rect,
) {
	if state.active_overlay != .Outline || !state.outline.open do return
	w := f32(360)
	row_h := f32(28)
	max_h := min(f32(380), editor_rect.h - 40)
	content_h := f32(len(state.outline.items)) * row_h + 38
	h := clamp(content_h, 90, max_h)
	x := editor_rect.x + (editor_rect.w - w) * 0.5
	y := editor_rect.y + 20
	box := Rect{x = x, y = y, w = w, h = h}

	fill_rect(renderer, box, COL_BG_ELEVATED)
	stroke_rect(renderer, box, COL_BORDER_ACCENT)

	// 标题栏
	draw_text(atlas, "文件结构大纲 (Outline)", x + 12, y + 8, .Small, COL_TEXT_PRIMARY)
	draw_pill_button(renderer, atlas, reg, x + w - 32, y + 4, 22, "×", false, false, false, .CloseOverlay)
	draw_line(renderer, x, y + 30, x + w, y + 30, COL_BORDER)

	list_rect := Rect{x = x + 1, y = y + 31, w = w - 2, h = h - 32}
	set_clip_rect(renderer, list_rect)

	total_list_h := f32(len(state.outline.items)) * row_h
	max_scroll := max(f32(0), total_list_h - list_rect.h)
	ui.outline_scroll_y = clamp(ui.outline_scroll_y, 0, max_scroll)

	for item, idx in state.outline.items {
		ry := list_rect.y + f32(idx) * row_h - ui.outline_scroll_y
		if ry + row_h < list_rect.y || ry > list_rect.y + list_rect.h do continue
		row_r := Rect{x = list_rect.x, y = ry, w = list_rect.w, h = row_h}
		hovered := point_in_rect(ui.mouse_x, ui.mouse_y, row_r)
		is_active := idx == state.outline.active_index

		if is_active {
			fill_rect(renderer, row_r, COL_ACCENT_BLUE_BG)
		} else if hovered {
			fill_rect(renderer, row_r, COL_HOVER_ROW)
		}

		tag, tag_col := outline_kind_badge(item.kind)
		indent := f32(item.depth) * 14.0
		badge_r := Rect{x = x + 10 + indent, y = ry + 5, w = 18, h = 18}
		fill_rect(renderer, badge_r, Color{tag_col.r, tag_col.g, tag_col.b, 42})
		stroke_rect(renderer, badge_r, tag_col)
		draw_text(atlas, tag, badge_r.x + 5, badge_r.y + 1, .Small, tag_col)

		draw_text(atlas, item.name, badge_r.x + 24, ry + 5, .Small, COL_TEXT_PRIMARY)
		ln_str := fmt.aprintf(":%d", item.line + 1, allocator = context.temp_allocator)
		ln_w := measure_text_width(atlas, ln_str, .Small)
		draw_text(atlas, ln_str, x + w - ln_w - 12, ry + 5, .Small, COL_TEXT_MUTED)

		push_hit_box(reg, row_r, .SelectOutlineItem, idx)
	}
	clear_clip_rect(renderer)
}

// 渲染右侧 Keymap 面板（33 条命令分组、能力裁剪灰显、点击执行、单个快捷键实时录制与冲突提示）
render_keymap_sidebar :: proc(
	renderer: ^sdl3.Renderer,
	atlas: ^FontAtlas,
	ui: ^EditorUIState,
	reg: ^PanelHitRegistry,
	state: ^engine.EditorState,
	cur_lang: ^engine.LanguageSemantics,
	win_w, win_h: f32,
) {
	sx := win_w - SIDEBAR_WIDTH
	sy := TOOLBAR_HEIGHT
	sh := win_h - TOOLBAR_HEIGHT - STATUS_HEIGHT
	panel := Rect{x = sx, y = sy, w = SIDEBAR_WIDTH, h = sh}

	fill_rect(renderer, panel, COL_BG_PANEL)
	draw_line(renderer, sx, sy, sx, sy + sh, COL_BORDER)

	// 顶部全局控制栏：跳转选中控制符 + 恢复默认
	hdr := Rect{x = sx + 1, y = sy, w = SIDEBAR_WIDTH - 1, h = 42}
	fill_rect(renderer, hdr, Color{38, 40, 44, 255})
	draw_line(renderer, sx, sy + 42, win_w, sy + 42, COL_BORDER)

	sel_mod_text := state.has_selection_modifier ? fmt.aprintf("跳转选中: %s", engine.modifier_label(state.selection_modifier), allocator = context.temp_allocator) : "跳转选中: 关闭"
	bx := sx + 10
	sel_w := measure_text_width(atlas, sel_mod_text, .Small) + 18
	bx = draw_pill_button(renderer, atlas, reg, bx, sy + 8, 26, sel_mod_text, state.has_selection_modifier, false, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{bx, sy + 8, sel_w, 26}), .CycleSelModifier)

	rst_label := "恢复默认"
	rst_w := measure_text_width(atlas, rst_label, .Small) + 18
	draw_pill_button(renderer, atlas, reg, win_w - rst_w - 10, sy + 8, 26, rst_label, false, false, point_in_rect(ui.mouse_x, ui.mouse_y, Rect{win_w - rst_w - 10, sy + 8, rst_w, 26}), .ResetAllBindings)

	// 命令列表滚动视口
	list_rect := Rect{x = sx + 1, y = sy + 43, w = SIDEBAR_WIDTH - 1, h = sh - 43}
	set_clip_rect(renderer, list_rect)

	// 先统计总高度以便钳位滚动偏移
	total_h := f32(12)
	for grp in engine.COMMAND_GROUP_ORDER {
		total_h += 26
		for cmd in engine.CommandId {
			if engine.COMMAND_SPECS[cmd].group == grp {
				total_h += 30
			}
		}
		total_h += 6
	}
	max_scroll := max(f32(0), total_h - list_rect.h)
	ui.sidebar_scroll_y = clamp(ui.sidebar_scroll_y, 0, max_scroll)

	cy := list_rect.y + 8 - ui.sidebar_scroll_y
	for grp in engine.COMMAND_GROUP_ORDER {
		if cy + 26 >= list_rect.y && cy <= list_rect.y + list_rect.h {
			draw_text(atlas, engine.COMMAND_GROUP_LABELS[grp], sx + 12, cy + 4, .Small, COL_ACCENT_BLUE)
		}
		cy += 26

		for cmd in engine.CommandId {
			spec := engine.COMMAND_SPECS[cmd]
			if spec.group != grp do continue

			row_h := f32(30)
			if cy + row_h >= list_rect.y && cy <= list_rect.y + list_rect.h {
				enabled := engine.is_command_enabled_for_language(cmd, cur_lang)
				is_recording := ui.recording_active && ui.recording_cmd == cmd
				conflict_msg := engine.format_conflict_summary(state.bindings, cmd, cur_lang, context.temp_allocator)
				has_conflict := len(conflict_msg) > 0
				is_custom := !engine.is_same_binding(state.bindings[cmd], spec.default_binding)

				row_r := Rect{x = sx + 6, y = cy, w = SIDEBAR_WIDTH - 14, h = row_h - 2}
				if has_conflict {
					fill_rect(renderer, row_r, COL_CONFLICT_BG)
				} else if point_in_rect(ui.mouse_x, ui.mouse_y, row_r) && enabled {
					fill_rect(renderer, row_r, COL_HOVER_ROW)
				}

				// 左侧命令名称（点击可直接在编辑器中执行该命令）
				// 显式赋值避免 Odin -o:speed 下 [4]u8 颜色三元表达式损坏 RGBA 通道
				title_col := COL_TEXT_PRIMARY
				if !enabled {
					title_col = COL_TEXT_DIM
				} else if has_conflict {
					title_col = COL_CONFLICT_TEXT
				}
				draw_text(atlas, spec.title, sx + 12, cy + 5, .Small, title_col)

				// 若处于已裁剪状态或冲突状态，展示紧凑状态提示
				if !enabled {
					dim_tag := "裁剪"
					dw := measure_text_width(atlas, dim_tag, .Small)
					draw_text(atlas, dim_tag, win_w - dw - 16, cy + 5, .Small, COL_TEXT_DIM)
				} else {
					// 右侧按键徽章（点击进入单个快捷键录制模式）
					badge_text := is_recording ? "请按键..." : engine.format_binding_label(state.bindings[cmd], context.temp_allocator)
					bw := max(f32(54), measure_text_width(atlas, badge_text, .Small) + 14)
					right_pad := is_custom ? f32(34) : f32(12)
					badge_r := Rect{x = win_w - bw - right_pad, y = cy + 3, w = bw, h = 22}

					bg := COL_BADGE_BG
					if is_recording {
						bg = COL_RECORDING_BG
					} else if has_conflict {
						bg = COL_CONFLICT_BG
					}
					bd := COL_BORDER
					if is_recording {
						bd = COL_RECORDING_BORDER
					} else if has_conflict {
						bd = COL_CONFLICT_TEXT
					} else if is_custom {
						bd = COL_ACCENT_BLUE
					}
					fill_rect(renderer, badge_r, bg)
					stroke_rect(renderer, badge_r, bd)
					tw := measure_text_width(atlas, badge_text, .Small)
					badge_fg := COL_TEXT_PRIMARY
					if is_recording {
						badge_fg = Color{255, 224, 140, 255}
					}
					draw_text(atlas, badge_text, badge_r.x + (bw - tw) * 0.5, badge_r.y + 2, .Small, badge_fg)

					// 若已被自定义修改，在右侧显示单键重置按钮 "↺"
					if is_custom {
						rst_r := Rect{x = win_w - 30, y = cy + 3, w = 20, h = 22}
						fill_rect(renderer, rst_r, COL_BADGE_BG)
						stroke_rect(renderer, rst_r, COL_BORDER)
						draw_text(atlas, "↺", rst_r.x + 5, rst_r.y + 2, .Small, COL_TEXT_MUTED)
						push_hit_box(reg, rst_r, .ResetSingleBinding, 0, cmd)
					}

					// 左侧命令标题区域点击触发命令，右侧徽章区域点击录制按键
					title_hit := Rect{x = sx + 6, y = cy, w = badge_r.x - (sx + 8), h = row_h - 2}
					push_hit_box(reg, title_hit, .TriggerCommandRow, 0, cmd)
					push_hit_box(reg, badge_r, .RecordCommandBinding, 0, cmd)
				}
			}
			cy += row_h
		}
		cy += 6
	}
	clear_clip_rect(renderer)
}
