#!/bin/bash
set -euo pipefail
picker_check_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
picker_source_root="$(cd "$picker_check_dir/../.." && pwd)"
picker_build_dir="$(mktemp -d "${TMPDIR:-/tmp}/taskreminder-picker-check.XXXXXX")"
trap 'rm -rf "$picker_build_dir"' EXIT
xcrun swiftc "$picker_source_root/Components/HoverWheelPicker.swift" "$picker_check_dir/native-check/main.swift" -o "$picker_build_dir/check"
"$picker_build_dir/check"
