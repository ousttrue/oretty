#!/bin/sh
# 同じ回のテストのジョブ（名前が test で始まる）がすべて通るまで待つ。落ちたら失敗で終わる。
#   tools/ci_wait_tests.sh <ジョブの数>
# 要るもの: gh（GH_TOKEN）。GitHub Actions の中で動かす
set -eu

want=${1:?ジョブの数を指定してください}
for _ in $(seq 120); do
    # 1行に1つ。終わっていなければ null
    if results=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT/jobs" \
        --jq '.jobs[] | select(.name | startswith("test")) | .conclusion // "null"'); then
        passed=$(printf '%s\n' "$results" | grep -cx success || true)
        ended=$(printf '%s\n' "$results" | grep -cvx -e null -e '' || true)
        if [ "$passed" -eq "$want" ]; then exit 0; fi
        if [ "$ended" -gt "$passed" ]; then
            echo "テストが通らなかったので、公開しません" >&2
            exit 1
        fi
    fi
    sleep 10
done
echo "テストが終わりません" >&2
exit 1
