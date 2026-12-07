// src/engine/keymap_store.odin
// 快捷键配置本地持久化：统一读写当前仓库根目录下的 keymap.json

package engine

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// 编译期当前文件所在源码目录（位于 <repo>/src/engine）
ENGINE_SOURCE_DIR :: #directory

// 单条快捷键的 JSON 序列化结构
StoredKeyBinding :: struct {
	key:       string   `json:"key"`,       // PhysicalKey 枚举名（如 "Left"、"F12"）
	modifiers: []string `json:"modifiers"`, // 修饰键数组（如 ["meta", "shift"]）
}

// 完整的 keymap.json 持久化结构
StoredKeymapConfig :: struct {
	has_selection_modifier: bool                        `json:"has_selection_modifier"`, // 是否启用跳转扩选控制符
	selection_modifier:     string                      `json:"selection_modifier"`,     // 跳转扩选控制符（"shift"/"ctrl"/"alt"/"meta"）
	bindings:               map[string]StoredKeyBinding `json:"bindings"`,               // 命令名 -> 键位绑定映射
}

// 将枚举转换为稳定可读的字符串名称
command_id_to_string :: proc(cmd: CommandId) -> string {
	return fmt.tprint(cmd)
}

string_to_command_id :: proc(name: string) -> (CommandId, bool) {
	for cmd in CommandId {
		if fmt.tprint(cmd) == name do return cmd, true
	}
	return .CollapseToSingleCursor, false
}

physical_key_to_string :: proc(k: PhysicalKey) -> string {
	return fmt.tprint(k)
}

string_to_physical_key :: proc(name: string) -> (PhysicalKey, bool) {
	for k in PhysicalKey {
		if fmt.tprint(k) == name do return k, true
	}
	return .None, false
}

modifier_to_json_str :: proc(m: KeyModifier) -> string {
	switch m {
	case .Ctrl:  return "ctrl"
	case .Alt:   return "alt"
	case .Shift: return "shift"
	case .Meta:  return "meta"
	}
	return "shift"
}

json_str_to_modifier :: proc(s: string) -> (KeyModifier, bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "ctrl":  return .Ctrl, true
	case "alt":   return .Alt, true
	case "shift": return .Shift, true
	case "meta":  return .Meta, true
	}
	return .Shift, false
}

// 判断给定目录是否为仓库根目录（存在 README.md 或 .git）
is_repo_root_dir :: proc(dir: string) -> bool {
	if len(dir) == 0 do return false
	readme := filepath.join({dir, "README.md"}, context.temp_allocator)
	git_dir := filepath.join({dir, ".git"}, context.temp_allocator)
	return os.exists(readme) || os.exists(git_dir)
}

// 解析仓库根目录：优先根据编译期 #directory 向上回溯两级，若不可用则从工作目录向上查找 .git/README.md
resolve_repo_root :: proc(allocator := context.allocator) -> string {
	// 1. 编译期路径 <repo>/src/engine -> <repo>
	src_dir := filepath.dir(ENGINE_SOURCE_DIR, context.temp_allocator)
	compile_root := filepath.dir(src_dir, context.temp_allocator)
	if is_repo_root_dir(compile_root) {
		return strings.clone(compile_root, allocator)
	}

	// 2. 运行时当前工作目录向上查找 .git / README.md
	cwd := os.get_current_directory(context.temp_allocator)
	cur := cwd
	for len(cur) > 0 {
		if is_repo_root_dir(cur) {
			return strings.clone(cur, allocator)
		}
		parent := filepath.dir(cur, context.temp_allocator)
		if parent == cur do break
		cur = parent
	}

	return strings.clone(cwd, allocator)
}

// 返回仓库根目录下的 keymap.json 绝对路径
resolve_keymap_path :: proc(allocator := context.allocator) -> string {
	root := resolve_repo_root(context.temp_allocator)
	return filepath.join({root, "keymap.json"}, allocator)
}

// 将当前键位配置序列化并写入指定的 keymap.json 文件
save_keymap_to_file :: proc(
	path: string,
	bindings: [CommandId]KeyBinding,
	has_sel_mod: bool,
	sel_mod: KeyModifier,
) -> bool {
	cfg := StoredKeymapConfig{
		has_selection_modifier = has_sel_mod,
		selection_modifier     = modifier_to_json_str(sel_mod),
		bindings               = make(map[string]StoredKeyBinding, len(CommandId), context.temp_allocator),
	}

	for cmd in CommandId {
		b := bindings[cmd]
		mods := make([dynamic]string, context.temp_allocator)
		if .Ctrl in b.modifiers  do append(&mods, "ctrl")
		if .Alt in b.modifiers   do append(&mods, "alt")
		if .Shift in b.modifiers do append(&mods, "shift")
		if .Meta in b.modifiers  do append(&mods, "meta")
		cfg.bindings[command_id_to_string(cmd)] = StoredKeyBinding{
			key       = physical_key_to_string(b.key),
			modifiers = mods[:],
		}
	}

	opt := json.Marshal_Options{
		pretty            = true,
		use_spaces        = true,
		spaces            = 2,
		sort_maps_by_key  = true,
	}
	bytes, err := json.marshal(cfg, opt, context.temp_allocator)
	if err != nil do return false

	// 确保末尾带换行符，便于 git diff 阅读
	with_nl := strings.concatenate({string(bytes), "\n"}, context.temp_allocator)
	return os.write_entire_file(path, transmute([]u8)with_nl)
}

// 从指定 keymap.json 读取键位配置（缺失命令自动用默认键位兜底）
load_keymap_from_file :: proc(path: string) -> (
	bindings: [CommandId]KeyBinding,
	has_sel_mod: bool,
	sel_mod: KeyModifier,
	loaded: bool,
) {
	bindings = create_default_bindings()
	has_sel_mod = true
	sel_mod = .Shift

	data, ok := os.read_entire_file(path, context.temp_allocator)
	if !ok do return bindings, has_sel_mod, sel_mod, false

	// 使用独立临时 arena 解析 JSON，避免零碎字符串泄漏到堆上
	cfg := StoredKeymapConfig{}
	if err := json.unmarshal(data, &cfg, .JSON, context.temp_allocator); err != nil {
		return bindings, has_sel_mod, sel_mod, false
	}

	has_sel_mod = cfg.has_selection_modifier
	if m, mok := json_str_to_modifier(cfg.selection_modifier); mok {
		sel_mod = m
	}

	for cmd_name, sb in cfg.bindings {
		cmd, cok := string_to_command_id(cmd_name)
		if !cok do continue
		pk, pok := string_to_physical_key(sb.key)
		if !pok do continue
		mset := ModifierSet{}
		for ms in sb.modifiers {
			if m, mok := json_str_to_modifier(ms); mok {
				mset += {m}
			}
		}
		bindings[cmd] = KeyBinding{key = pk, modifiers = mset}
	}

	return bindings, has_sel_mod, sel_mod, true
}
