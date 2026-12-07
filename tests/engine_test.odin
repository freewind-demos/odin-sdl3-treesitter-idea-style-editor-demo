// tests/engine_test.odin
// 核心引擎与 Tree-sitter 语言插件集成测试：验证 33 条命令语义、可逆栈、多语言 AST 与能力裁剪

package tests

import "../src/engine"
import "../src/lang"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(test)
test_smart_home_and_word_navigation :: proc(t: ^testing.T) {
	text := "  const helloWorld = 42"
	sels := []engine.SelectionRange{engine.collapsed(10)}

	// 第一次 Cmd+Left 跳到首个非空白字符（偏移 2）
	s1 := engine.move_to_line_start(text, sels, false)
	defer delete(s1)
	testing.expect_value(t, s1[0].active, 2)

	// 再按一次 Cmd+Left 在偏移 2 与第 0 列之间往返
	s2 := engine.move_to_line_start(text, s1, false)
	defer delete(s2)
	testing.expect_value(t, s2[0].active, 0)

	// Shift+Cmd+Right 向行尾扩展选区
	s3 := engine.move_to_line_end(text, s1, true)
	defer delete(s3)
	testing.expect_value(t, s3[0].anchor, 2)
	testing.expect_value(t, s3[0].active, len(text))

	// Alt+Right / Alt+Left 词边界跳转
	w1 := engine.move_word_right(text, s1, false)
	defer delete(w1)
	testing.expect_value(t, w1[0].active, 7) // "  const" 末尾
}

@(test)
test_line_editing_commands :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	ts_lang := &reg.languages[0]

	state := engine.create_editor_state("  alpha()\n  beta()\n  gamma()", ts_lang)
	defer engine.destroy_editor_state(&state)

	// 复制第一行到下方 (Cmd+D)
	engine.execute_command(&state, .DuplicateLine, false, ts_lang)
	testing.expect_value(t, state.text, "  alpha()\n  alpha()\n  beta()\n  gamma()")

	// 撤销回到原状 (Cmd+Z)
	ok := engine.undo_edit(&state, ts_lang)
	testing.expect(t, ok, "撤销应成功")
	testing.expect_value(t, state.text, "  alpha()\n  beta()\n  gamma()")

	// 切换行注释 (Cmd+/)
	engine.execute_command(&state, .ToggleLineComment, false, ts_lang)
	testing.expect(t, strings.has_prefix(state.text, "  // alpha()"), "应添加行注释")

	// 再次切换取消注释
	engine.execute_command(&state, .ToggleLineComment, false, ts_lang)
	testing.expect_value(t, state.text, "  alpha()\n  beta()\n  gamma()")

	// 合并相邻两行 (Shift+Cmd+J)
	engine.execute_command(&state, .JoinLines, false, ts_lang)
	testing.expect_value(t, state.text, "  alpha() beta()\n  gamma()")

	// 向下移动行 (Alt+Down)
	engine.execute_command(&state, .MoveLineDown, false, ts_lang)
	testing.expect_value(t, state.text, "  gamma()\n  alpha() beta()")

	// 删除当前行 (Cmd+Y)
	engine.execute_command(&state, .DeleteLine, false, ts_lang)
	testing.expect_value(t, state.text, "  gamma()")

	// 下方插行与上方插行
	engine.execute_command(&state, .InsertLineBelow, false, ts_lang)
	testing.expect_value(t, state.text, "  gamma()\n  ")
	engine.execute_command(&state, .InsertLineAbove, false, ts_lang)
	testing.expect_value(t, state.text, "  gamma()\n  \n  ")
}

@(test)
test_split_line_and_format_code :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	ts_lang := &reg.languages[0]

	state := engine.create_editor_state("  helloWorld", ts_lang)
	defer engine.destroy_editor_state(&state)

	// 光标放在 hello|World 处按 Cmd+Enter，应折成两行但光标仍停留在第一行末尾
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(7)
	engine.execute_command(&state, .SplitLine, false, ts_lang)
	testing.expect_value(t, state.text, "  hello\n  World")
	testing.expect_value(t, state.selections[0].active, 7)

	// 测试代码格式化 (Alt+Cmd+L)
	state2 := engine.create_editor_state("function f(){\nreturn 1;\n}", ts_lang)
	defer engine.destroy_editor_state(&state2)
	engine.execute_command(&state2, .FormatCode, false, ts_lang)
	testing.expect_value(t, state2.text, "function f(){\n  return 1;\n}\n")
}

