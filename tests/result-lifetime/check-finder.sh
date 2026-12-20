#!/bin/sh
set -eu
if [ "$#" -lt 2 ]; then
    echo "usage: $0 sender.log folder [...]" >&2
    exit 2
fi
log=$1
shift

fail() {
    echo "FAIL $1 ($log)" >&2
    exit 1
}

hash=$(sed -En 's/^.* created=product#1 bytes=[0-9]+ sha256=([0-9a-f]{64})$/\1/p' "$log")
[ -n "$hash" ] || fail "最初の生成結果のハッシュがありません"
[ "$(grep -c ' created=product#' "$log")" -eq 1 ] || fail "結果が再生成されています"
[ "$(grep -c ' end=product#1 operation=1$' "$log")" -eq "$#" ] || fail "コピーの受け付け件数が一致しません"
grep -q ' transfers (waiting: 0, writing: 0)$' "$log" || fail "転送の完了を確認できません"
grep -q ' quit$' "$log" || fail "正常終了を確認できません"

for folder in "$@"; do
    file="$folder/index.html"
    [ -f "$file" ] && [ ! -L "$file" ] || fail "通常ファイルがありません: $file"
    printf '%s  %s\n' "$hash" "$file" | shasum -a 256 -c -
done
echo "PASS Finder $# 件"
