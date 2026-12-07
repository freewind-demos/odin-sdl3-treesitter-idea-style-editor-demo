// src/lang/languages.odin
// 多语言语义实现层：基于 Tree-sitter 实现 TypeScript / Python / Rust / Go 语法高亮、AST 扩选、大纲与格式化，并提供纯文本退化模式

package lang

import "../engine"
import "core:slice"
import "core:strings"

// 单个 Tree-sitter 语言插件的运行时缓存上下文
TSLanguagePlugin :: struct {
	lang_id:          u32,                   // 语言编号（0=TS, 1=Python, 2=Rust, 3=Go）
	shim_ctx:         rawptr,                // C 层解析与查询上下文
	cached_text:      string,                // 最近一次解析的源码副本（用于命中缓存）
	cached_tree:      rawptr,                // 最近一次解析得到的 TSTree 指针
	cached_spans:     []engine.HighlightSpan,// 缓存的高亮片段
	cached_non_code:  []engine.TextRange,    // 缓存的非代码区间
	cached_outline:   []engine.OutlineItem,  // 缓存的大纲条目
}

// 语言注册表集合（包含 4 个 Tree-sitter 语言 + 1 个纯文本模式）
LanguageRegistry :: struct {
	plugins:   [4]TSLanguagePlugin,       // Tree-sitter 插件实例
	languages: [5]engine.LanguageSemantics, // 供 UI 和状态机使用的语言列表
}

// 确保指定插件已经针对当前 text 完成解析并更新缓存
ensure_parsed :: proc(plugin: ^TSLanguagePlugin, text: string) {
	if plugin.cached_tree != nil && plugin.cached_text == text {
		return
	}

	// 清理旧缓存
	if plugin.cached_tree != nil {
		ts_shim_free_tree(plugin.cached_tree)
		plugin.cached_tree = nil
	}
	if len(plugin.cached_text) > 0 do delete(plugin.cached_text)
	if len(plugin.cached_spans) > 0 do delete(plugin.cached_spans)
	if len(plugin.cached_non_code) > 0 do delete(plugin.cached_non_code)
	engine.free_outline_items(plugin.cached_outline)
	plugin.cached_spans = nil
	plugin.cached_non_code = nil
	plugin.cached_outline = nil
	plugin.cached_text = strings.clone(text)

	if plugin.shim_ctx == nil || len(text) == 0 do return

	c_text := cstring(raw_data(plugin.cached_text))
	text_len := u32(len(plugin.cached_text))
	plugin.cached_tree = ts_shim_parse(plugin.shim_ctx, c_text, text_len)
	if plugin.cached_tree == nil do return

	// 1. 提取 Query 高亮片段
	MAX_SPANS :: 8192
	raw_spans := make([]TSShimHighlightSpan, MAX_SPANS, context.temp_allocator)
	span_count := ts_shim_collect_highlights(plugin.shim_ctx, plugin.cached_tree, raw_data(raw_spans), MAX_SPANS)
	if span_count > 0 {
		spans := make([]engine.HighlightSpan, int(span_count))
		for i := 0; i < int(span_count); i += 1 {
			spans[i] = engine.HighlightSpan{
				start = int(raw_spans[i].start_byte),
				end   = int(raw_spans[i].end_byte),
				kind  = engine.TokenKind(raw_spans[i].token_kind),
			}
		}
		// 按起始字节升序、区间长度降序排列，保证窄作用域高亮覆盖外层捕获
		slice.sort_by(spans, proc(a, b: engine.HighlightSpan) -> bool {
			if a.start != b.start do return a.start < b.start
			return (a.end - a.start) > (b.end - b.start)
		})
		plugin.cached_spans = spans
	}

	// 2. 提取注释与字符串非代码区间
	MAX_RANGES :: 2048
	raw_ranges := make([]TSShimRange, MAX_RANGES, context.temp_allocator)
	range_count := ts_shim_collect_non_code_ranges(plugin.cached_tree, raw_data(raw_ranges), MAX_RANGES)
	if range_count > 0 {
		ranges := make([]engine.TextRange, int(range_count))
		for i := 0; i < int(range_count); i += 1 {
			ranges[i] = engine.TextRange{
				start = int(raw_ranges[i].start_byte),
				end   = int(raw_ranges[i].end_byte),
			}
		}
		plugin.cached_non_code = ranges
	}

	// 3. 提取结构大纲
	MAX_OUTLINE :: 512
	raw_items := make([]TSShimOutlineItem, MAX_OUTLINE, context.temp_allocator)
	item_count := ts_shim_collect_outline(plugin.cached_tree, c_text, text_len, plugin.lang_id, raw_data(raw_items), MAX_OUTLINE)
	if item_count > 0 {
		items := make([]engine.OutlineItem, int(item_count))
		for i := 0; i < int(item_count); i += 1 {
			ri := raw_items[i]
			kind := engine.OutlineItemKind.Function
			switch ri.kind {
			case 0: kind = .Interface
			case 1: kind = .Class
			case 2: kind = .Struct
			case 3: kind = .Function
			case 4: kind = .Method
			case 5: kind = .Property
			case 6: kind = .Variable
			}
			items[i] = engine.OutlineItem{
				name   = strings.clone(string(ri.name[:ri.name_len])),
				kind   = kind,
				depth  = int(ri.depth),
				offset = int(ri.start_byte),
				line   = int(ri.line),
			}
		}
		plugin.cached_outline = items
	}
}