@(test)
test_reversible_column_carets_and_occurrences :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	ts_lang := &reg.languages[0]

	state := engine.create_editor_state("itemOne = 1\nitemTwo = 2\nitemThree = 3\nitemOne = 4", ts_lang)
	defer engine.destroy_editor_state(&state)

	// 向下扩列光标两次，应得到 3 个光标
	engine.execute_command(&state, .CloneCaretBelow, false, ts_lang)
	engine.execute_command(&state, .CloneCaretBelow, false, ts_lang)
	testing.expect_value(t, len(state.selections), 3)

	// 向上收回列光标一次，应可逆地回到 2 个光标而不是向第 0 行上方扩
	engine.execute_command(&state, .CloneCaretAbove, false, ts_lang)
	testing.expect_value(t, len(state.selections), 2)

	// 折叠回单光标
	engine.execute_command(&state, .CollapseToSingleCursor, false, ts_lang)
	testing.expect_value(t, len(state.selections), 1)

	// Ctrl+G 第一次选中当前单词 "itemOne"，第二次选中下一处 "itemOne"
	engine.execute_command(&state, .SelectNextOccurrence, false, ts_lang)
	testing.expect_value(t, len(state.selections), 1)
	testing.expect_value(t, state.text[state.selections[0].anchor:state.selections[0].active], "itemOne")

	engine.execute_command(&state, .SelectNextOccurrence, false, ts_lang)
	testing.expect_value(t, len(state.selections), 2)

	// Ctrl+Shift+G 回退上一个匹配项
	engine.execute_command(&state, .UnselectOccurrence, false, ts_lang)
	testing.expect_value(t, len(state.selections), 1)

	// Ctrl+Cmd+G 选中全篇全部匹配
	engine.execute_command(&state, .SelectAllOccurrences, false, ts_lang)
	testing.expect_value(t, len(state.selections), 2)
}

@(test)
test_treesitter_multilang_ast_outline_and_brackets :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)

	// 1. 验证 TypeScript AST 扩缩选区、括号栈与大纲
	ts_lang := &reg.languages[0]
	src := "function demo() {\n  // 注释里的 (假括号) 不干扰\n  const x = [1, 2]\n  return x\n}"
	state := engine.create_editor_state(src, ts_lang)
	defer engine.destroy_editor_state(&state)

	testing.expect(t, len(state.outline.items) >= 1, "Tree-sitter 应提取 TypeScript 大纲符号")
	testing.expect_value(t, state.outline.items[0].name, "demo")

	x_idx := strings.index(src, "return x") + 7
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(x_idx)

	engine.execute_command(&state, .JumpToEnclosingOpenBracket, false, ts_lang)
	brace_idx := strings.index(src, "{")
	testing.expect_value(t, state.selections[0].active, brace_idx)

	// Cmd+] 跳到配对右大括号 }
	engine.execute_command(&state, .JumpToMatchingBracket, false, ts_lang)
	close_idx := strings.last_index(src, "}")
	testing.expect_value(t, state.selections[0].active, close_idx)

	// Cmd+E 扩选与 Shift+Cmd+E 缩选可逆
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(x_idx)
	engine.execute_command(&state, .ExpandSelection, false, ts_lang)
	expanded := state.selections[0]
	testing.expect(t, expanded.active - expanded.anchor >= 1, "AST 扩选应扩大选区")
	engine.execute_command(&state, .ShrinkSelection, false, ts_lang)
	testing.expect_value(t, state.selections[0].active, x_idx)

	// 2. 验证 Python / Rust / Go Tree-sitter 大纲与高亮均正常工作
	for idx in ([3]int{1, 2, 3}) {
		l := &reg.languages[idx]
		items := l.get_outline_items(l.user_data, l.sample_code)
		spans := l.get_highlights(l.user_data, l.sample_code)
		testing.expect(t, len(items) > 0, "多语言大纲应提取出符号")
		testing.expect(t, len(spans) > 0, "多语言 highlights.scm 应产出高亮片段")
		engine.free_outline_items(items)
		delete(spans)
	}
}

