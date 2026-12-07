// third_party/ts_shim.c
// 为 Odin 提供 ABI 安全的 Tree-sitter C 桥接层：负责解析、Query 高亮、AST 作用域、非代码区间与大纲提取

#include "tree_sitter/api.h"
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

// 声明四种内嵌语言的 Tree-sitter 入口函数
extern const TSLanguage *tree_sitter_typescript(void);
extern const TSLanguage *tree_sitter_python(void);
extern const TSLanguage *tree_sitter_rust(void);
extern const TSLanguage *tree_sitter_go(void);

// 高亮片段结构体（与 Odin 侧内存布局严格对齐）
typedef struct TSShimHighlightSpan {
    uint32_t start_byte; // 起始字节偏移
    uint32_t end_byte;   // 结束字节偏移（开区间）
    uint32_t token_kind; // 令牌语义类别编号
} TSShimHighlightSpan;

// 通用字节区间结构体
typedef struct TSShimRange {
    uint32_t start_byte; // 起始字节偏移
    uint32_t end_byte;   // 结束字节偏移（开区间）
} TSShimRange;

// 大纲条目结构体（固定缓冲区避免跨 FFI 频繁分配释放字符串）
typedef struct TSShimOutlineItem {
    uint32_t start_byte; // 声明起始字节偏移
    uint32_t end_byte;   // 声明结束字节偏移
    uint32_t line;       // 0-based 起始行号
    uint32_t depth;      // 嵌套层级深度
    uint32_t kind;       // 符号种类（0=interface 1=class 2=struct 3=function 4=method 5=property 6=variable）
    char name[128];      // 符号名称 UTF-8 缓冲
    uint32_t name_len;   // 实际名称字节长度
} TSShimOutlineItem;

// 单个语言的解析与查询上下文
typedef struct TSShimContext {
    uint32_t lang_id;          // 语言编号（0=TS, 1=Python, 2=Rust, 3=Go）
    const TSLanguage *lang;    // Tree-sitter 语言对象指针
    TSParser *parser;          // 可复用解析器实例
    TSQuery *query;            // 预编译高亮查询对象（允许为空）
} TSShimContext;

// 根据语言编号获取对应的 TSLanguage 指针
static const TSLanguage *get_language_by_id(uint32_t lang_id) {
    switch (lang_id) {
        case 0: return tree_sitter_typescript(); // TypeScript
        case 1: return tree_sitter_python();     // Python
        case 2: return tree_sitter_rust();       // Rust
        case 3: return tree_sitter_go();         // Go
        default: return NULL;                    // 未知语言返回空
    }
}

// 根据高亮捕获名映射为统一的语义颜色类别编号
static uint32_t map_capture_name_to_kind(const char *name, uint32_t len) {
    if (!name || len == 0) return 0; // 空名称归为普通文本
    if (strncmp(name, "comment", 7) == 0) return 6; // 注释
    if (strncmp(name, "string", 6) == 0) return 4;  // 字符串
    if (strncmp(name, "number", 6) == 0 || strncmp(name, "float", 5) == 0) return 5; // 数字
    if (strncmp(name, "keyword", 7) == 0) return 1; // 关键字
    if (strncmp(name, "type", 4) == 0 || strncmp(name, "constructor", 11) == 0) return 2; // 类型与构造器
    if (strncmp(name, "function", 8) == 0 || strncmp(name, "method", 6) == 0) return 3; // 函数与方法
    if (strncmp(name, "property", 8) == 0 || strncmp(name, "field", 5) == 0 || strncmp(name, "attribute", 9) == 0) return 8; // 属性与修饰符
    if (strncmp(name, "operator", 8) == 0) return 7; // 运算符
    if (strncmp(name, "punctuation", 11) == 0) return 9; // 标点符号
    if (strncmp(name, "constant", 8) == 0 || strncmp(name, "boolean", 7) == 0) return 11; // 常量与布尔值
    if (strncmp(name, "variable.builtin", 16) == 0 || strncmp(name, "variable.parameter", 18) == 0) return 10; // 内置/参数变量
    if (strncmp(name, "escape", 6) == 0) return 11; // 转义序列
    return 0; // 其余保持默认文本色
}

