#!/bin/bash
# All CI checkouts must include both histories. Release additionally requires live main.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$GITHUB_REPOSITORY" = "lynliu1982-oss/ar-pet-demo"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
for base in 78a7a176ea6aa0f5a6a2b3f3f26880c224495cec b4eab2893033f69da51f5484bfb081dcc580fc1d; do
    git merge-base --is-ancestor "$base" HEAD || {
        echo "::error::AR Pet lineage missing $base"
        exit 1
    }
done
for part in 1 2 3; do test -s "Assets-part$part.zip"; done
for source in VoiceUtterance PetNavigation PetCompanionPolicy PetFetchPolicy PetMotionBank ClassicMode; do
    test -s "Sources/$source.swift"
done

if [[ "${1:-}" = release ]]; then
    test "$GITHUB_REF" = refs/heads/main
    test "$GITHUB_EVENT_NAME" = workflow_dispatch
    test "$(git remote get-url origin)" = "https://github.com/$GITHUB_REPOSITORY"
    main=$(GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code origin refs/heads/main | cut -f1)
    if [[ "$main" != "$GITHUB_SHA" ]]; then
        echo "::error::The reviewed main revision has changed. Re-run on current main."
        exit 1
    fi
fi
echo "AR Pet verified source $GITHUB_SHA"
