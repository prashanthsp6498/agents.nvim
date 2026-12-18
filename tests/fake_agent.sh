#!/bin/sh
# A stand-in for a CLI coding agent, driven by lines on stdin:
#   work        print a burst of output, then go quiet (idle detector)
#   hook EVENT  call bin/agents-notify EVENT (hook detector)
#   osc TEXT    emit an OSC 9 desktop notification with TEXT
#   osc777 TEXT emit an OSC 777 notification with TEXT
#   bell        ring the terminal bell
#   exit N      exit with code N
# anything else is echoed back as "got: <line>".
ROOT=${AGENTS_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
echo "fake agent ready (id=$AGENTS_NVIM_ID)"
while IFS= read -r line; do
  set -- $line
  case "$1" in
    work)
      i=0
      while [ $i -lt 20 ]; do
        echo "working on step $i ......................................."
        i=$((i + 1))
      done
      ;;
    hook) "$ROOT/bin/agents-notify" "$2" ;;
    osc) shift; printf '\033]9;%s\007' "$*" ;;
    osc777) shift; printf '\033]777;notify;fake;%s\033\\' "$*" ;;
    bell) printf '\007' ;;
    exit) exit "${2:-0}" ;;
    *) echo "got: $line" ;;
  esac
done