// 大纲提取端口回调
ts_get_outline_items :: proc(user_data: rawptr, text: string, allocator := context.allocator) -> []engine.OutlineItem {
	plugin := (^TSLanguagePlugin)(user_data)
	if plugin == nil do return nil
	ensure_parsed(plugin, text)
	if len(plugin.cached_outline) == 0 do return nil
	out := make([]engine.OutlineItem, len(plugin.cached_outline), allocator)
	for item, i in plugin.cached_outline {
		out[i] = engine.OutlineItem{
			name   = strings.clone(item.name, allocator),
			kind   = item.kind,
			depth  = item.depth,
			offset = item.offset,
			line   = item.line,
		}
	}
	return out
}

// AST 作用域收集端口回调
ts_get_ast_scopes :: proc(user_data: rawptr, text: string, target: engine.TextRange, allocator := context.allocator) -> []engine.TextRange {
	plugin := (^TSLanguagePlugin)(user_data)
	if plugin == nil do return nil
	ensure_parsed(plugin, text)
	if plugin.cached_tree == nil do return nil

	MAX_SCOPES :: 128
	raw_scopes := make([]TSShimRange, MAX_SCOPES, context.temp_allocator)
	c_text := len(plugin.cached_text) > 0 ? cstring(raw_data(plugin.cached_text)) : nil
	count := ts_shim_collect_ast_scopes(
		plugin.cached_tree,
		c_text,
		u32(len(plugin.cached_text)),
		u32(target.start),
		u32(target.end),
		raw_data(raw_scopes),
		MAX_SCOPES,
	)
	if count == 0 do return nil
	out := make([]engine.TextRange, int(count), allocator)
	for i := 0; i < int(count); i += 1 {
		out[i] = engine.TextRange{start = int(raw_scopes[i].start_byte), end = int(raw_scopes[i].end_byte)}
	}
	return out
}

// 非代码区间端口回调
ts_get_non_code_ranges :: proc(user_data: rawptr, text: string, allocator := context.allocator) -> []engine.TextRange {
	plugin := (^TSLanguagePlugin)(user_data)
	if plugin == nil do return nil
	ensure_parsed(plugin, text)
	if len(plugin.cached_non_code) == 0 do return nil
	out := make([]engine.TextRange, len(plugin.cached_non_code), allocator)
	copy(out, plugin.cached_non_code)
	return out
}

// 语法高亮片段端口回调
ts_get_highlights :: proc(user_data: rawptr, text: string, allocator := context.allocator) -> []engine.HighlightSpan {
	plugin := (^TSLanguagePlugin)(user_data)
	if plugin == nil do return nil
	ensure_parsed(plugin, text)
	if len(plugin.cached_spans) == 0 do return nil
	out := make([]engine.HighlightSpan, len(plugin.cached_spans), allocator)
	copy(out, plugin.cached_spans)
	return out
}