@(test)
test_expand_selection_near_brace_skips_half_line :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	ts_lang := &reg.languages[0]

	src := "export class OrderRenderer {\n  private readonly badge: string\n\n  constructor(b: string) {\n    this.badge = b\n  }\n}\n"
	brace_idx := strings.index(src, "{")
	close_idx := strings.last_index(src, "}")

	// 1. 光标紧贴 `{` 后面（export class OrderRenderer {|）：第 1 步扩选应直接选中 `{}` 内部，绝不能选中半截标题行
	state := engine.create_editor_state(src, ts_lang)
	defer engine.destroy_editor_state(&state)
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(brace_idx + 1)

	engine.execute_command(&state, .ExpandSelection, false, ts_lang)
	testing.expect_value(t, state.selections[0].anchor, brace_idx + 1)
	testing.expect_value(t, state.selections[0].active, close_idx)

	// 第 2 步扩选应扩展到包含 `{` 与 `}` 的完整 class_body
	engine.execute_command(&state, .ExpandSelection, false, ts_lang)
	testing.expect_value(t, state.selections[0].anchor, brace_idx)
	testing.expect_value(t, state.selections[0].active, close_idx + 1)

	// 2. 光标紧贴 `{` 前面（export class OrderRenderer |{）：跳过孤立单字符 `{` 标点叶节点，直接选中 `{ ... }` 块
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(brace_idx)
	engine.execute_command(&state, .ExpandSelection, false, ts_lang)
	testing.expect_value(t, state.selections[0].anchor, brace_idx)
	testing.expect_value(t, state.selections[0].active, close_idx + 1)

	// 3. 光标紧贴结尾 `}` 后面（}|）：同样跳过孤立 `}` 与尾括号半行，直接选中 `{ ... }` 块
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(close_idx + 1)
	engine.execute_command(&state, .ExpandSelection, false, ts_lang)
	testing.expect_value(t, state.selections[0].anchor, brace_idx)
	testing.expect_value(t, state.selections[0].active, close_idx + 1)
}

@(test)
test_plain_text_capability_pruning :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	plain_lang := &reg.languages[4]

	state := engine.create_editor_state("hello world\n\nsecond paragraph", plain_lang)
	defer engine.destroy_editor_state(&state)

	testing.expect(t, !engine.is_command_enabled_for_language(.ToggleLineComment, plain_lang), "Plain Text 应禁用行注释")
	testing.expect(t, !engine.is_command_enabled_for_language(.ShowOutline, plain_lang), "Plain Text 应禁用大纲")
	testing.expect(t, !engine.is_command_enabled_for_language(.FormatCode, plain_lang), "Plain Text 应禁用格式化")

	consumed := engine.dispatch_key_event(&state, engine.KeyEventInput{key = .Slash, modifiers = {.Meta}}, plain_lang)
	testing.expect(t, !consumed, "Plain Text 下 Cmd+/ 不应被状态机消费")

	// Plain Text 下 Cmd+E 应退化为 词 -> 行 -> 段落 -> 全文
	engine.execute_command(&state, .ExpandSelection, false, plain_lang)
	testing.expect_value(t, state.text[state.selections[0].anchor:state.selections[0].active], "hello")
	engine.execute_command(&state, .ExpandSelection, false, plain_lang)
	testing.expect_value(t, state.text[state.selections[0].anchor:state.selections[0].active], "hello world")
}

@(test)
test_line_copy_without_selection :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)

	state := engine.create_editor_state("alpha\nbeta\ngamma", &reg.languages[0])
	defer engine.destroy_editor_state(&state)
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(8) // 落在第二行 "beta" 内部

	// 单光标无选区：复制所在整行内容并带末尾换行，文本与光标位置均不变
	clip := engine.copy_at_carets(&state, context.temp_allocator)
	testing.expect_value(t, clip, "beta\n")
	testing.expect_value(t, state.text, "alpha\nbeta\ngamma")
	testing.expect_value(t, state.selections[0].active, 8)
	// 复制只写系统剪贴板，不应压入撤销栈
	testing.expect_value(t, len(state.undo_stack), 0)

	// 完全空文档没有任何行内容，复制得到空串
	empty_sels := make([]engine.SelectionRange, 1, context.temp_allocator)
	empty_sels[0] = engine.collapsed(0)
	testing.expect_value(t, engine.extract_clipboard_text("", empty_sels, context.temp_allocator), "")

	// 多光标落在同一行只复制一次
	same_line := make([]engine.SelectionRange, 2, context.temp_allocator)
	same_line[0] = engine.collapsed(1)
	same_line[1] = engine.collapsed(3)
	testing.expect_value(t, engine.extract_clipboard_text("alpha\nbeta\ngamma", same_line, context.temp_allocator), "alpha\n")

	// 跨行多光标（故意乱序给出）按行号升序输出，每行各带末尾换行
	cross_line := make([]engine.SelectionRange, 2, context.temp_allocator)
	cross_line[0] = engine.collapsed(8)
	cross_line[1] = engine.collapsed(1)
	testing.expect_value(t, engine.extract_clipboard_text("alpha\nbeta\ngamma", cross_line, context.temp_allocator), "alpha\nbeta\n")
}

