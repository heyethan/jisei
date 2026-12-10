#!/bin/bash
# Leak guard. --images: fail if a tracked image is not on the hash allowlist (CI-safe).
# --domains: fail if any tracked file or staged change contains a line from the private list
#            at ~/.config/jisei/private-domains.txt (local only; the list is never in the repo).
# --history: like --domains but scans every commit (run before making the repo public).
set -u
cd "$(git rev-parse --show-toplevel)"
fail=0
PRIVATE="${JISEI_PRIVATE_LIST:-$HOME/.config/jisei/private-domains.txt}"
images() {
  git ls-files -z | while IFS= read -r -d '' f; do
    case "$f" in *.png|*.jpg|*.jpeg|*.gif|*.tif|*.tiff|*.icns|*.pdf) h=$(shasum -a 256 "$f" | cut -d' ' -f1)
      grep -q "^$h" Tools/image-allowlist.txt || { echo "NOT ALLOWLISTED: $f"; echo x >&2; } ;; esac
  done 2>&1 | grep -q . && return 1 || return 0
}
UPSTREAM=34774c4
sensitive_list() {
  # private entries that are NOT already public in upstream SelfControl at $UPSTREAM
  out=$(mktemp)
  while IFS= read -r d; do
    [ -z "$d" ] && continue
    git grep -q -i -F -e "$d" "$UPSTREAM" 2>/dev/null || echo "$d" >> "$out"
  done < "$PRIVATE"
  echo "$out"
}
domains() {
  [ -s "$PRIVATE" ] || { echo "no private list at $PRIVATE; skipping domain scan"; return 0; }
  L=$(sensitive_list); trap 'rm -f "$L"' RETURN
  [ -s "$L" ] || { echo "no personal-only domains to guard"; return 0; }
  if [ "${1:-}" = "history" ]; then
    git log --all -p | grep -i -F -f "$L" -q && return 1 || return 0
  fi
  git ls-files -z | xargs -0 grep -I -l -i -F -f "$L" 2>/dev/null | grep -q . && return 1
  git diff --cached -U0 | grep '^+' | grep -i -F -f "$L" -q && return 1
  return 0
}
case "${1:-}" in
  --images)  images  || { echo "image allowlist check FAILED"; exit 1; } ;;
  --domains) domains || { echo "private domain found in tracked/staged files (not printing it)"; exit 1; } ;;
  --history) domains history || { echo "private domain found in git history (not printing it)"; exit 1; } ;;
  *) echo "usage: $0 --images|--domains|--history"; exit 2 ;;
esac
echo ok