// 轻量内置代码格式化器（基于花括号缩进与空白规整，并回算光标行内偏移）
brace_format_document :: proc(user_data: rawptr, text: string, selections: []engine.SelectionRange, allocator := context.allocator) -> engine.TextEditResult {
	plugin := (^TSLanguagePlugin)(user_data)
	indent_unit := (plugin != nil && plugin.lang_id == 3) ? "\t" : "  "
	is_python := (plugin != nil && plugin.lang_id == 1)

	lines := strings.split(text, "\n", context.temp_allocator)
	formatted := make([dynamic]string, context.temp_allocator)
	depth := 0
	blank_run := 0

	for raw_line in lines {
		trimmed := strings.trim_space(raw_line)
		if len(trimmed) == 0 {
			blank_run += 1
			if blank_run <= 1 && len(formatted) > 0 {
				append(&formatted, "")
			}
			continue
		}
		blank_run = 0

		if is_python {
			// Python 保留语义缩进级别，只清理行尾多余空白并规范连续空行
			right_trimmed := strings.trim_right_space(raw_line)
			append(&formatted, right_trimmed)
			continue
		}

		// 若本行以闭括号开头，则先回退一层缩进再输出
		leading_closes := 0
		for i := 0; i < len(trimmed); i += 1 {
			ch := trimmed[i]
			if ch == '}' || ch == ']' || ch == ')' {
				leading_closes += 1
			} else {
				break
			}
		}
		cur_depth := max(0, depth - leading_closes)
		indent_str := cur_depth > 0 ? strings.repeat(indent_unit, cur_depth, context.temp_allocator) : ""
		append(&formatted, strings.concatenate({indent_str, trimmed}, context.temp_allocator))

		// 统计本行开闭括号净增量以更新后续行深度（跳过行注释尾部）
		open_cnt := 0
		close_cnt := 0
		in_str: u8 = 0
		for i := 0; i < len(trimmed); i += 1 {
			ch := trimmed[i]
			if in_str != 0 {
				if ch == '\\' {
					i += 1
					continue
				}
				if ch == in_str do in_str = 0
				continue
			}
			if ch == '/' && i + 1 < len(trimmed) && trimmed[i + 1] == '/' do break
			if ch == '"' || ch == '\'' || ch == '`' {
				in_str = ch
				continue
			}
			if ch == '{' || ch == '(' || ch == '[' do open_cnt += 1
			if ch == '}' || ch == ')' || ch == ']' do close_cnt += 1
		}
		depth = max(0, depth + open_cnt - close_cnt)
	}

	// 确保末尾保留单个换行符
	for len(formatted) > 0 && len(formatted[len(formatted) - 1]) == 0 {
		pop(&formatted)
	}
	append(&formatted, "")

	new_text := strings.join(formatted[:], "\n", allocator)
	next_sels := make([]engine.SelectionRange, len(selections), context.temp_allocator)
	for sel, i in selections {
		al, ac := engine.line_and_column(sel.anchor, text)
		cl, cc := engine.line_and_column(sel.active, text)
		next_sels[i] = engine.SelectionRange{
			anchor = engine.offset_at(al, ac, new_text),
			active = engine.offset_at(cl, cc, new_text),
		}
	}
	return engine.TextEditResult{
		text = new_text,
		selections = engine.normalize_selections(next_sels, new_text, allocator),
	}
}