// 创建指定语言的解析与查询上下文
void *ts_shim_create_context(uint32_t lang_id, const char *query_src, uint32_t query_len) {
    const TSLanguage *lang = get_language_by_id(lang_id); // 查询语言对象
    if (!lang) return NULL;
    TSParser *parser = ts_parser_new(); // 分配解析器
    if (!parser) return NULL;
    if (!ts_parser_set_language(parser, lang)) { // 绑定语法版本
        ts_parser_delete(parser);
        return NULL;
    }
    TSShimContext *ctx = (TSShimContext *)calloc(1, sizeof(TSShimContext)); // 分配上下文
    if (!ctx) {
        ts_parser_delete(parser);
        return NULL;
    }
    ctx->lang_id = lang_id;
    ctx->lang = lang;
    ctx->parser = parser;
    if (query_src && query_len > 0) { // 若传入 highlights.scm 则尝试预编译
        uint32_t err_offset = 0;
        TSQueryError err_type = TSQueryErrorNone;
        ctx->query = ts_query_new(lang, query_src, query_len, &err_offset, &err_type);
    }
    return ctx;
}

// 销毁语言上下文并释放底层 C 资源
void ts_shim_destroy_context(void *raw_ctx) {
    TSShimContext *ctx = (TSShimContext *)raw_ctx;
    if (!ctx) return;
    if (ctx->query) ts_query_delete(ctx->query);   // 释放查询对象
    if (ctx->parser) ts_parser_delete(ctx->parser); // 释放解析器
    free(ctx); // 释放上下文结构体
}

// 解析整段 UTF-8 源码并返回语法树指针
void *ts_shim_parse(void *raw_ctx, const char *text, uint32_t text_len) {
    TSShimContext *ctx = (TSShimContext *)raw_ctx;
    if (!ctx || !ctx->parser || !text) return NULL;
    return ts_parser_parse_string(ctx->parser, NULL, text, text_len);
}

// 释放语法树对象
void ts_shim_free_tree(void *raw_tree) {
    if (raw_tree) ts_tree_delete((TSTree *)raw_tree);
}

// 执行 Query 高亮收集，返回写入的高亮片段数量
uint32_t ts_shim_collect_highlights(
    void *raw_ctx,
    void *raw_tree,
    TSShimHighlightSpan *out_spans,
    uint32_t max_spans
) {
    TSShimContext *ctx = (TSShimContext *)raw_ctx;
    TSTree *tree = (TSTree *)raw_tree;
    if (!ctx || !tree || !ctx->query || !out_spans || max_spans == 0) return 0;

    TSNode root = ts_tree_root_node(tree); // 获取根节点
    TSQueryCursor *cursor = ts_query_cursor_new(); // 创建查询游标
    if (!cursor) return 0;

    ts_query_cursor_exec(cursor, ctx->query, root); // 在整棵树上执行高亮查询
    TSQueryMatch match;
    uint32_t capture_idx = 0;
    uint32_t count = 0;

    // 逐捕获读取区间和颜色类别
    while (ts_query_cursor_next_capture(cursor, &match, &capture_idx)) {
        if (count >= max_spans) break;
        TSQueryCapture cap = match.captures[capture_idx];
        uint32_t name_len = 0;
        const char *cap_name = ts_query_capture_name_for_id(ctx->query, cap.index, &name_len);
        uint32_t kind = map_capture_name_to_kind(cap_name, name_len);
        if (kind == 0) continue; // 忽略无需着色的捕获
        uint32_t s = ts_node_start_byte(cap.node);
        uint32_t e = ts_node_end_byte(cap.node);
        if (e <= s) continue; // 忽略空节点
        out_spans[count].start_byte = s;
        out_spans[count].end_byte = e;
        out_spans[count].token_kind = kind;
        count += 1;
    }

    ts_query_cursor_delete(cursor); // 释放查询游标
    return count;
}

// 收集覆盖指定字节区间的全部 AST 祖先范围（用于 Cmd+E 逐步扩选）
uint32_t ts_shim_collect_ast_scopes(
    void *raw_tree,
    const char *text,
    uint32_t text_len,
    uint32_t start_byte,
    uint32_t end_byte,
    TSShimRange *out_ranges,
    uint32_t max_ranges
) {
    TSTree *tree = (TSTree *)raw_tree;
    if (!tree || !out_ranges || max_ranges == 0) return 0;
    TSNode root = ts_tree_root_node(tree);
    if (start_byte > text_len) start_byte = text_len;
    if (end_byte > text_len) end_byte = text_len;

    // 查询覆盖选区的最深命名或匿名节点
    TSNode cur = ts_node_descendant_for_byte_range(root, start_byte, end_byte);
    uint32_t count = 0;
    while (!ts_node_is_null(cur) && count < max_ranges) {
        uint32_t s = ts_node_start_byte(cur);
        uint32_t e = ts_node_end_byte(cur);
        if (e > s) {
            // 跳过单字符匿名标点叶节点（如孤立的 { } ( ) [ ]），避免紧贴括号时优先选中单个标点字符
            bool is_single_anon_punct = !ts_node_is_named(cur) && (e - s == 1) && ts_node_child_count(cur) == 0;
            if (!is_single_anon_punct) {
                out_ranges[count].start_byte = s;
                out_ranges[count].end_byte = e;
                count += 1;

                // 若节点由成对定界符包裹，则额外加入剥离首尾定界符的内部范围
                if (text && e - s >= 2 && e <= text_len) {
                    char first = text[s];
                    char last = text[e - 1];
                    bool paired =
                        (first == '{' && last == '}') ||
                        (first == '(' && last == ')') ||
                        (first == '[' && last == ']') ||
                        (first == '"' && last == '"') ||
                        (first == '\'' && last == '\'') ||
                        (first == '`' && last == '`');
                    if (paired && count < max_ranges) {
                        out_ranges[count].start_byte = s + 1;
                        out_ranges[count].end_byte = e - 1;
                        count += 1;
                    }
                }
            }
        }
        cur = ts_node_parent(cur); // 沿父指针继续向上追溯
    }
    return count;
}

