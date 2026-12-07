// src/ui/theme.odin
// JetBrains IDEA Darcula 风格深色主题色板、布局常量与 SDL3 基础绘制原语

package ui

import "../engine"
import sdl3 "vendor:sdl3"

// RGBA 颜色结构
Color :: [4]u8

// Darcula 界面调色板
COL_BG_ROOT          :: Color{30, 31, 34, 255}   // 主编辑区背景 #1E1F22
COL_BG_PANEL         :: Color{43, 45, 48, 255}   // 工具栏与右侧栏背景 #2B2D30
COL_BG_ELEVATED      :: Color{49, 51, 56, 255}   // 浮层弹窗背景 #313338
COL_BG_INPUT         :: Color{35, 37, 41, 255}   // 输入框背景
COL_BORDER           :: Color{62, 65, 72, 255}   // 分割线与控件边框
COL_BORDER_ACCENT    :: Color{78, 134, 240, 255} // 聚焦边框蓝
COL_ACTIVE_LINE      :: Color{38, 40, 46, 255}   // 当前行高亮 #26282E
COL_SELECTION        :: Color{33, 66, 131, 220}  // 选区蓝色 #214283
COL_OCCURRENCE       :: Color{50, 89, 61, 180}   // 同词全篇高亮 #32593D
COL_FIND_MATCH       :: Color{64, 98, 72, 190}   // 查找命中背景
COL_FIND_ACTIVE      :: Color{102, 146, 78, 230} // 当前查找聚焦项
COL_BRACKET_BG       :: Color{59, 81, 77, 200}   // 配对括号填充 #3B514D
COL_BRACKET_BORDER   :: Color{98, 151, 85, 255}  // 配对括号边框 #629755
COL_CARET_PRIMARY    :: Color{220, 225, 235, 255}// 主光标颜色
COL_CARET_SECONDARY  :: Color{110, 175, 250, 245}// 副光标颜色
COL_GUTTER_TEXT      :: Color{96, 99, 106, 255}  // 行号文字色
COL_GUTTER_ACTIVE    :: Color{180, 184, 194, 255}// 当前行号色
COL_TEXT_PRIMARY     :: Color{208, 212, 220, 255}// 界面主文字
COL_TEXT_MUTED       :: Color{130, 136, 148, 255}// 界面次要文字
COL_TEXT_DIM         :: Color{85, 90, 100, 255}  // 已裁剪不可用项文字
COL_ACCENT_BLUE      :: Color{72, 128, 235, 255} // 主强调蓝
COL_ACCENT_BLUE_BG   :: Color{45, 76, 132, 255}  // 选中标签背景
COL_RECORDING_BG     :: Color{122, 84, 28, 255}  // 快捷键录制态琥珀背景
COL_RECORDING_BORDER :: Color{232, 168, 56, 255} // 快捷键录制态边框
COL_CONFLICT_BG      :: Color{102, 38, 42, 255}  // 冲突高亮红底
COL_CONFLICT_TEXT    :: Color{250, 130, 130, 255}// 冲突警告字色
COL_BADGE_BG         :: Color{56, 59, 66, 255}   // 快捷键徽章背景
COL_HOVER_ROW        :: Color{53, 56, 63, 255}   // 列表悬停行底色

// 界面布局固定尺寸常量（逻辑点坐标）
TOOLBAR_HEIGHT :: f32(42)  // 顶部工具栏高度
STATUS_HEIGHT  :: f32(28)  // 底部状态栏高度
SIDEBAR_WIDTH  :: f32(348) // 右侧 Keymap 设置面板宽度
GUTTER_WIDTH   :: f32(52)  // 行号区宽度
LINE_HEIGHT    :: f32(22)  // 代码行高
CODE_PAD_X     :: f32(14)  // 代码区左边距
CODE_PAD_Y     :: f32(10)  // 代码区上边距

// 语法高亮颜色映射（Darcula 语义配色）
token_color :: proc(kind: engine.TokenKind) -> Color {
	switch kind {
	case .Normal:          return Color{188, 190, 196, 255} // #BCBEC4
	case .Keyword:         return Color{207, 142, 109, 255} // #CF8E6D
	case .Type:            return Color{181, 182, 227, 255} // #B5B6E3
	case .Function:        return Color{86, 168, 245, 255}  // #56A8F5
	case .String:          return Color{106, 171, 115, 255} // #6AAB73
	case .Number:          return Color{42, 172, 184, 255}  // #2AACB8
	case .Comment:         return Color{122, 126, 133, 255} // #7A7E85
	case .Operator:        return Color{188, 190, 196, 255} // #BCBEC4
	case .Property:        return Color{199, 125, 187, 255} // #C77DBB
	case .Punctuation:     return Color{150, 155, 165, 255} // #969BA5
	case .VariableBuiltin: return Color{213, 183, 120, 255} // #D5B778
	case .Constant:        return Color{199, 125, 187, 255} // #C77DBB
	}
	return Color{188, 190, 196, 255}
}

// 大纲符号角标颜色与单字标记
outline_kind_badge :: proc(kind: engine.OutlineItemKind) -> (tag: string, col: Color) {
	switch kind {
	case .Interface: return "I", Color{106, 171, 115, 255}
	case .Class:     return "C", Color{207, 142, 109, 255}
	case .Struct:    return "S", Color{181, 182, 227, 255}
	case .Function:  return "F", Color{86, 168, 245, 255}
	case .Method:    return "M", Color{86, 168, 245, 255}
	case .Property:  return "P", Color{199, 125, 187, 255}
	case .Variable:  return "V", Color{213, 183, 120, 255}
	}
	return "•", COL_TEXT_MUTED
}

// 矩形结构
Rect :: struct {
	x, y, w, h: f32,
}

point_in_rect :: proc(px, py: f32, r: Rect) -> bool {
	return px >= r.x && px <= r.x + r.w && py >= r.y && py <= r.y + r.h
}

// 统一使用 SetRenderDrawColorFloat，避免 Odin -o:speed 下 u8 四参传递丢失 R 通道导致颜色发青或隐身
set_draw_color :: proc(renderer: ^sdl3.Renderer, col: Color) {
	sdl3.SetRenderDrawColorFloat(
		renderer,
		f32(col.r) / 255.0,
		f32(col.g) / 255.0,
		f32(col.b) / 255.0,
		f32(col.a) / 255.0,
	)
}

fill_rect :: proc(renderer: ^sdl3.Renderer, r: Rect, col: Color) {
	set_draw_color(renderer, col)
	sr := sdl3.FRect{x = r.x, y = r.y, w = r.w, h = r.h}
	sdl3.RenderFillRect(renderer, &sr)
}

stroke_rect :: proc(renderer: ^sdl3.Renderer, r: Rect, col: Color) {
	set_draw_color(renderer, col)
	sr := sdl3.FRect{x = r.x, y = r.y, w = r.w, h = r.h}
	sdl3.RenderRect(renderer, &sr)
}

draw_line :: proc(renderer: ^sdl3.Renderer, x1, y1, x2, y2: f32, col: Color) {
	set_draw_color(renderer, col)
	sdl3.RenderLine(renderer, x1, y1, x2, y2)
}

set_clip_rect :: proc(renderer: ^sdl3.Renderer, r: Rect) {
	cr := sdl3.Rect{x = i32(r.x), y = i32(r.y), w = max(1, i32(r.w)), h = max(1, i32(r.h))}
	sdl3.SetRenderClipRect(renderer, &cr)
}

clear_clip_rect :: proc(renderer: ^sdl3.Renderer) {
	sdl3.SetRenderClipRect(renderer, nil)
}
