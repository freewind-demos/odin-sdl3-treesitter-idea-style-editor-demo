// src/ui/font_atlas.odin
// 基于 vendor:stb/truetype 与 SDL3 纹理图集的 HiDPI 字体光栅化与中英文混排精确测量系统

package ui

import "../engine"
import "core:c"
import "core:os"
import "core:unicode/utf8"
import sdl3 "vendor:sdl3"
import stbtt "vendor:stb/truetype"

// 字体尺寸档位
FontSizeKind :: enum {
	Code,  // 14pt 等宽主代码字体
	UI,    // 13pt 界面控件字体
	Small, // 11pt 徽章与辅助标签字体
}

// 单个已缓存字形信息
GlyphInfo :: struct {
	u0, v0, u1, v1: f32,   // 在图集中的像素矩形坐标
	w, h:           f32,   // 逻辑渲染尺寸
	xoff, yoff:     f32,   // 相对基线与笔位置的逻辑偏移
	advance:        f32,   // 逻辑水平步进宽度
}

// 缓存键值（码点 + 尺寸档位）
GlyphKey :: struct {
	r:    rune,
	size: FontSizeKind,
}

// 单个已加载的系统字体（支持主等宽字体与 CJK 回退字体）
LoadedFont :: struct {
	data:     []byte,         // 字体文件字节内容
	info:     stbtt.fontinfo, // stb_truetype 解析句柄
	loaded:   bool,           // 是否加载成功
	ascent:   [FontSizeKind]f32,
	scale:    [FontSizeKind]f32,
}

// 动态字形纹理图集（按需光栅化任意 ASCII 与中文字符）
FontAtlas :: struct {
	renderer:      ^sdl3.Renderer,         // SDL3 渲染器
	texture:       ^sdl3.Texture,          // RGBA32 缓存图集纹理
	tex_w, tex_h:  i32,                    // 图集物理像素宽高
	dpi_scale:     f32,                    // Retina 缩放倍数（通常为 2.0 或 1.0）
	pen_x, pen_y:  i32,                    // 当前货架写入位置
	shelf_h:       i32,                    // 当前货架最大高度
	mono_font:     LoadedFont,             // 主等宽代码字体
	cjk_font:      LoadedFont,             // 中文回退字体
	glyphs:        map[GlyphKey]GlyphInfo, // 字形哈希缓存
	line_ascents:  [FontSizeKind]f32,      // 各档位基线距行顶距离
	pixel_heights: [FontSizeKind]f32,      // 各档位逻辑像素字号
}

// 尝试从给定路径列表加载第一个可用的 TTF/TTC 字体
load_first_font :: proc(paths: []string, sizes: [FontSizeKind]f32, dpi_scale: f32) -> LoadedFont {
	lf := LoadedFont{}
	for path in paths {
		data, ok := os.read_entire_file(path)
		if !ok do continue
		offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
		if offset < 0 {
			delete(data)
			continue
		}
		if !stbtt.InitFont(&lf.info, raw_data(data), offset) {
			delete(data)
			continue
		}
		lf.data = data
		lf.loaded = true
		for kind in FontSizeKind {
			px := sizes[kind] * dpi_scale
			sc := stbtt.ScaleForPixelHeight(&lf.info, px)
			lf.scale[kind] = sc
			asc, desc, gap: c.int
			stbtt.GetFontVMetrics(&lf.info, &asc, &desc, &gap)
			lf.ascent[kind] = (f32(asc) * sc) / dpi_scale
		}
		break
	}
	return lf
}

// 初始化 HiDPI 字体图集并预烘焙 ASCII 常用字符
create_font_atlas :: proc(renderer: ^sdl3.Renderer, dpi_scale: f32) -> FontAtlas {
	safe_scale := clamp(dpi_scale, 1.0, 3.0)
	sizes := [FontSizeKind]f32{
		.Code  = 14.0,
		.UI    = 13.0,
		.Small = 11.0,
	}

	atlas := FontAtlas{
		renderer      = renderer,
		tex_w         = 2048,
		tex_h         = 2048,
		dpi_scale     = safe_scale,
		pen_x         = 2,
		pen_y         = 2,
		pixel_heights = sizes,
	}

	atlas.mono_font = load_first_font([]string{
		"/System/Library/Fonts/Menlo.ttc",
		"/System/Library/Fonts/SFNSMono.ttf",
		"/System/Library/Fonts/Monaco.ttf",
	}, sizes, safe_scale)

	atlas.cjk_font = load_first_font([]string{
		"/System/Library/Fonts/PingFang.ttc",
		"/System/Library/Fonts/STHeiti Medium.ttc",
		"/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
	}, sizes, safe_scale)

	for kind in FontSizeKind {
		if atlas.mono_font.loaded {
			atlas.line_ascents[kind] = atlas.mono_font.ascent[kind]
		} else if atlas.cjk_font.loaded {
			atlas.line_ascents[kind] = atlas.cjk_font.ascent[kind]
		}
	}

	atlas.texture = sdl3.CreateTexture(renderer, .RGBA32, .STATIC, atlas.tex_w, atlas.tex_h)
	if atlas.texture != nil {
		sdl3.SetTextureBlendMode(atlas.texture, {.BLEND})
		sdl3.SetTextureScaleMode(atlas.texture, .LINEAR)
		// 清空图集初始透明像素
		empty := make([]u8, int(atlas.tex_w) * int(atlas.tex_h) * 4, context.temp_allocator)
		sdl3.UpdateTexture(atlas.texture, nil, raw_data(empty), atlas.tex_w * 4)
	}

	// 预烘焙常用 ASCII 字符
	for kind in FontSizeKind {
		for ch := rune(32); ch <= 126; ch += 1 {
			get_or_bake_glyph(&atlas, ch, kind)
		}
	}
	return atlas
}