// 判断节点类型是否为注释或字符串字面量等非代码区域
static bool is_non_code_node_type(const char *t) {
    if (!t) return false;
    return strcmp(t, "comment") == 0 ||
           strcmp(t, "line_comment") == 0 ||
           strcmp(t, "block_comment") == 0 ||
           strcmp(t, "string") == 0 ||
           strcmp(t, "string_literal") == 0 ||
           strcmp(t, "raw_string_literal") == 0 ||
           strcmp(t, "interpreted_string_literal") == 0 ||
           strcmp(t, "char_literal") == 0 ||
           strcmp(t, "template_string") == 0 ||
           strcmp(t, "regex") == 0;
}

// 收集全篇注释与字符串区间，供括号匹配自动跳过假括号
uint32_t ts_shim_collect_non_code_ranges(
    void *raw_tree,
    TSShimRange *out_ranges,
    uint32_t max_ranges
) {
    TSTree *tree = (TSTree *)raw_tree;
    if (!tree || !out_ranges || max_ranges == 0) return 0;

    TSNode root = ts_tree_root_node(tree);
    TSTreeCursor cursor = ts_tree_cursor_new(root); // 使用树游标做非递归前序遍历
    uint32_t count = 0;
    bool reached_root = false;

    while (!reached_root) {
        TSNode node = ts_tree_cursor_current_node(&cursor);
        const char *node_type = ts_node_type(node);
        bool skip_children = false;

        if (is_non_code_node_type(node_type)) {
            uint32_t s = ts_node_start_byte(node);
            uint32_t e = ts_node_end_byte(node);
            if (e > s && count < max_ranges) {
                out_ranges[count].start_byte = s;
                out_ranges[count].end_byte = e;
                count += 1;
            }
            // 字符串内部无需重复拆入（模板插值外可整体跳过）
            if (strcmp(node_type, "template_string") != 0) {
                skip_children = true;
            }
        }

        if (!skip_children && ts_tree_cursor_goto_first_child(&cursor)) {
            continue;
        }
        if (ts_tree_cursor_goto_next_sibling(&cursor)) {
            continue;
        }
        while (true) {
            if (!ts_tree_cursor_goto_parent(&cursor)) {
                reached_root = true;
                break;
            }
            if (ts_tree_cursor_goto_next_sibling(&cursor)) {
                break;
            }
        }
    }

    ts_tree_cursor_delete(&cursor);
    return count;
}

// 从指定字段或子类型中提取符号名称文本
static void copy_node_text(TSNode node, const char *text, uint32_t text_len, char *buf, uint32_t *out_len) {
    if (ts_node_is_null(node)) {
        *out_len = 0;
        buf[0] = '\0';
        return;
    }
    uint32_t s = ts_node_start_byte(node);
    uint32_t e = ts_node_end_byte(node);
    if (s > text_len) s = text_len;
    if (e > text_len) e = text_len;
    uint32_t n = (e > s) ? (e - s) : 0;
    if (n > 127) n = 127;
    if (n > 0) memcpy(buf, text + s, n);
    buf[n] = '\0';
    *out_len = n;
}