// 初始化五套语言插件（TypeScript / Python / Rust / Go / Plain Text）
create_language_registry :: proc() -> LanguageRegistry {
	reg := LanguageRegistry{}

	queries := [4]string{TS_HIGHLIGHTS_QUERY, PY_HIGHLIGHTS_QUERY, RS_HIGHLIGHTS_QUERY, GO_HIGHLIGHTS_QUERY}
	for i := 0; i < 4; i += 1 {
		q := queries[i]
		reg.plugins[i] = TSLanguagePlugin{
			lang_id  = u32(i),
			shim_ctx = ts_shim_create_context(u32(i), cstring(raw_data(q)), u32(len(q))),
		}
	}

	reg.languages[0] = engine.LanguageSemantics{
		id                  = "typescript",
		label               = "TypeScript",
		comment_prefix      = "//",
		supports_outline    = true,
		supports_ast        = true,
		supports_format     = true,
		sample_code         = TS_SAMPLE_CODE,
		get_outline_items   = ts_get_outline_items,
		get_ast_scopes      = ts_get_ast_scopes,
		get_non_code_ranges = ts_get_non_code_ranges,
		get_highlights      = ts_get_highlights,
		format_document     = brace_format_document,
	}
	reg.languages[1] = engine.LanguageSemantics{
		id                  = "python",
		label               = "Python",
		comment_prefix      = "#",
		supports_outline    = true,
		supports_ast        = true,
		supports_format     = true,
		sample_code         = PY_SAMPLE_CODE,
		get_outline_items   = ts_get_outline_items,
		get_ast_scopes      = ts_get_ast_scopes,
		get_non_code_ranges = ts_get_non_code_ranges,
		get_highlights      = ts_get_highlights,
		format_document     = brace_format_document,
	}
	reg.languages[2] = engine.LanguageSemantics{
		id                  = "rust",
		label               = "Rust",
		comment_prefix      = "//",
		supports_outline    = true,
		supports_ast        = true,
		supports_format     = true,
		sample_code         = RS_SAMPLE_CODE,
		get_outline_items   = ts_get_outline_items,
		get_ast_scopes      = ts_get_ast_scopes,
		get_non_code_ranges = ts_get_non_code_ranges,
		get_highlights      = ts_get_highlights,
		format_document     = brace_format_document,
	}
	reg.languages[3] = engine.LanguageSemantics{
		id                  = "go",
		label               = "Go",
		comment_prefix      = "//",
		supports_outline    = true,
		supports_ast        = true,
		supports_format     = true,
		sample_code         = GO_SAMPLE_CODE,
		get_outline_items   = ts_get_outline_items,
		get_ast_scopes      = ts_get_ast_scopes,
		get_non_code_ranges = ts_get_non_code_ranges,
		get_highlights      = ts_get_highlights,
		format_document     = brace_format_document,
	}
	reg.languages[4] = engine.LanguageSemantics{
		id               = "plain_text",
		label            = "Plain Text",
		comment_prefix   = "",
		supports_outline = false,
		supports_ast     = false,
		supports_format  = false,
		sample_code      = PLAIN_SAMPLE_CODE,
	}

	return reg
}

// 绑定插件自引用指针（必须在 LanguageRegistry 地址稳定后调用）
bind_language_registry_pointers :: proc(reg: ^LanguageRegistry) {
	for i := 0; i < 4; i += 1 {
		reg.languages[i].user_data = &reg.plugins[i]
	}
}

// 释放所有 Tree-sitter 上下文与缓存
destroy_language_registry :: proc(reg: ^LanguageRegistry) {
	for i := 0; i < 4; i += 1 {
		p := &reg.plugins[i]
		if p.cached_tree != nil do ts_shim_free_tree(p.cached_tree)
		if len(p.cached_text) > 0 do delete(p.cached_text)
		if len(p.cached_spans) > 0 do delete(p.cached_spans)
		if len(p.cached_non_code) > 0 do delete(p.cached_non_code)
		engine.free_outline_items(p.cached_outline)
		if p.shim_ctx != nil do ts_shim_destroy_context(p.shim_ctx)
	}
}

// 原创五套开箱即用示例源码
TS_SAMPLE_CODE :: `// 示例：包含 (注释里的假括号) 与嵌套作用域，可测试 Cmd+E 扩选与 Cmd+[ 括号跳转
export interface WorkOrder {
  id: number
  title: string
  tags: string[]
}

export class OrderRenderer {
  private readonly badge: string

  constructor(badge: string) {
    this.badge = badge
  }

  formatOrder(order: WorkOrder): string {
    const cleanTitle = order.title.trim()
    // 字符串内的 "[假括号]" 不会被当作外层匹配括号
    return ` + "`[${this.badge}] ${cleanTitle} (${order.tags.length})`" + `
  }

  renderBatch(orders: WorkOrder[]): string[] {
    const ready = orders.filter((item) => {
      return item.title.length > 0 && item.tags.length > 0
    })
    return ready.map((item) => this.formatOrder(item))
  }
}

const demoOrders: WorkOrder[] = [
  { id: 1, title: "体验 Tree-sitter AST 扩缩选区", tags: ["ast", "cmd-e"] },
  { id: 2, title: "验证 IDEA 可逆列扩展多光标", tags: ["caret", "keymap"] },
  { id: 3, title: "测试中英文混排光标精确对齐", tags: ["utf8", "sdl3"] },
]

const renderer = new OrderRenderer("ODIN")
for (const line of renderer.renderBatch(demoOrders)) {
  console.log(line)
}
`