@(test)
test_line_cut_without_selection_and_undo :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	ts_lang := &reg.languages[0]

	// 单光标无选区剪切：整行进剪贴板，该行连同换行符一起被删除
	state := engine.create_editor_state("alpha\nbeta\ngamma", ts_lang)
	defer engine.destroy_editor_state(&state)
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.collapsed(8)

	clip := engine.cut_at_carets(&state, ts_lang)
	testing.expect_value(t, clip, "beta\n")
	testing.expect_value(t, state.last_triggered_command, "剪切整行")
	testing.expect_value(t, state.text, "alpha\ngamma")
	testing.expect_value(t, len(state.selections), 1)
	// 光标尽量保持原列：原在 "beta" 第 2 列，删除后落在接替过来的 "gamma" 第 2 列（偏移 8）
	testing.expect_value(t, state.selections[0].active, 8)

	// Cmd+Z 完整恢复文本与光标
	testing.expect(t, engine.undo_edit(&state, ts_lang), "剪切整行应可撤销")
	testing.expect_value(t, state.text, "alpha\nbeta\ngamma")
	testing.expect_value(t, state.selections[0].active, 8)

	// 多光标跨行剪切：两行都进剪贴板并被删除，撤销后恢复多光标
	state2 := engine.create_editor_state("alpha\nbeta\ngamma", ts_lang)
	defer engine.destroy_editor_state(&state2)
	delete(state2.selections)
	state2.selections = make([]engine.SelectionRange, 2)
	state2.selections[0] = engine.collapsed(1)
	state2.selections[1] = engine.collapsed(8)

	clip2 := engine.cut_at_carets(&state2, ts_lang)
	testing.expect_value(t, clip2, "alpha\nbeta\n")
	testing.expect_value(t, state2.text, "gamma")

	testing.expect(t, engine.undo_edit(&state2, ts_lang), "多光标剪切整行应可撤销")
	testing.expect_value(t, state2.text, "alpha\nbeta\ngamma")
	testing.expect_value(t, len(state2.selections), 2)
	testing.expect_value(t, state2.selections[0].active, 1)
	testing.expect_value(t, state2.selections[1].active, 8)

	// 单行文档剪切整行后清空该行，光标归零
	state3 := engine.create_editor_state("solo", ts_lang)
	defer engine.destroy_editor_state(&state3)
	delete(state3.selections)
	state3.selections = make([]engine.SelectionRange, 1)
	state3.selections[0] = engine.collapsed(2)
	testing.expect_value(t, engine.cut_at_carets(&state3, ts_lang), "solo\n")
	testing.expect_value(t, state3.text, "")
	testing.expect_value(t, state3.selections[0].active, 0)
}

