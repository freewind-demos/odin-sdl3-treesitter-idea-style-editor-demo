#!/usr/bin/env bash
# 一键构建 Tree-sitter 静态库与 Odin GUI 可执行程序并启动应用

set -euo pipefail

# 定位项目根目录
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# 若静态库尚未编译则先执行 Tree-sitter 编译脚本
if [ ! -f "$ROOT_DIR/build/libtree_sitter_bundle.a" ]; then
  bash "$ROOT_DIR/scripts/build_treesitter.sh"
fi

# 构建桌面 GUI 二进制并启动运行
odin build src -out:build/odin-sdl3-idea-editor -extra-linker-flags:"-L/usr/local/lib"
exec "$ROOT_DIR/build/odin-sdl3-idea-editor"