// 销毁字体图集并释放系统字体内存
destroy_font_atlas :: proc(atlas: ^FontAtlas) {
	if atlas.texture != nil do sdl3.DestroyTexture(atlas.texture)
	if atlas.mono_font.loaded do delete(atlas.mono_font.data)
	if atlas.cjk_font.loaded do delete(atlas.cjk_font.data)
	delete(atlas.glyphs)
}

// 为给定码点挑选包含该字形的字体（主等宽字体优先，缺失则切回 CJK 字体）
pick_font_for_rune :: proc(atlas: ^FontAtlas, r: rune) -> (^LoadedFont, c.int) {
	if atlas.mono_font.loaded {
		gi := stbtt.FindGlyphIndex(&atlas.mono_font.info, r)
		if gi != 0 do return &atlas.mono_font, gi
	}
	if atlas.cjk_font.loaded {
		gi := stbtt.FindGlyphIndex(&atlas.cjk_font.info, r)
		if gi != 0 do return &atlas.cjk_font, gi
	}
	if atlas.mono_font.loaded do return &atlas.mono_font, 0
	return &atlas.cjk_font, 0
}

// 获取或按需光栅化并上传指定字符到 GPU 图集
get_or_bake_glyph :: proc(atlas: ^FontAtlas, r: rune, size: FontSizeKind) -> GlyphInfo {
	key := GlyphKey{r = r, size = size}
	if cached, ok := atlas.glyphs[key]; ok {
		return cached
	}

	// 制表符统一按 2 个空格宽度展开测量
	if r == '\t' {
		sp := get_or_bake_glyph(atlas, ' ', size)
		tab_g := GlyphInfo{advance = sp.advance * 2.0}
		atlas.glyphs[key] = tab_g
		return tab_g
	}

	lf, glyph_idx := pick_font_for_rune(atlas, r)
	if lf == nil || !lf.loaded {
		return GlyphInfo{advance = 8.0}
	}

	sc := lf.scale[size]
	adv_raw, lsb_raw: c.int
	stbtt.GetGlyphHMetrics(&lf.info, glyph_idx, &adv_raw, &lsb_raw)
	advance := (f32(adv_raw) * sc) / atlas.dpi_scale

	x0, y0, x1, y1: c.int
	stbtt.GetGlyphBitmapBox(&lf.info, glyph_idx, sc, sc, &x0, &y0, &x1, &y1)
	bw := x1 - x0
	bh := y1 - y0

	g := GlyphInfo{
		advance = advance,
	}

	if bw > 0 && bh > 0 && atlas.texture != nil {
		// 货架换行打包
		if atlas.pen_x + bw + 2 >= atlas.tex_w {
			atlas.pen_x = 2
			atlas.pen_y += atlas.shelf_h + 2
			atlas.shelf_h = 0
		}
		if atlas.pen_y + bh + 2 < atlas.tex_h {
			gray := make([]u8, int(bw * bh), context.temp_allocator)
			stbtt.MakeGlyphBitmap(&lf.info, raw_data(gray), bw, bh, bw, sc, sc, glyph_idx)

			rgba := make([]u8, int(bw * bh) * 4, context.temp_allocator)
			for i := 0; i < int(bw * bh); i += 1 {
				rgba[i * 4 + 0] = 255
				rgba[i * 4 + 1] = 255
				rgba[i * 4 + 2] = 255
				rgba[i * 4 + 3] = gray[i]
			}

			rect := sdl3.Rect{x = atlas.pen_x, y = atlas.pen_y, w = bw, h = bh}
			sdl3.UpdateTexture(atlas.texture, &rect, raw_data(rgba), bw * 4)

			g.u0 = f32(atlas.pen_x)
			g.v0 = f32(atlas.pen_y)
			g.u1 = f32(bw)
			g.v1 = f32(bh)
			g.w = f32(bw) / atlas.dpi_scale
			g.h = f32(bh) / atlas.dpi_scale
			g.xoff = f32(x0) / atlas.dpi_scale
			g.yoff = f32(y0) / atlas.dpi_scale

			atlas.pen_x += bw + 2
			if bh > atlas.shelf_h do atlas.shelf_h = bh
		}
	}

	atlas.glyphs[key] = g
	return g
}

