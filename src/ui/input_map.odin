// src/ui/input_map.odin
// SDL3 物理 Scancode 与修饰键转换到核心 PhysicalKey / ModifierSet

package ui

import "../engine"
import sdl3 "vendor:sdl3"

// 将 SDL3 按键修饰位转换为平台无关的 ModifierSet
sdl_keymod_to_modifiers :: proc(mod: sdl3.Keymod) -> engine.ModifierSet {
	out := engine.ModifierSet{}
	if (.LCTRL in mod) || (.RCTRL in mod)   do out += {.Ctrl}
	if (.LALT in mod) || (.RALT in mod)     do out += {.Alt}
	if (.LSHIFT in mod) || (.RSHIFT in mod) do out += {.Shift}
	if (.LGUI in mod) || (.RGUI in mod)     do out += {.Meta}
	return out
}

// 判断一个 SDL Scancode 是否是纯修饰键（录制快捷键时需忽略单独按下的修饰键）
is_modifier_scancode :: proc(sc: sdl3.Scancode) -> bool {
	#partial switch sc {
	case .LCTRL, .RCTRL, .LSHIFT, .RSHIFT, .LALT, .RALT, .LGUI, .RGUI, .CAPSLOCK, .MODE:
		return true
	}
	return false
}

// 将 SDL3 物理扫描码映射为核心引擎 PhysicalKey（保证 Option+Y 等组合不被字符变形干扰）
sdl_scancode_to_physical_key :: proc(sc: sdl3.Scancode) -> engine.PhysicalKey {
	#partial switch sc {
	case .ESCAPE:       return .Escape
	case .RETURN, .KP_ENTER: return .Return
	case .TAB:          return .Tab
	case .BACKSPACE:    return .Backspace
	case .DELETE:       return .Delete
	case .SPACE:        return .Space
	case .LEFT:         return .Left
	case .RIGHT:        return .Right
	case .UP:           return .Up
	case .DOWN:         return .Down
	case .HOME:         return .Home
	case .END:          return .End
	case .PAGEUP:       return .PageUp
	case .PAGEDOWN:     return .PageDown
	case .SLASH:        return .Slash
	case .BACKSLASH:    return .Backslash
	case .LEFTBRACKET:  return .LeftBracket
	case .RIGHTBRACKET: return .RightBracket
	case .SEMICOLON:    return .Semicolon
	case .APOSTROPHE:   return .Apostrophe
	case .COMMA:        return .Comma
	case .PERIOD:       return .Period
	case .MINUS:        return .Minus
	case .EQUALS:       return .Equals
	case .GRAVE:        return .Grave
	case .F1:  return .F1
	case .F2:  return .F2
	case .F3:  return .F3
	case .F4:  return .F4
	case .F5:  return .F5
	case .F6:  return .F6
	case .F7:  return .F7
	case .F8:  return .F8
	case .F9:  return .F9
	case .F10: return .F10
	case .F11: return .F11
	case .F12: return .F12
	case .A: return .A
	case .B: return .B
	case .C: return .C
	case .D: return .D
	case .E: return .E
	case .F: return .F
	case .G: return .G
	case .H: return .H
	case .I: return .I
	case .J: return .J
	case .K: return .K
	case .L: return .L
	case .M: return .M
	case .N: return .N
	case .O: return .O
	case .P: return .P
	case .Q: return .Q
	case .R: return .R
	case .S: return .S
	case .T: return .T
	case .U: return .U
	case .V: return .V
	case .W: return .W
	case .X: return .X
	case .Y: return .Y
	case .Z: return .Z
	case ._0: return .Digit0
	case ._1: return .Digit1
	case ._2: return .Digit2
	case ._3: return .Digit3
	case ._4: return .Digit4
	case ._5: return .Digit5
	case ._6: return .Digit6
	case ._7: return .Digit7
	case ._8: return .Digit8
	case ._9: return .Digit9
	}
	return .None
}