PY_SAMPLE_CODE :: `# 示例：Python Tree-sitter 语法高亮、大纲导航 (Ctrl+Up/Down) 与注释切换
from dataclasses import dataclass


@dataclass
class WorkOrder:
    id: int
    title: str
    tags: list[str]


class OrderRenderer:
    badge: str

    def __init__(self, badge: str) -> None:
        self.badge = badge

    def format_order(self, order: WorkOrder) -> str:
        clean_title = order.title.strip()
        # 字符串中的 "[假括号]" 会被语法树自动忽略
        return f"[{self.badge}] {clean_title} ({len(order.tags)})"

    def render_batch(self, orders: list[WorkOrder]) -> list[str]:
        ready = [item for item in orders if item.title and item.tags]
        return [self.format_order(item) for item in ready]


demo_orders = [
    WorkOrder(1, "实现 Python AST 扩选与大纲", ["python", "outline"]),
    WorkOrder(2, "支持多光标同词匹配", ["ctrl-g", "multi"]),
]

renderer = OrderRenderer("ODIN")
for text in renderer.render_batch(demo_orders):
    print(text)
`

RS_SAMPLE_CODE :: `// 示例：Rust Tree-sitter AST 解析、impl/struct 大纲提取与括号匹配
pub struct WorkOrder {
    pub id: u64,
    pub title: String,
    pub tags: Vec<String>,
}

pub struct OrderRenderer {
    badge: String,
}

impl OrderRenderer {
    pub fn new(badge: &str) -> Self {
        Self { badge: badge.to_string() }
    }

    pub fn format_order(&self, order: &WorkOrder) -> String {
        let clean = order.title.trim();
        // 注释里的 (假括号) 不影响 Cmd+[ 向上跳括号
        format!("[{}] {} ({})", self.badge, clean, order.tags.len())
    }

    pub fn render_batch(&self, orders: &[WorkOrder]) -> Vec<String> {
        orders
            .iter()
            .filter(|item| !item.title.is_empty() && !item.tags.is_empty())
            .map(|item| self.format_order(item))
            .collect()
    }
}

fn main() {
    let renderer = OrderRenderer::new("ODIN");
    let sample = WorkOrder {
        id: 1,
        title: String::from("Native Odin + Tree-sitter"),
        tags: vec![String::from("rust"), String::from("ast")],
    };
    println!("{}", renderer.format_order(&sample));
}
`

GO_SAMPLE_CODE :: `// 示例：Go Tree-sitter 解析、结构体与方法大纲导航
package main

import (
	"fmt"
	"strings"
)

type WorkOrder struct {
	ID    int
	Title string
	Tags  []string
}

type OrderRenderer struct {
	badge string
}

func (r *OrderRenderer) FormatOrder(order WorkOrder) string {
	clean := strings.TrimSpace(order.Title)
	// 字符串中的 "[假括号]" 不会触发错误跳出
	return fmt.Sprintf("[%s] %s (%d)", r.badge, clean, len(order.Tags))
}

func (r *OrderRenderer) RenderBatch(orders []WorkOrder) []string {
	out := make([]string, 0, len(orders))
	for _, item := range orders {
		if item.Title != "" && len(item.Tags) > 0 {
			out = append(out, r.FormatOrder(item))
		}
	}
	return out
}

func main() {
	renderer := &OrderRenderer{badge: "ODIN"}
	order := WorkOrder{ID: 1, Title: "快速大纲字段跳转", Tags: []string{"go", "outline"}}
	fmt.Println(renderer.FormatOrder(order))
}
`

PLAIN_SAMPLE_CODE :: `纯文本能力裁剪演示文档

切换到 Plain Text 模式后：
1. 注释(Cmd+/)、格式化(Opt+Cmd+L)、大纲(Cmd+F12 / Ctrl+Up / Ctrl+Down) 自动停用。
2. 右侧 Keymap 面板中依赖语法能力的快捷键自动灰显裁剪，不再拦截按键。
3. Cmd+E 扩选在无 AST 树时自动退化为：单词 -> 有效行 -> 整行 -> 段落 -> 全文。

普通编辑、Smart Home(Cmd+Left)、多光标列扩展(Ctrl+Shift+Down)、同词多选(Ctrl+G) 依然完整可用。
`
