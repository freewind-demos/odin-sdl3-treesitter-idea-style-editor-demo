#!/usr/bin/env bash
# 编译 Tree-sitter 核心、四种语言解析器与 C 桥接层为静态库 build/libtree_sitter_bundle.a

set -euo pipefail

# 定位项目根目录
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
OBJ_DIR="$BUILD_DIR/ts_objs"

mkdir -p "$OBJ_DIR"

# 编译 Tree-sitter 核心运行时
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/core/include" -I"$ROOT_DIR/third_party/tree_sitter/core/src" \
  -c "$ROOT_DIR/third_party/tree_sitter/core/src/lib.c" -o "$OBJ_DIR/ts_core.o"

# 编译 TypeScript 解析器与外部扫描器
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/typescript" \
  -c "$ROOT_DIR/third_party/tree_sitter/typescript/parser.c" -o "$OBJ_DIR/ts_typescript_parser.o"
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/typescript" \
  -c "$ROOT_DIR/third_party/tree_sitter/typescript/scanner.c" -o "$OBJ_DIR/ts_typescript_scanner.o"

# 编译 Python 解析器与外部扫描器
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/python" \
  -c "$ROOT_DIR/third_party/tree_sitter/python/parser.c" -o "$OBJ_DIR/ts_python_parser.o"
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/python" \
  -c "$ROOT_DIR/third_party/tree_sitter/python/scanner.c" -o "$OBJ_DIR/ts_python_scanner.o"

# 编译 Rust 解析器与外部扫描器
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/rust" \
  -c "$ROOT_DIR/third_party/tree_sitter/rust/parser.c" -o "$OBJ_DIR/ts_rust_parser.o"
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/rust" \
  -c "$ROOT_DIR/third_party/tree_sitter/rust/scanner.c" -o "$OBJ_DIR/ts_rust_scanner.o"

# 编译 Go 解析器
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/go" \
  -c "$ROOT_DIR/third_party/tree_sitter/go/parser.c" -o "$OBJ_DIR/ts_go_parser.o"

# 编译 Odin 专用 C 桥接层
cc -O2 -std=c11 -I"$ROOT_DIR/third_party/tree_sitter/core/include" \
  -c "$ROOT_DIR/third_party/ts_shim.c" -o "$OBJ_DIR/ts_shim.o"

# 打包为单一静态库供 Odin foreign import 链接
ar rcs "$BUILD_DIR/libtree_sitter_bundle.a" "$OBJ_DIR"/*.o
echo "Built $BUILD_DIR/libtree_sitter_bundle.a"