// 测量整段 UTF-8 文本在指定字号下的逻辑像素宽度
measure_text_width :: proc(atlas: ^FontAtlas, text: string, size: FontSizeKind) -> f32 {
	w: f32 = 0
	for r in text {
		g := get_or_bake_glyph(atlas, r, size)
		w += g.advance
	}
	return w
}

// 根据单行内的局部像素 X 坐标反算最近的 UTF-8 字节偏移（用于鼠标点选与拖选）
find_byte_offset_at_x :: proc(atlas: ^FontAtlas, line_text: string, target_x: f32, size: FontSizeKind) -> int {
	if target_x <= 0 || len(line_text) == 0 do return 0
	cur_x: f32 = 0
	pos := 0
	for pos < len(line_text) {
		r, width := utf8.decode_rune_in_string(line_text[pos:])
		if width <= 0 do width = 1
		g := get_or_bake_glyph(atlas, r, size)
		mid := cur_x + g.advance * 0.5
		if target_x < mid do return pos
		cur_x += g.advance
		pos += width
	}
	return len(line_text)
}

// 绘制单色文本并返回绘制后的 X 终点
draw_text :: proc(atlas: ^FontAtlas, text: string, x, y: f32, size: FontSizeKind, col: Color) -> f32 {
	if atlas.texture == nil || len(text) == 0 do return x
	sdl3.SetTextureColorMod(atlas.texture, col.r, col.g, col.b)
	sdl3.SetTextureAlphaMod(atlas.texture, col.a)

	cur_x := x
	baseline := y + atlas.line_ascents[size] + 3.0
	if size == .Code {
		baseline = y + atlas.line_ascents[.Code] + 4.0
	}

	for r in text {
		g := get_or_bake_glyph(atlas, r, size)
		if g.w > 0 && g.h > 0 {
			src := sdl3.FRect{x = g.u0, y = g.v0, w = g.u1, h = g.v1}
			dst := sdl3.FRect{
				x = cur_x + g.xoff,
				y = baseline + g.yoff,
				w = g.w,
				h = g.h,
			}
			sdl3.RenderTexture(atlas.renderer, atlas.texture, &src, &dst)
		}
		cur_x += g.advance
	}
	return cur_x
}

// 绘制带有树形高亮片段的一行代码（支持 UTF-8 字节区间着色）
draw_highlighted_line :: proc(
	atlas: ^FontAtlas,
	line_text: string,
	line_start_byte: int,
	spans: []engine.HighlightSpan,
	x, y: f32,
) {
	if len(line_text) == 0 do return
	pos := 0
	cur_x := x
	baseline := y + atlas.line_ascents[.Code] + 4.0
	span_cursor := 0

	for pos < len(line_text) {
		r, width := utf8.decode_rune_in_string(line_text[pos:])
		if width <= 0 do width = 1
		abs_byte := line_start_byte + pos

		// 前进高亮片段游标（要求 spans 按起始偏移大致有序）
		for span_cursor < len(spans) && spans[span_cursor].end <= abs_byte {
			span_cursor += 1
		}

		kind := engine.TokenKind.Normal
		// 检查覆盖当前字节的最具体（最晚/最小）匹配片段
		for i := span_cursor; i < len(spans); i += 1 {
			sp := spans[i]
			if sp.start > abs_byte do break
			if abs_byte >= sp.start && abs_byte < sp.end {
				kind = sp.kind
			}
		}

		col := token_color(kind)
		g := get_or_bake_glyph(atlas, r, .Code)
		if g.w > 0 && g.h > 0 && atlas.texture != nil {
			sdl3.SetTextureColorMod(atlas.texture, col.r, col.g, col.b)
			sdl3.SetTextureAlphaMod(atlas.texture, col.a)
			src := sdl3.FRect{x = g.u0, y = g.v0, w = g.u1, h = g.v1}
			dst := sdl3.FRect{
				x = cur_x + g.xoff,
				y = baseline + g.yoff,
				w = g.w,
				h = g.h,
			}
			sdl3.RenderTexture(atlas.renderer, atlas.texture, &src, &dst)
		}
		cur_x += g.advance
		pos += width
	}
}