@(test)
test_selection_copy_and_cut :: proc(t: ^testing.T) {
	reg := lang.create_language_registry()
	lang.bind_language_registry_pointers(&reg)
	defer lang.destroy_language_registry(&reg)
	ts_lang := &reg.languages[0]

	// 单选区复制：只取选区内容，不加末尾换行
	single := make([]engine.SelectionRange, 1, context.temp_allocator)
	single[0] = engine.SelectionRange{anchor = 0, active = 5}
	testing.expect_value(t, engine.extract_clipboard_text("hello world", single, context.temp_allocator), "hello")

	// 多选区复制按选区顺序用换行拼接
	two := make([]engine.SelectionRange, 2, context.temp_allocator)
	two[0] = engine.SelectionRange{anchor = 0, active = 5}
	two[1] = engine.SelectionRange{anchor = 6, active = 11}
	testing.expect_value(t, engine.extract_clipboard_text("hello world", two, context.temp_allocator), "hello\nworld")

	// 带选区剪切：只移除选区区间，混在其中的折叠光标不得多做一次退格删除
	mixed := make([]engine.SelectionRange, 2, context.temp_allocator)
	mixed[0] = engine.SelectionRange{anchor = 0, active = 2}
	mixed[1] = engine.collapsed(4)
	res := engine.cut_text("abcdef", mixed, context.temp_allocator)
	testing.expect_value(t, res.text, "cdef")
	testing.expect_value(t, len(res.selections), 2)
	testing.expect_value(t, res.selections[0].active, 0)
	testing.expect_value(t, res.selections[1].active, 2)

	// 带选区剪切同样可撤销，恢复文本与原选区
	state := engine.create_editor_state("hello world", ts_lang)
	defer engine.destroy_editor_state(&state)
	delete(state.selections)
	state.selections = make([]engine.SelectionRange, 1)
	state.selections[0] = engine.SelectionRange{anchor = 0, active = 5}

	testing.expect_value(t, engine.cut_at_carets(&state, ts_lang), "hello")
	testing.expect_value(t, state.text, " world")
	testing.expect_value(t, state.selections[0].active, 0)

	testing.expect(t, engine.undo_edit(&state, ts_lang), "选区剪切应可撤销")
	testing.expect_value(t, state.text, "hello world")
	testing.expect_value(t, state.selections[0].anchor, 0)
	testing.expect_value(t, state.selections[0].active, 5)
}

@(test)
test_keymap_exact_priority_and_conflict_detection :: proc(t: ^testing.T) {
	bindings := engine.create_default_bindings()

	// Shift+Cmd+[ 应优先精确匹配 JumpToInnerBracket，而不是被拆成 Cmd+[ + Shift
	m, ok := engine.match_command(bindings, true, .Shift, engine.KeyEventInput{key = .LeftBracket, modifiers = {.Shift, .Meta}}, nil)
	testing.expect(t, ok, "应命中命令")
	testing.expect_value(t, m.command_id, engine.CommandId.JumpToInnerBracket)
	testing.expect_value(t, m.extend_selection, false)

	// Shift+Cmd+Left 应剥离 Shift 命中 MoveToLineStart 且 extend_selection=true
	m2, ok2 := engine.match_command(bindings, true, .Shift, engine.KeyEventInput{key = .Left, modifiers = {.Shift, .Meta}}, nil)
	testing.expect(t, ok2, "应命中命令")
	testing.expect_value(t, m2.command_id, engine.CommandId.MoveToLineStart)
	testing.expect_value(t, m2.extend_selection, true)

	// 冲突检测：把 DuplicateLine 也设为 Cmd+Y，应检测到与 DeleteLine 冲突
	bindings[.DuplicateLine] = engine.kb(.Y, {.Meta})
	conflicts := engine.find_conflicts(bindings, .DuplicateLine, nil, context.temp_allocator)
	testing.expect_value(t, len(conflicts), 1)
	testing.expect_value(t, conflicts[0], engine.CommandId.DeleteLine)
}

@(test)
test_repo_keymap_json_persistence :: proc(t: ^testing.T) {
	// 验证默认推导路径指向当前仓库根目录下的 keymap.json
	repo_keymap := engine.resolve_keymap_path(context.temp_allocator)
	testing.expect(t, strings.has_suffix(repo_keymap, "odin-sdl3-treesitter-idea-style-editor-demo/keymap.json"), "应定位到仓库根目录 keymap.json")

	// 在临时文件上测试写入与读取往返一致性
	tmp_path := filepath.join({os.get_current_directory(context.temp_allocator), "build", "test_keymap.json"}, context.temp_allocator)
	defer os.remove(tmp_path)

	bindings := engine.create_default_bindings()
	bindings[.DuplicateLine] = engine.kb(.K, {.Alt, .Meta})
	ok_save := engine.save_keymap_to_file(tmp_path, bindings, true, .Alt)
	testing.expect(t, ok_save, "写入 keymap.json 应成功")

	loaded, has_mod, sel_mod, ok_load := engine.load_keymap_from_file(tmp_path)
	testing.expect(t, ok_load, "读取 keymap.json 应成功")
	testing.expect_value(t, has_mod, true)
	testing.expect_value(t, sel_mod, engine.KeyModifier.Alt)
	testing.expect_value(t, loaded[.DuplicateLine].key, engine.PhysicalKey.K)
	testing.expect(t, loaded[.DuplicateLine].modifiers == {.Alt, .Meta}, "修饰键应还原一致")
}
