#!/bin/bash

HOOK_TYPE="$1"

case "$HOOK_TYPE" in
  stop)
    #notify-send 'Claude Code' 'Task completed ❇️'
    paplay ~/.claude/hooks/Cloud.wav
    ;;
  stop-failure)
    # A turn that ended on an API error, after the CLI's own retries gave up.
    # A subagent's failure is skipped: the main turn carries on without it.
    [ -n "$(jq -r '.agent_id // empty' 2>/dev/null)" ] && exit 0
    # Drop a Failure.wav beside this script to replace the system sound.
    sound=~/.claude/hooks/Failure.wav
    [ -f "$sound" ] || sound=/usr/share/sounds/freedesktop/stereo/dialog-error.oga
    paplay "$sound"
    ;;
  notification)
    #notify-send 'Claude Code' 'Action required ⚡'
    paplay ~/.claude/hooks/Polite.wav
    ;;
  *)
    #notify-send 'Claude Code' 'Event occurred'
    paplay /usr/share/sounds/freedesktop/stereo/dialog-information.oga
    ;;
esac