// src/main.odin
// 应用程序主入口：初始化 SDL3 HiDPI 窗口、Tree-sitter 语言注册表、字体图集与主事件循环

package main

import "engine"
import "lang"
import "ui"
import "core:c"
import "core:fmt"
import "core:strings"
import sdl3 "vendor:sdl3"

// 从窗口逻辑尺寸获取当前有效逻辑宽高
get_logical_window_size :: proc(window: ^sdl3.Window) -> (f32, f32) {
	w, h: c.int
	sdl3.GetWindowSize(window, &w, &h)
	return f32(max(w, 640)), f32(max(h, 420))
}

// 删除 UTF-8 字符串最后一个完整字符（用于浮层单行输入框退格）
pop_last_utf8_char :: proc(s: ^string) {
	if len(s^) == 0 do return
	prev := engine.step_utf8_left(s^, len(s^))
	next := strings.clone(s^[:prev])
	delete(s^)
	s^ = next
}

// 向堆分配字符串末尾追加片段
append_owned_string :: proc(s: ^string, extra: string) {
	if len(extra) == 0 do return
	next := strings.concatenate({s^, extra})
	delete(s^)
	s^ = next
}

// 获取当前选中文本（若多光标或单光标均未选中，则返回光标所在行文本）
collect_copy_text :: proc(state: ^engine.EditorState, allocator := context.temp_allocator) -> string {
	norm := engine.normalize_selections(state.selections, state.text, context.temp_allocator)
	parts := make([dynamic]string, context.temp_allocator)
	has_any_sel := false
	for sel in norm {
		if sel.anchor != sel.active {
			has_any_sel = true
			r := engine.to_ordered_range(sel, state.text)
			append(&parts, state.text[r.start:r.end])
		}
	}
	if has_any_sel {
		return strings.join(parts[:], "\n", allocator)
	}
	// 无选区时复制主光标整行
	bounds := engine.compute_line_bounds(state.text, context.temp_allocator)
	line, _ := engine.line_and_column(norm[0].active, state.text)
	b := bounds[line]
	return strings.concatenate({state.text[b.start:b.end], "\n"}, allocator)
}

