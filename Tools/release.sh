#!/bin/bash
# Build Jisei (app + CLI + helper) in Release, zip it, tag v<version> and publish a GitHub release marked latest.
# Usage: Tools/release.sh 0.1.0      (run from a clean checkout of the default branch)
set -euo pipefail
v="${1:?usage: Tools/release.sh <version>}"
cd "$(dirname "$0")/.."

[ -z "$(git status --porcelain)" ] || { echo "working tree not clean"; exit 1; }
grep -q "^## \[$v\]" CHANGELOG.md || { echo "CHANGELOG.md has no [$v] section"; exit 1; }
grep -q "MARKETING_VERSION: \"$v\"" project.yml || { echo "project.yml MARKETING_VERSION is not $v"; exit 1; }

swift test
Tools/leak-guard.sh --images && Tools/leak-guard.sh --domains

swift build -c release
xcodegen >/dev/null
xcodebuild -scheme Jisei -configuration Release -derivedDataPath .build/xcode build | tail -1

out=".build/release-$v"; rm -rf "$out"; mkdir -p "$out/Jisei-$v"
ditto .build/xcode/Build/Products/Release/Jisei.app "$out/Jisei-$v/Jisei.app"
cp .build/release/jisei .build/release/jiseid "$out/Jisei-$v/"
ditto -c -k --keepParent "$out/Jisei-$v" "$out/Jisei-$v.zip"

# notes = this version's CHANGELOG section
awk -v v="$v" '$0 ~ "^## \\[" v "\\]" {f=1; next} /^## \[/ {f=0} f' CHANGELOG.md > "$out/notes.md"

git tag -a "v$v" -m "Jisei $v"
git push origin "v$v"
# --repo: with an `upstream` remote, gh would otherwise target SelfControl
repo=$(git remote get-url origin | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')
gh release create "v$v" "$out/Jisei-$v.zip" --repo "$repo" --title "Jisei $v" --notes-file "$out/notes.md" --latest
echo "released v$v"
