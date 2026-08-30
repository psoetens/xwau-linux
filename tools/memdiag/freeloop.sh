#!/bin/bash
SP="$(cd "$(dirname "$0")" && pwd)"
t0=$(date +%s); : > "$HOME/xwa-freeruns.log"
while :; do pid=$(ps -eo pid,comm | awk 'tolower($2) ~ /xwingalliance/ {print $1; exit}')
  [ -n "$pid" ] && echo "t=$(( $(date +%s)-t0 )) $(python3 "$SP/freeruns.py" "$pid" 2>/dev/null | tr '\n' ' ')" >> "$HOME/xwa-freeruns.log"
  sleep 5; done
