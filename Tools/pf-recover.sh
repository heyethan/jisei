#!/bin/bash
# Jisei test recovery (D8). Run as root. Flushes every pf anchor whose name contains "jisei"
# and releases any pf enable-token a Jisei test saved under /var/run/jisei-test-pf-token.*.
# Safe to run when nothing is loaded. Never runs `pfctl -d` or `-F states`.
set -u
pfctl -s Anchors -v 2>/dev/null | sed 's/^ *//' | grep -E 'jisei' | while read -r a; do
  pfctl -a "$a" -F all 2>/dev/null && echo "flushed $a"
done
for f in /var/run/jisei-test-pf-token.*; do
  [ -f "$f" ] || continue
  pfctl -X "$(cat "$f")" 2>/dev/null && echo "released token $(basename "$f")"
  rm -f "$f"
done
exit 0