// 处理顶部、浮层与右侧 Keymap 面板的热区点击动作
handle_panel_action :: proc(
	hb: ui.HitBox,
	ui_state: ^ui.EditorUIState,
	state: ^engine.EditorState,
	lang_reg: ^lang.LanguageRegistry,
	atlas: ^ui.FontAtlas,
	keymap_path: string,
	win_w, win_h: f32,
) {
	cur_lang := &lang_reg.languages[state.language_index]

	switch hb.action {
	case .None:
		return

	case .SelectLanguage:
		if hb.arg_i >= 0 && hb.arg_i < len(lang_reg.languages) {
			ui_state.recording_active = false
			new_lang := &lang_reg.languages[hb.arg_i]
			engine.switch_language(state, hb.arg_i, new_lang)
			ui_state.scroll_x = 0
			ui_state.scroll_y = 0
		}

	case .RunQuickCommand:
		ui_state.recording_active = false
		engine.execute_command(state, hb.cmd_id, false, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .Undo:
		engine.undo_edit(state, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .Redo:
		engine.redo_edit(state, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .CycleSelModifier:
		if !state.has_selection_modifier {
			state.has_selection_modifier = true
			state.selection_modifier = .Shift
		} else {
			switch state.selection_modifier {
			case .Shift: state.selection_modifier = .Alt
			case .Alt:   state.selection_modifier = .Ctrl
			case .Ctrl:  state.selection_modifier = .Meta
			case .Meta:  state.has_selection_modifier = false
			}
		}
		_ = engine.save_keymap_to_file(keymap_path, state.bindings, state.has_selection_modifier, state.selection_modifier)
		state.last_triggered_command = "切换跳转选中修饰键"

	case .ResetAllBindings:
		ui_state.recording_active = false
		state.bindings = engine.create_default_bindings()
		state.has_selection_modifier = true
		state.selection_modifier = .Shift
		_ = engine.save_keymap_to_file(keymap_path, state.bindings, state.has_selection_modifier, state.selection_modifier)
		state.last_triggered_command = "恢复全部默认快捷键"

	case .TriggerCommandRow:
		ui_state.recording_active = false
		if hb.cmd_id != .OpenFind && hb.cmd_id != .OpenReplace && hb.cmd_id != .GotoLine && hb.cmd_id != .ShowOutline {
			state.editor_focused = true
		}
		engine.execute_command(state, hb.cmd_id, false, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .RecordCommandBinding:
		if ui_state.recording_active && ui_state.recording_cmd == hb.cmd_id {
			ui_state.recording_active = false
		} else {
			ui_state.recording_active = true
			ui_state.recording_cmd = hb.cmd_id
			state.last_triggered_command = fmt.aprintf("录制「%s」快捷键...", engine.COMMAND_SPECS[hb.cmd_id].title, allocator = context.temp_allocator)
		}

	case .ResetSingleBinding:
		ui_state.recording_active = false
		state.bindings[hb.cmd_id] = engine.COMMAND_SPECS[hb.cmd_id].default_binding
		_ = engine.save_keymap_to_file(keymap_path, state.bindings, state.has_selection_modifier, state.selection_modifier)
		state.last_triggered_command = fmt.aprintf("重置「%s」", engine.COMMAND_SPECS[hb.cmd_id].title, allocator = context.temp_allocator)

	case .FocusFindInput:
		ui_state.find_focus_field = .Find
		state.editor_focused = false

	case .FocusReplaceInput:
		ui_state.find_focus_field = .Replace
		state.editor_focused = false

	case .FindPrev:
		engine.step_find_match(state, -1, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .FindNext:
		engine.step_find_match(state, 1, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .ReplaceOne:
		engine.replace_current_match(state, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .ReplaceAll:
		engine.replace_all_matches(state, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .CloseOverlay:
		engine.close_overlay(state)

	case .ConfirmGotoLine:
		engine.confirm_goto_line(state, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)

	case .SelectOutlineItem:
		engine.select_outline_item(state, hb.arg_i, cur_lang)
		ui.ensure_primary_caret_visible(atlas, ui_state, win_w, win_h, state)
	}
}

main :: proc() {
	if !sdl3.Init({.VIDEO}) {
		fmt.eprintln("SDL3 初始化失败:", sdl3.GetError())
		return
	}
	defer sdl3.Quit()

	window: ^sdl3.Window
	renderer: ^sdl3.Renderer
	if !sdl3.CreateWindowAndRenderer(
		"Odin + SDL3 + Tree-sitter IDEA Style Editor",
		1320,
		840,
		{.RESIZABLE, .HIGH_PIXEL_DENSITY},
		&window,
		&renderer,
	) {
		fmt.eprintln("创建 SDL3 窗口失败:", sdl3.GetError())
		return
	}
	defer sdl3.DestroyRenderer(renderer)
	defer sdl3.DestroyWindow(window)

	sdl3.SetWindowMinimumSize(window, 920, 560)
	sdl3.SetRenderVSync(renderer, 1)
	sdl3.SetRenderDrawBlendMode(renderer, {.BLEND})

	// 配置 HiDPI 缩放倍数使 Retina 显示清晰锐利
	dpi_scale := sdl3.GetWindowDisplayScale(window)
	if dpi_scale <= 0 do dpi_scale = 1.0
	sdl3.SetRenderScale(renderer, dpi_scale, dpi_scale)

	// 初始化字体纹理图集与 Tree-sitter 多语言注册表
	atlas := ui.create_font_atlas(renderer, dpi_scale)
	defer ui.destroy_font_atlas(&atlas)

	lang_reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&lang_reg)
	defer lang.destroy_language_registry(&lang_reg)

	state := engine.create_editor_state(lang_reg.languages[0].sample_code, &lang_reg.languages[0])
	defer engine.destroy_editor_state(&state)

	// 从仓库根目录下的 keymap.json 加载持久化键位；若尚不存在则生成默认配置
	keymap_path := engine.resolve_keymap_path()
	defer delete(keymap_path)
	if loaded_bindings, has_mod, sel_mod, ok := engine.load_keymap_from_file(keymap_path); ok {
		state.bindings = loaded_bindings
		state.has_selection_modifier = has_mod
		state.selection_modifier = sel_mod
	} else {
		_ = engine.save_keymap_to_file(keymap_path, state.bindings, state.has_selection_modifier, state.selection_modifier)
	}

	ui_state := ui.EditorUIState{
		blink_start_ticks = sdl3.GetTicks(),
	}
	hit_reg := ui.PanelHitRegistry{}
	defer delete(hit_reg.boxes)

	_ = sdl3.StartTextInput(window)
	defer _ = sdl3.StopTextInput(window)

	running := true
	skip_next_text_input := false

	for running {
		win_w, win_h := get_logical_window_size(window)
		cur_lang := &lang_reg.languages[state.language_index]
		editor_rect := ui.get_editor_area_rect(win_w, win_h)
		now_ticks := sdl3.GetTicks()

		// 阻塞等待最多 50ms（无事件时大幅降低 CPU 占用，有输入时立即唤醒并排空队列）
		ev: sdl3.Event
		has_ev := sdl3.WaitEventTimeout(&ev, 50)
		for ; has_ev; has_ev = sdl3.PollEvent(&ev) {
			#partial switch ev.type {
			case .QUIT, .WINDOW_CLOSE_REQUESTED:
				running = false

			case .WINDOW_DISPLAY_SCALE_CHANGED:
				new_scale := sdl3.GetWindowDisplayScale(window)
				if new_scale > 0 && abs(new_scale - dpi_scale) > 0.05 {
					dpi_scale = new_scale
					sdl3.SetRenderScale(renderer, dpi_scale, dpi_scale)
					ui.destroy_font_atlas(&atlas)
					atlas = ui.create_font_atlas(renderer, dpi_scale)
				}

			case .MOUSE_MOTION:
				ui_state.mouse_x = ev.motion.x
				ui_state.mouse_y = ev.motion.y
				if ui_state.dragging && state.editor_focused {
					cur_off := ui.xy_to_offset(&atlas, &ui_state, editor_rect, state.text, ev.motion.x, ev.motion.y)
					next := make([]engine.SelectionRange, 1)
					next[0] = engine.SelectionRange{anchor = ui_state.drag_anchor, active = cur_off}
					engine.apply_selection_change(&state, next, cur_lang, "拖选文本", true)
					ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
				}

			case .MOUSE_BUTTON_DOWN:
				if ev.button.button == 1 {
					mx, my := ev.button.x, ev.button.y
					ui_state.mouse_x = mx
					ui_state.mouse_y = my
					ui_state.mouse_down = true

					// 优先匹配浮层、工具栏与右侧 Keymap 面板热区
					if hb, hit := ui.hit_test_panels(&hit_reg, mx, my); hit {
						handle_panel_action(hb, &ui_state, &state, &lang_reg, &atlas, keymap_path, win_w, win_h)
					} else if ui.point_in_rect(mx, my, editor_rect) {
						ui_state.recording_active = false
						mods := ui.sdl_keymod_to_modifiers(sdl3.GetModState())
						ui.handle_editor_mouse_down(&atlas, &ui_state, &state, cur_lang, editor_rect, mx, my, mods, now_ticks)
						ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
					}
				}

			case .MOUSE_BUTTON_UP:
				if ev.button.button == 1 {
					ui_state.dragging = false
					ui_state.mouse_down = false
				}

			case .MOUSE_WHEEL:
				wx := ev.wheel.x
				wy := ev.wheel.y
				if ev.wheel.direction == .FLIPPED {
					wx = -wx
					wy = -wy
				}
				if ui_state.mouse_x >= win_w - ui.SIDEBAR_WIDTH {
					ui_state.sidebar_scroll_y = max(0, ui_state.sidebar_scroll_y - wy * 32)
				} else if state.active_overlay == .Outline {
					ui_state.outline_scroll_y = max(0, ui_state.outline_scroll_y - wy * 26)
				} else {
					bounds := engine.compute_line_bounds(state.text, context.temp_allocator)
					max_sy := max(f32(0), f32(len(bounds)) * ui.LINE_HEIGHT + ui.CODE_PAD_Y * 2 - editor_rect.h)
					ui_state.scroll_y = clamp(ui_state.scroll_y - wy * 34, 0, max_sy)
					mods := ui.sdl_keymod_to_modifiers(sdl3.GetModState())
					h_delta := (.Shift in mods) ? wy * 34 : -wx * 34
					ui_state.scroll_x = max(0, ui_state.scroll_x + h_delta)
				}

			case .TEXT_EDITING:
				if len(ui_state.ime_preedit) > 0 do delete(ui_state.ime_preedit)
				if ev.edit.text != nil {
					ui_state.ime_preedit = strings.clone(string(ev.edit.text))
				} else {
					ui_state.ime_preedit = ""
				}

			case .TEXT_INPUT:
				if skip_next_text_input {
					skip_next_text_input = false
					continue
				}
				// 录制快捷键期间屏蔽文本插入
				if ui_state.recording_active do continue
				mods := ui.sdl_keymod_to_modifiers(sdl3.GetModState())
				if (.Meta in mods) || (.Ctrl in mods) || (.Alt in mods) do continue

				if len(ui_state.ime_preedit) > 0 {
					delete(ui_state.ime_preedit)
					ui_state.ime_preedit = ""
				}
				if ev.text.text == nil do continue
				txt := string(ev.text.text)
				if len(txt) == 0 do continue

				if state.active_overlay == .Find || state.active_overlay == .Replace {
					if ui_state.find_focus_field == .Replace && state.active_overlay == .Replace {
						append_owned_string(&state.replace_query, txt)
					} else {
						append_owned_string(&state.find_query, txt)
						state.active_find_index = 0
					}
				} else if state.active_overlay == .GotoLine {
					// 跳行输入框仅接纳数字字符
					for r in txt {
						if r >= '0' && r <= '9' {
							buf: [1]u8 = {u8(r)}
							append_owned_string(&state.goto_line_input, string(buf[:]))
						}
					}
				} else if state.editor_focused && state.active_overlay != .Outline {
					engine.insert_text_at_carets(&state, txt, cur_lang)
					ui_state.blink_start_ticks = now_ticks
					ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
				}

			case .KEY_DOWN:
				skip_next_text_input = false
				sc := ev.key.scancode
				mods := ui.sdl_keymod_to_modifiers(ev.key.mod)
				phys_key := ui.sdl_scancode_to_physical_key(sc)

				// 1. 若正在录制单个快捷键，则捕获当前物理按键并检测冲突
				if ui_state.recording_active {
					if ui.is_modifier_scancode(sc) || phys_key == .None do continue
					if phys_key == .Escape && mods == {} {
						ui_state.recording_active = false
						state.last_triggered_command = "取消快捷键录制"
						skip_next_text_input = true
						continue
					}
					state.bindings[ui_state.recording_cmd] = engine.KeyBinding{key = phys_key, modifiers = mods}
					ui_state.recording_active = false
					_ = engine.save_keymap_to_file(keymap_path, state.bindings, state.has_selection_modifier, state.selection_modifier)
					conflict := engine.format_conflict_summary(state.bindings, ui_state.recording_cmd, cur_lang, context.temp_allocator)
					if len(conflict) > 0 {
						state.last_triggered_command = conflict
					} else {
						state.last_triggered_command = fmt.aprintf("已绑定「%s」", engine.COMMAND_SPECS[ui_state.recording_cmd].title, allocator = context.temp_allocator)
					}
					skip_next_text_input = true
					continue
				}

				// 2. 正在输入法组合态时放行按键给系统输入法引擎
				is_composing := len(ui_state.ime_preedit) > 0
				if is_composing do continue

				// 3. 浮层开启时的专用键盘交互（Find / Replace / GotoLine / Outline）
				if state.active_overlay == .Find || state.active_overlay == .Replace {
					if phys_key == .Escape && mods == {} {
						engine.close_overlay(&state)
						skip_next_text_input = true
						continue
					}
					if phys_key == .Backspace && mods == {} {
						if ui_state.find_focus_field == .Replace && state.active_overlay == .Replace {
							pop_last_utf8_char(&state.replace_query)
						} else {
							pop_last_utf8_char(&state.find_query)
							state.active_find_index = 0
						}
						continue
					}
					if phys_key == .Tab && state.active_overlay == .Replace {
						ui_state.find_focus_field = (ui_state.find_focus_field == .Find) ? .Replace : .Find
						continue
					}
					if phys_key == .Return {
						dir := (.Shift in mods) ? -1 : 1
						engine.step_find_match(&state, dir, cur_lang)
						ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
						continue
					}
					if mods == {.Meta} && phys_key == .V {
						if sdl3.HasClipboardText() {
							clip := sdl3.GetClipboardText()
							if clip != nil {
								cstr := string(cstring(clip))
								if ui_state.find_focus_field == .Replace && state.active_overlay == .Replace {
									append_owned_string(&state.replace_query, cstr)
								} else {
									append_owned_string(&state.find_query, cstr)
									state.active_find_index = 0
								}
								sdl3.free(clip)
							}
						}
						skip_next_text_input = true
						continue
					}
				} else if state.active_overlay == .GotoLine {
					if phys_key == .Escape && mods == {} {
						engine.close_overlay(&state)
						skip_next_text_input = true
						continue
					}
					if phys_key == .Backspace && mods == {} {
						pop_last_utf8_char(&state.goto_line_input)
						continue
					}
					if phys_key == .Return && mods == {} {
						engine.confirm_goto_line(&state, cur_lang)
						ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
						continue
					}
				} else if state.active_overlay == .Outline {
					if phys_key == .Up && mods == {} && len(state.outline.items) > 0 {
						cur := state.outline.active_index
						state.outline.active_index = cur <= 0 ? len(state.outline.items) - 1 : cur - 1
						continue
					}
					if phys_key == .Down && mods == {} && len(state.outline.items) > 0 {
						cur := state.outline.active_index
						state.outline.active_index = (cur + 1) % len(state.outline.items)
						continue
					}
					if phys_key == .Return && mods == {} && state.outline.active_index >= 0 {
						engine.select_outline_item(&state, state.outline.active_index, cur_lang)
						ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
						continue
					}
				}

				// 4. 剪贴板快捷键（Cmd+C / Cmd+X / Cmd+V）
				if mods == {.Meta} && state.editor_focused && state.active_overlay != .Outline {
					if phys_key == .C {
						txt := collect_copy_text(&state)
						cstr := strings.clone_to_cstring(txt, context.temp_allocator)
						sdl3.SetClipboardText(cstr)
						state.last_triggered_command = "复制"
						skip_next_text_input = true
						continue
					}
					if phys_key == .X {
						txt := collect_copy_text(&state)
						cstr := strings.clone_to_cstring(txt, context.temp_allocator)
						sdl3.SetClipboardText(cstr)
						has_sel := false
						for s in state.selections {
							if s.anchor != s.active {
								has_sel = true
								break
							}
						}
						if has_sel {
							engine.insert_text_at_carets(&state, "", cur_lang, "剪切")
						} else {
							engine.execute_command(&state, .DeleteLine, false, cur_lang)
							state.last_triggered_command = "剪切整行"
						}
						ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
						skip_next_text_input = true
						continue
					}
					if phys_key == .V {
						if sdl3.HasClipboardText() {
							clip := sdl3.GetClipboardText()
							if clip != nil {
								pasted := string(cstring(clip))
								engine.insert_text_at_carets(&state, pasted, cur_lang, "粘贴")
								sdl3.free(clip)
								ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
							}
						}
						skip_next_text_input = true
						continue
					}
				}

				// 5. 分发给 33 条核心快捷键状态机
				if phys_key != .None {
					input := engine.KeyEventInput{
						key          = phys_key,
						modifiers    = mods,
						is_composing = is_composing,
					}
					if engine.dispatch_key_event(&state, input, cur_lang) {
						ui_state.blink_start_ticks = now_ticks
						ui.ensure_primary_caret_visible(&atlas, &ui_state, win_w, win_h, &state)
						// 若切到了查找/替换条，则自动聚焦查找框
						if state.active_overlay == .Find {
							ui_state.find_focus_field = .Find
						}
						if mods != {} || phys_key == .Return || phys_key == .Tab {
							skip_next_text_input = true
						}
					}
				}
			}
		}

		// 同步输入法候选框位置到主光标
		ui.sync_ime_text_input_area(window, &atlas, &ui_state, win_w, win_h, &state)

		// 重置热区并逐层绘制界面
		ui.reset_hit_boxes(&hit_reg)
		sdl3.SetRenderDrawColor(renderer, ui.COL_BG_ROOT.r, ui.COL_BG_ROOT.g, ui.COL_BG_ROOT.b, 255)
		sdl3.RenderClear(renderer)

		ui.render_editor_view(renderer, &atlas, &ui_state, &state, cur_lang, win_w, win_h, now_ticks)
		ui.render_toolbar(renderer, &atlas, &ui_state, &hit_reg, &state, &lang_reg, win_w)
		ui.render_keymap_sidebar(renderer, &atlas, &ui_state, &hit_reg, &state, cur_lang, win_w, win_h)
		ui.render_find_replace_bar(renderer, &atlas, &ui_state, &hit_reg, &state, editor_rect)
		ui.render_goto_line_bar(renderer, &atlas, &ui_state, &hit_reg, &state, editor_rect)
		ui.render_outline_popover(renderer, &atlas, &ui_state, &hit_reg, &state, editor_rect)
		ui.render_status_bar(renderer, &atlas, &state, cur_lang, win_w, win_h)

		sdl3.RenderPresent(renderer)
		free_all(context.temp_allocator)
	}
}