// 辅助判断某节点是否代表一个大纲符号声明，并填充条目信息
static bool try_extract_outline_item(
    TSNode node,
    const char *text,
    uint32_t text_len,
    uint32_t lang_id,
    uint32_t depth,
    TSShimOutlineItem *item,
    bool *enters_container
) {
    const char *t = ts_node_type(node);
    if (!t) return false;
    *enters_container = false;

    uint32_t kind = 0;
    TSNode name_node = {0};
    bool matched = false;

    if (lang_id == 0) { // TypeScript 大纲节点映射
        if (strcmp(t, "interface_declaration") == 0) {
            kind = 0; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true; *enters_container = true;
        } else if (strcmp(t, "class_declaration") == 0) {
            kind = 1; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true; *enters_container = true;
        } else if (strcmp(t, "type_alias_declaration") == 0) {
            kind = 0; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "function_declaration") == 0) {
            kind = 3; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "method_definition") == 0 || strcmp(t, "method_signature") == 0) {
            kind = 4; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "property_signature") == 0 || strcmp(t, "public_field_definition") == 0) {
            kind = 5; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "variable_declarator") == 0 && depth == 0) {
            kind = 6; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        }
    } else if (lang_id == 1) { // Python 大纲节点映射
        if (strcmp(t, "class_definition") == 0) {
            kind = 1; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true; *enters_container = true;
        } else if (strcmp(t, "function_definition") == 0) {
            kind = (depth > 0) ? 4 : 3;
            name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        }
    } else if (lang_id == 2) { // Rust 大纲节点映射
        if (strcmp(t, "struct_item") == 0) {
            kind = 2; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true; *enters_container = true;
        } else if (strcmp(t, "enum_item") == 0 || strcmp(t, "trait_item") == 0) {
            kind = 0; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true; *enters_container = true;
        } else if (strcmp(t, "impl_item") == 0) {
            kind = 1; name_node = ts_node_child_by_field_name(node, "type", 4); matched = true; *enters_container = true;
        } else if (strcmp(t, "function_item") == 0) {
            kind = (depth > 0) ? 4 : 3;
            name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "field_declaration") == 0) {
            kind = 5; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "const_item") == 0 && depth == 0) {
            kind = 6; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        }
    } else if (lang_id == 3) { // Go 大纲节点映射
        if (strcmp(t, "type_spec") == 0) {
            TSNode type_val = ts_node_child_by_field_name(node, "type", 4);
            const char *vt = ts_node_is_null(type_val) ? "" : ts_node_type(type_val);
            kind = (strcmp(vt, "interface_type") == 0) ? 0 : 2;
            name_node = ts_node_child_by_field_name(node, "name", 4);
            matched = true;
            *enters_container = true;
        } else if (strcmp(t, "function_declaration") == 0) {
            kind = 3; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "method_declaration") == 0) {
            kind = 4; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "field_declaration") == 0) {
            kind = 5; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        } else if (strcmp(t, "var_spec") == 0 && depth == 0) {
            kind = 6; name_node = ts_node_child_by_field_name(node, "name", 4); matched = true;
        }
    }

    if (!matched || ts_node_is_null(name_node)) return false;
    uint32_t len = 0;
    copy_node_text(name_node, text, text_len, item->name, &len);
    if (len == 0) return false;
    item->name_len = len;
    item->start_byte = ts_node_start_byte(node);
    item->end_byte = ts_node_end_byte(node);
    item->line = ts_node_start_point(node).row;
    item->depth = depth;
    item->kind = kind;
    return true;
}

// 递归提取大纲条目列表
static void walk_outline_recursive(
    TSNode node,
    const char *text,
    uint32_t text_len,
    uint32_t lang_id,
    uint32_t depth,
    TSShimOutlineItem *out_items,
    uint32_t max_items,
    uint32_t *count
) {
    if (*count >= max_items) return;

    TSShimOutlineItem item;
    bool enters_container = false;
    uint32_t next_depth = depth;

    if (try_extract_outline_item(node, text, text_len, lang_id, depth, &item, &enters_container)) {
        out_items[*count] = item;
        *count += 1;
        if (enters_container) {
            next_depth = depth + 1; // 仅进入类/结构体/接口内部时递增缩进深度
        } else {
            return; // 函数与字段不再深入提取局部变量
        }
    }

    uint32_t child_count = ts_node_named_child_count(node);
    for (uint32_t i = 0; i < child_count; i += 1) {
        if (*count >= max_items) break;
        TSNode child = ts_node_named_child(node, i);
        walk_outline_recursive(child, text, text_len, lang_id, next_depth, out_items, max_items, count);
    }
}

// 从已解析的语法树中提取结构大纲
uint32_t ts_shim_collect_outline(
    void *raw_tree,
    const char *text,
    uint32_t text_len,
    uint32_t lang_id,
    TSShimOutlineItem *out_items,
    uint32_t max_items
) {
    TSTree *tree = (TSTree *)raw_tree;
    if (!tree || !text || !out_items || max_items == 0) return 0;
    TSNode root = ts_tree_root_node(tree);
    uint32_t count = 0;
    walk_outline_recursive(root, text, text_len, lang_id, 0, out_items, max_items, &count);
    return count;
}
