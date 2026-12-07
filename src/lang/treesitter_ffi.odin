// src/lang/treesitter_ffi.odin
// Odin 与 Tree-sitter C 桥接层的 FFI 外部符号声明

package lang

import "core:c"

// 链接预先编译好的 Tree-sitter 静态库（包含核心、TS、Python、Rust、Go 解析器）
foreign import ts_bundle "../../build/libtree_sitter_bundle.a"

// 高亮片段结构体（对应 ts_shim.c 中的 TSShimHighlightSpan）
TSShimHighlightSpan :: struct {
	start_byte: u32, // 起始字节偏移
	end_byte:   u32, // 结束字节偏移
	token_kind: u32, // 语义令牌类别编号
}

// 字节范围结构体（对应 ts_shim.c 中的 TSShimRange）
TSShimRange :: struct {
	start_byte: u32, // 起始字节偏移
	end_byte:   u32, // 结束字节偏移
}

// 大纲条目结构体（对应 ts_shim.c 中的 TSShimOutlineItem）
TSShimOutlineItem :: struct {
	start_byte: u32,     // 声明起始字节偏移
	end_byte:   u32,     // 声明结束字节偏移
	line:       u32,     // 0-based 行号
	depth:      u32,     // 嵌套缩进层级
	kind:       u32,     // 符号类别
	name:       [128]u8, // 符号名称缓冲区
	name_len:   u32,     // 名称实际字节长度
}

// 声明 C 桥接函数签名
@(default_calling_convention = "c")
foreign ts_bundle {
	ts_shim_create_context :: proc(lang_id: u32, query_src: cstring, query_len: u32) -> rawptr ---
	ts_shim_destroy_context :: proc(raw_ctx: rawptr) ---
	ts_shim_parse :: proc(raw_ctx: rawptr, text: cstring, text_len: u32) -> rawptr ---
	ts_shim_free_tree :: proc(raw_tree: rawptr) ---
	ts_shim_collect_highlights :: proc(raw_ctx: rawptr, raw_tree: rawptr, out_spans: [^]TSShimHighlightSpan, max_spans: u32) -> u32 ---
	ts_shim_collect_ast_scopes :: proc(raw_tree: rawptr, text: cstring, text_len: u32, start_byte: u32, end_byte: u32, out_ranges: [^]TSShimRange, max_ranges: u32) -> u32 ---
	ts_shim_collect_non_code_ranges :: proc(raw_tree: rawptr, out_ranges: [^]TSShimRange, max_ranges: u32) -> u32 ---
	ts_shim_collect_outline :: proc(raw_tree: rawptr, text: cstring, text_len: u32, lang_id: u32, out_items: [^]TSShimOutlineItem, max_items: u32) -> u32 ---
}

// 编译期直接内嵌四种语言的官方 highlights.scm 查询脚本，确保打包后无需额外磁盘路径依赖
TS_HIGHLIGHTS_QUERY := #load("../../third_party/queries/typescript_highlights.scm", string)
PY_HIGHLIGHTS_QUERY := #load("../../third_party/queries/python_highlights.scm", string)
RS_HIGHLIGHTS_QUERY := #load("../../third_party/queries/rust_highlights.scm", string)
GO_HIGHLIGHTS_QUERY := #load("../../third_party/queries/go_highlights.scm", string)
