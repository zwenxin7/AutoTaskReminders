#!/bin/bash
set -e

echo "=== TaskReminder Test Runner ==="

cd "$(dirname "$0")"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"

if ! swift build --disable-sandbox; then
    echo "BUILD FAILED"
    exit 1
fi

echo "Build OK. Running tests..."
echo ""

swift test --disable-sandbox

echo ""
echo "ALL TESTS PASSED"
echo "See TEST_CHECKLIST.md for manual QA steps."
