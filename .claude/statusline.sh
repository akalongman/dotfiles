#!/bin/bash
# Claude Code exports the terminal size in COLUMNS; the script's stdout is a
# pipe, so tput cannot ask. Read before any child runs, because bash may
# rewrite the variable once one exits.
TERM_COLS=${COLUMNS:-}
input=$(cat)

#echo "$input" | jq '.' > /tmp/claude-statusline-dump.json

MODEL=$(echo "$input" | jq -r '.model.display_name')
DIR=$(echo "$input" | jq -r '.workspace.current_dir')
COST=$(echo "$input" | jq -r '.cost.total_cost_usd // 0')
PCT=$(echo "$input" | jq -r '(.context_window.used_percentage // 0) | round')
DURATION_MS=$(echo "$input" | jq -r '.cost.total_duration_ms // 0')
OUTPUT_STYLE=$(echo "$input" | jq -r '.output_style.name')
EFFORT=$(echo "$input" | jq -r '.effort.level // empty')
RL_5H=$(echo "$input" | jq -r '(.rate_limits.five_hour.used_percentage // empty) | round')
RL_7D=$(echo "$input" | jq -r '(.rate_limits.seven_day.used_percentage // empty) | round')
RL_5H_RESET=$(echo "$input" | jq -r '.rate_limits.five_hour.resets_at // empty')
RL_7D_RESET=$(echo "$input" | jq -r '.rate_limits.seven_day.resets_at // empty')
SESSION_ID=$(echo "$input" | jq -r '.session_id // empty')
TRANSCRIPT=$(echo "$input" | jq -r '.transcript_path // empty')
REMOTE=$(git -C "$DIR" remote get-url origin 2>/dev/null)
REMOTE=$(echo "$REMOTE" \
    | sed 's|git@\([^:]*\):|https://\1/|' \
    | sed 's|ssh://git@\([^/]*\)/|https://\1/|' \
    | sed 's|\.git$||')
REPO_ICON=""
REPO_PATH=""
if [ -n "$REMOTE" ]; then
    REPO_PATH=${REMOTE#https://*/}
    REPO_HOST=${REMOTE#https://}
    REPO_HOST=${REPO_HOST%%/*}

    # Self-hosted support: add an instance domain to the matching list. An entry
    # matches that exact host and any subdomain of it (so "mycorp.io" covers
    # "git.mycorp.io"). Hosts literally containing github/gitlab/bitbucket are
    # auto-detected and need not be listed. Machine and client specific hosts
    # stay out of the public dotfiles: the optional overlay file below appends
    # them (e.g. GITLAB_HOSTS+=(git.mycorp.io)).
    GITHUB_HOSTS=(github.com)
    GITLAB_HOSTS=(gitlab.com)
    BITBUCKET_HOSTS=(bitbucket.org)
    [ -f "$HOME/.claude/statusline-hosts.sh" ] && source "$HOME/.claude/statusline-hosts.sh"

    host_matches() {
        local host="$1"; shift
        local pattern
        for pattern in "$@"; do
            [ "$host" = "$pattern" ] && return 0
            [ "${host%."$pattern"}" != "$host" ] && return 0
        done
        return 1
    }

    # Emoji icons; their color is intrinsic (ANSI cannot recolor an emoji glyph).
    if   [[ $REPO_HOST == *github* ]]    || host_matches "$REPO_HOST" "${GITHUB_HOSTS[@]}";    then REPO_ICON='🐙'
    elif [[ $REPO_HOST == *gitlab* ]]    || host_matches "$REPO_HOST" "${GITLAB_HOSTS[@]}";    then REPO_ICON='🦊'
    elif [[ $REPO_HOST == *bitbucket* ]] || host_matches "$REPO_HOST" "${BITBUCKET_HOSTS[@]}"; then REPO_ICON='🪣'
    else REPO_ICON='🔗'
    fi
fi

IN_REPO=0
IN_WORKTREE=0
BRANCH_NAME=""
WT_NAME=""
if git -C "$DIR" rev-parse --git-dir > /dev/null 2>&1; then
    IN_REPO=1
    BRANCH_NAME=$(git -C "$DIR" branch --show-current 2>/dev/null)

    # A linked worktree keeps its per-worktree git dir under <common>/worktrees/<name>,
    # so when the canonicalized git dir differs from the common dir we are in one (and
    # the main checkout stays silent). Both are canonicalized via cd + pwd -P because
    # --git-common-dir can come back relative to the working dir.
    GIT_DIR_ABS=$(cd "$(git -C "$DIR" rev-parse --absolute-git-dir 2>/dev/null)" 2>/dev/null && pwd -P)
    COMMON_DIR_ABS=$(cd "$DIR" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)
    if [ -n "$GIT_DIR_ABS" ] && [ "$GIT_DIR_ABS" != "$COMMON_DIR_ABS" ]; then
        IN_WORKTREE=1
        # Shown even when it equals the branch (the usual --worktree case): the
        # name confirms which directory the session sits in, which 🌿 does not.
        WT_NAME=$(basename "$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)")
    fi
fi

# The plan or OpenSpec change the session works on. The helper prints one
# line, "kind<TAB>name<TAB>path<TAB>stage" with the stage possibly empty, or
# nothing. A failed or timed-out run, more than one line, an unknown kind, a
# name or path outside the helper's character set, or a stage holding a
# control character all mean no subject. The fields are data: they reach
# the terminal through printf %s only, never through echo -e.
WORK_KIND="" WORK_NAME="" WORK_PATH="" WORK_STAGE=""
if [ -x "$HOME/.claude/statusline-work.sh" ] \
    && WORK_LINE=$(timeout 3 "$HOME/.claude/statusline-work.sh" "$SESSION_ID" "$TRANSCRIPT" "$DIR" 2>/dev/null) \
    && [[ $WORK_LINE != *$'\n'* ]]; then
    IFS=$'\t' read -r WORK_KIND WORK_NAME WORK_PATH WORK_STAGE <<< "$WORK_LINE"
fi
# Glob ranges are ASCII (globasciiranges), where a regex range follows the
# locale's collation and lets letters such as é through.
if [[ ( $WORK_KIND != change && $WORK_KIND != plan ) \
    || -z $WORK_NAME || $WORK_NAME == *[!A-Za-z0-9/._~\ -]* \
    || -z $WORK_PATH || $WORK_PATH == *[!A-Za-z0-9/._~\ -]* \
    || $WORK_STAGE == *[[:cntrl:]]* ]]; then
    WORK_KIND="" WORK_NAME="" WORK_PATH="" WORK_STAGE=""
fi

CYAN='\033[36m'; GREEN='\033[32m'; YELLOW='\033[33m'; RED='\033[31m'; MAGENTA='\033[35m'; BLUE='\033[34m'; DIM='\033[2m'; RESET='\033[0m'

# Account badge, always shown. Reads the active slot's cached identity so a
# /login in the wrong terminal is visible immediately (R6 in the multi-account
# design). CLAUDE_CONFIG_DIR is exported by the claude<N> wrappers; unset means
# the default slot, whose state file is the legacy ~/.claude.json (a config
# dir relocates it to $CLAUDE_CONFIG_DIR/.claude.json). Color marks the slot
# by the config dir's name: ~/.claude green, ~/.claude2 magenta, ~/.claude3
# blue, ~/.claude4 cyan, anything else yellow so an unexpected dir stands
# out. The badge shows the full address: accounts can share a local part
# across domains. The slot tag after the badge, "[👤 <address>][4]", names the
# slot by number, derived the way claude-slot-status derives it: ~/.claudeN is
# N, ~/.claude or no config dir is 1, and any other dir prints its own name
# there, since it has no number, or "?" when that name holds a character
# outside the set below. The tag keeps the slot colour even while a
# logged-out badge is red, so the pane that needs /login is still named.
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    ACCT_FILE="$CLAUDE_CONFIG_DIR/.claude.json"
    SLOT_BASE="$(basename "$CLAUDE_CONFIG_DIR")"
    case "$SLOT_BASE" in
        .claude)  ACCT_COLOR="$GREEN" ;;
        .claude2) ACCT_COLOR="$MAGENTA" ;;
        .claude3) ACCT_COLOR="$BLUE" ;;
        .claude4) ACCT_COLOR="$CYAN" ;;
        *)        ACCT_COLOR="$YELLOW" ;;
    esac
    case "$SLOT_BASE" in
        .claude)       SLOT_TAG=1 ;;
        .claude[0-9]*) SLOT_TAG="${SLOT_BASE#.claude}" ;;
        *)             SLOT_TAG="$SLOT_BASE" ;;
    esac
else
    ACCT_FILE="$HOME/.claude.json"
    ACCT_COLOR="$GREEN"
    SLOT_TAG=1
fi
# The tag reaches the terminal through echo -e, so a name that could carry an
# escape sequence or a newline is replaced rather than printed. ASCII ranges,
# as for the work row above.
[[ $SLOT_TAG == *[!A-Za-z0-9._~\ -]* ]] && SLOT_TAG='?'
ACCT_EMAIL=$(jq -r '.oauthAccount.emailAddress // empty' "$ACCT_FILE" 2>/dev/null)
if [ -n "$ACCT_EMAIL" ]; then
    ACCT_BADGE="[👤 ${ACCT_EMAIL}]"
    BADGE_COLOR="$ACCT_COLOR"
else
    ACCT_BADGE="[👤 not logged in]"
    BADGE_COLOR="$RED"
fi
ACCT_TEXT="${ACCT_BADGE}[${SLOT_TAG}]"
ACCT_SEG="${BADGE_COLOR}${ACCT_BADGE}${RESET}${ACCT_COLOR}[${SLOT_TAG}]${RESET} "

# Pick bar color based on context usage
if [ "$PCT" -ge 90 ]; then BAR_COLOR="$RED"
elif [ "$PCT" -ge 70 ]; then BAR_COLOR="$YELLOW"
else BAR_COLOR="$GREEN"; fi

FILLED=$((PCT / 10)); EMPTY=$((10 - FILLED))
printf -v FILL "%${FILLED}s"; printf -v PAD "%${EMPTY}s"
BAR="${FILL// /█}${PAD// /░}"

# Session wall clock on a unit ladder. Seconds stop carrying information once
# a session has run for an hour, and minutes stop once it has run for a day,
# so each step drops the smallest unit rather than printing 312m or 1874m.
DUR_S=$((DURATION_MS / 1000))
if [ "$DUR_S" -ge 86400 ]; then
    printf -v DURATION '%dd %dh' "$((DUR_S / 86400))" "$(( (DUR_S % 86400) / 3600 ))"
elif [ "$DUR_S" -ge 3600 ]; then
    printf -v DURATION '%dh %dm' "$((DUR_S / 3600))" "$(( (DUR_S % 3600) / 60 ))"
else
    printf -v DURATION '%dm %ds' "$((DUR_S / 60))" "$((DUR_S % 60))"
fi

url_encode_path() {
    local LC_ALL=C string="$1" out='' i char dec hex
    for (( i = 0; i < ${#string}; i++ )); do
        char="${string:i:1}"
        case "$char" in
            [a-zA-Z0-9/._~-]) out+="$char" ;;
            *)
                # & 0xFF guards against bash builds that sign-extend a high byte
                # (e.g. 0xC3 -> -61), which would emit %FFFFFFC3 and corrupt UTF-8.
                printf -v dec '%d' "'$char"
                printf -v hex '%%%02X' "$(( dec & 0xFF ))"
                out+="$hex"
                ;;
        esac
    done
    REPLY="$out"
}

# Cuts from the middle: both ends of a path, a branch or a repo slug carry
# meaning (root and leaf, ticket prefix and topic, owner and name).
shorten() {
    local text="$1" width="$2"
    if [ "${#text}" -le "$width" ]; then
        REPLY="$text"
        return
    fi
    local keep=$(( width > 3 ? width - 3 : 0 ))
    local left=$(( (keep + 1) / 2 ))
    local right=$(( keep / 2 ))
    # ${text: -0} would expand to the whole string, so a zero tail is spelled out.
    if [ "$right" -gt 0 ]; then
        REPLY="${text:0:$left}...${text: -$right}"
    else
        REPLY="${text:0:$left}..."
    fi
}

# Layout of the name rows. Row 1 holds the badge, the model and the path; row 2
# holds the git names and exists only inside a repository. On each row the
# names share whatever the terminal leaves after the fixed parts, so a row
# fills a wide terminal and still fits a narrow one.
LINE_RESERVE=4      # the interface's own margins, plus slack for icon widths
NAME_FLOOR=10       # below this a name says little, so segments collapse first
NAME_MIN=6          # last resort once nothing is left to collapse
FALLBACK_COLS=120   # COLUMNS is absent when Claude Code has no terminal
if ! [[ $TERM_COLS =~ ^[0-9]+$ ]] || [ "$TERM_COLS" -eq 0 ]; then
    TERM_COLS=$FALLBACK_COLS
fi

# fit_names <floor> <fixed cells> <name>...
# Finds the largest common cap under which the names of one row fit, so short
# names stay whole and only the long ones give way. Fails when the floor is
# still too wide. Empty names are skipped; every other one also costs the
# space that separates it from its icon.
fit_names() {
    local floor=$1 avail=$(( TERM_COLS - LINE_RESERVE - $2 )) len total name
    local lens=()
    shift 2
    for name in "$@"; do
        [ -n "$name" ] || continue
        lens+=("${#name}")
        avail=$(( avail - 1 ))
    done
    NAME_CAP=0
    for len in "${lens[@]}"; do
        [ "$len" -gt "$NAME_CAP" ] && NAME_CAP=$len
    done
    while :; do
        total=0
        for len in "${lens[@]}"; do
            total=$(( total + (len < NAME_CAP ? len : NAME_CAP) ))
        done
        [ "$total" -le "$avail" ] && return 0
        [ "$NAME_CAP" -le "$floor" ] && return 1
        NAME_CAP=$(( NAME_CAP - 1 ))
    done
}

# Fixed cells: ${#} counts characters and each icon is two cells wide, hence
# one extra per icon.
DIR_NAME="${DIR/#$HOME/'~'}"
ROW1_FIXED=$(( ${#ACCT_TEXT} + 1 + 1 + ${#MODEL} + 2 + 5 ))    # badge, [model], " | 📁"

# Effort and output style describe how the model answers, so they sit next to it.
MODE_SEG=""
if [ -n "$EFFORT" ]; then
    MODE_SEG+=" | 🧠 ${CYAN}${EFFORT}${RESET}"
    ROW1_FIXED=$(( ROW1_FIXED + 6 + ${#EFFORT} ))
fi
MODE_SEG+=" | 🎨 ${YELLOW}${OUTPUT_STYLE}${RESET}"
ROW1_FIXED=$(( ROW1_FIXED + 6 + ${#OUTPUT_STYLE} ))

# A row that is still too long at the minimum is left for the terminal to clip.
fit_names "$NAME_FLOOR" "$ROW1_FIXED" "$DIR_NAME" \
    || fit_names "$NAME_MIN" "$ROW1_FIXED" "$DIR_NAME"

url_encode_path "$DIR"
DIR_URI="file://$REPLY"

# BEL terminator (\a), not ST (\e\\): Claude Code's status line renderer passes the
# BEL form through to the terminal but drops ST (anthropics/claude-code#26356).
# A link always points at the full target, however short its label was cut.
shorten "$DIR_NAME" "$NAME_CAP"
echo -e "${ACCT_SEG}${CYAN}[$MODEL]${RESET}${MODE_SEG} | 📁 \033]8;;${DIR_URI}\a\033[4m${REPLY}\033[24m\033]8;;\a"

if [ "$IN_REPO" = 1 ]; then
    REPO_NAME="$REPO_PATH"
    ROW2_FIXED=2                                                # "🌿"
    [ "$IN_WORKTREE" = 1 ] && ROW2_FIXED=$(( ROW2_FIXED + 5 ))  # " | 🌳"
    [ -n "$REPO_ICON" ] && ROW2_FIXED=$(( ROW2_FIXED + 5 ))     # "🐙 | " ahead of the branch

    # When the floor does not fit, the repo falls back to its icon (which then
    # carries the link), after that the worktree loses its name, and what
    # remains is cut down to the minimum.
    fit_names "$NAME_FLOOR" "$ROW2_FIXED" "$BRANCH_NAME" "$WT_NAME" "$REPO_NAME" \
        || { REPO_NAME=""; fit_names "$NAME_FLOOR" "$ROW2_FIXED" "$BRANCH_NAME" "$WT_NAME"; } \
        || { WT_NAME=""; fit_names "$NAME_FLOOR" "$ROW2_FIXED" "$BRANCH_NAME"; } \
        || fit_names "$NAME_MIN" "$ROW2_FIXED" "$BRANCH_NAME"

    # The repository leads the row, so the name that identifies the work is
    # the first thing read; the branch and the worktree follow it. The repo
    # link is the row's only OSC 8 link; when its name is cut to the icon, the
    # icon carries the link (anthropics/claude-code#26356 for the BEL form).
    ROW2=""
    if [ -n "$REPO_ICON" ]; then
        if [ -n "$REPO_NAME" ]; then
            shorten "$REPO_NAME" "$NAME_CAP"
            ROW2+="${REPO_ICON} \033]8;;${REMOTE}\a\033[4m${REPLY}\033[24m\033]8;;\a | "
        else
            ROW2+="\033]8;;${REMOTE}\a${REPO_ICON}\033]8;;\a | "
        fi
    fi

    ROW2+="🌿"
    if [ -n "$BRANCH_NAME" ]; then
        shorten "$BRANCH_NAME" "$NAME_CAP"
        ROW2+=" ${REPLY}"
    fi

    if [ "$IN_WORKTREE" = 1 ]; then
        ROW2+=" | 🌳"
        if [ -n "$WT_NAME" ]; then
            shorten "$WT_NAME" "$NAME_CAP"
            ROW2+=" ${REPLY}"
        fi
    fi

    echo -e "$ROW2"
fi

# The work row, "📝 <name>[ · <stage>]", follows the git row inside a
# repository and row 1 elsewhere, and exists only when the session has a
# subject. Its name is the row's only name and its only link. Its fixed
# cells are the icon, 📝 (2), and while the stage is shown " · <stage>";
# the space between the icon and the name is left to fit_names, which
# charges it to every name, as on the other rows. The stage stays only
# while the name fits whole beside it; otherwise the stage is dropped first,
# then the name is cut to fit, down to the floor, and finally down to the
# minimum. The name and the stage reach the terminal through printf %s, so
# no character of either is read as an escape.
if [ -n "$WORK_NAME" ]; then
    WORK_FIXED=2
    [ -n "$WORK_STAGE" ] && WORK_FIXED=$(( WORK_FIXED + 3 + ${#WORK_STAGE} ))
    fit_names "${#WORK_NAME}" "$WORK_FIXED" "$WORK_NAME" \
        || { WORK_STAGE=""; WORK_FIXED=2; fit_names "$NAME_FLOOR" "$WORK_FIXED" "$WORK_NAME"; } \
        || fit_names "$NAME_MIN" "$WORK_FIXED" "$WORK_NAME"

    url_encode_path "$WORK_PATH"
    WORK_URI="file://$REPLY"
    shorten "$WORK_NAME" "$NAME_CAP"
    printf -v WORK_ROW '📝 \033]8;;%s\a\033[4m%s\033[24m\033]8;;\a' "$WORK_URI" "$REPLY"
    if [ -n "$WORK_STAGE" ]; then printf -v WORK_ROW '%s · %s' "$WORK_ROW" "$WORK_STAGE"; fi
    printf '%s\n' "$WORK_ROW"
fi
COST_FMT=$(printf '$%.2f' "$COST")

rl_color() {
    if [ "$1" -ge 90 ]; then printf '%s' "$RED"
    elif [ "$1" -ge 70 ]; then printf '%s' "$YELLOW"
    else printf '%s' "$GREEN"; fi
}

# Per-model weekly windows (a Fable cap today, whatever the server scopes
# later). The status line payload has no such bucket as of 2.1.278, so a helper
# caches them from the usage endpoint out of band and this reads the cache;
# see statusline-usage.sh for why that fetch is throttled. A future CLI that
# ships rate_limits.model_scoped wins, and the helper is never called.
#
# Either source yields four fields: name, percent, reset epoch, and 1 when
# the number is too old to pass off as live. Payload rows are current by
# definition, so they get 0. The helper's percent is "?" when its fetch is
# failing and nothing current is cached.
MODEL_ROWS=$(echo "$input" | jq -r '
    (.rate_limits.model_scoped // [])[]
    | select(.utilization != null)
    | [.display_name, (.utilization | floor), (.resets_at // 0), 0] | @tsv')
if [ -z "$MODEL_ROWS" ] && [ -x "$HOME/.claude/statusline-usage.sh" ]; then
    MODEL_ROWS=$("$HOME/.claude/statusline-usage.sh" read 2>/dev/null)
fi

RL_PARTS=()
while IFS=$'\t' read -r M_NAME M_PCT M_RESET M_STALE; do
    [ -n "$M_NAME" ] || continue
    # Placeholder: shown dim, so an outage reads as unknown rather than as a
    # cap that does not exist.
    if [ "$M_PCT" = "?" ]; then RL_PARTS+=("${M_NAME} ${DIM}?${RESET}"); continue; fi
    [[ $M_PCT =~ ^[0-9]+$ ]] || continue
    # The cache stores an epoch; the payload branch would carry ISO 8601, so
    # anything non-numeric goes through date rather than being trusted as one.
    [[ $M_RESET =~ ^[0-9]+$ ]] || M_RESET=$(date -d "$M_RESET" +%s 2>/dev/null || echo 0)
    M_WHEN=""
    # A scoped week ends when the all-model week does, so the timestamp is
    # printed only when it actually differs and carries information.
    if [ "$M_RESET" != "0" ] && [ "$M_RESET" != "$RL_7D_RESET" ]; then
        printf -v M_WHEN ' (↻ %s)' "$(date -d "@$M_RESET" '+%d %b %H:%M')"
    fi
    # Trailing ~ reads as "about": these windows come from a cache that can
    # only refresh as often as a stingy endpoint allows, and a number nobody
    # can date is worse than one openly marked as approximate.
    M_AGED=""
    [ "${M_STALE:-0}" = "1" ] && M_AGED="~"
    RL_PARTS+=("${M_NAME} $(rl_color "$M_PCT")${M_PCT}%${M_AGED}${RESET}${M_WHEN}")
done <<< "$MODEL_ROWS"

RL_SEG=""
if [ -n "$RL_5H" ] || [ -n "$RL_7D" ] || [ ${#RL_PARTS[@]} -gt 0 ]; then
    if [ -n "$RL_5H" ] || [ -n "$RL_7D" ]; then
        RL_WHEN=""
        if [ -n "$RL_5H_RESET" ]; then
            RL_LEFT=$(( RL_5H_RESET - $(date +%s) ))
            [ "$RL_LEFT" -lt 0 ] && RL_LEFT=0
            printf -v RL_WHEN ' (↻ %dh%02dm)' "$(( RL_LEFT / 3600 ))" "$(( (RL_LEFT % 3600) / 60 ))"
        fi
        RL_7D_WHEN=""
        if [ -n "$RL_7D_RESET" ]; then
            printf -v RL_7D_WHEN ' (↻ %s)' "$(date -d "@$RL_7D_RESET" '+%d %b %H:%M')"
        fi
        # The plan windows lead; scoped model windows follow in server order.
        RL_PARTS=("5h $(rl_color "${RL_5H:-0}")${RL_5H:-0}%${RESET}${RL_WHEN}" \
                  "7d $(rl_color "${RL_7D:-0}")${RL_7D:-0}%${RESET}${RL_7D_WHEN}" \
                  "${RL_PARTS[@]}")
    fi
    RL_JOINED=$(printf ' · %s' "${RL_PARTS[@]}")
    RL_SEG=" 🚦${RL_JOINED# ·} |"
fi

# Prompt cache of the main conversation, one value: the clock time the cached
# prefix goes cold, or "cold" once it has. The payload carries prompt_cache
# since 2.1.251; it is absent before the first response and on providers that
# report no cache tokens, and then the row is as it was. A clock time, not a
# countdown: the script runs on events only and a countdown would sit stale
# while the session idles. Claude Code re-runs the script at the expiry
# moment, and the local clock is checked as well, so a payload that still
# says warm cannot outlive its own deadline. The rest of the object (hit
# ratio, misses, recache size) stays on the /usage screen.
PC_SEG=""
PC_LINE=$(echo "$input" | jq -r '
    .prompt_cache // empty
    | select(.caching_observed == true)
    | [(.warm // false), (.expires_at // 0)] | @tsv')
if [ -n "$PC_LINE" ]; then
    IFS=$'\t' read -r PC_WARM PC_EXPIRES <<< "$PC_LINE"
    [[ $PC_EXPIRES =~ ^[0-9]+$ ]] || PC_EXPIRES=0
    if [ "$PC_WARM" = true ] && [ "$PC_EXPIRES" -gt "$(date +%s)" ]; then
        PC_TEXT="till $(date -d "@$PC_EXPIRES" '+%H:%M')"
        PC_COLOR="$GREEN"
    else
        PC_TEXT="cold"
        PC_COLOR="$YELLOW"
    fi
    PC_SEG=" | 💿 ${PC_COLOR}${PC_TEXT}${RESET}"
fi

#echo -e "${BAR_COLOR}${BAR}${RESET} ${PCT}% | ${YELLOW}${COST_FMT}${RESET} | 🕐 ${DURATION}"
# noask: whether this session runs without waiting for its owner. The
# plugin's terminal command prints one line for the session: "off",
# "on <generation>[ until <time>]", "expired <time>" or "unreadable <why>",
# with " handsoff" last when the session may also publish. Off and expired
# show nothing; an unreadable switch is shown, since sessions treat it as
# on. The line is data: only the exact forms below are accepted, and the
# until time is printed by date from its ISO form, so none of the line's own
# text reaches echo -e. The time stands alone while the end is under a day
# away and takes its date after that.
NOASK_SEG=""
NOASK_BIN="$HOME/.local/bin/noask"
if [ -n "$SESSION_ID" ] && [ -x "$NOASK_BIN" ]; then
    NOASK_LINE=$(timeout 1 "$NOASK_BIN" status --session "$SESSION_ID" 2>/dev/null)
    NOASK_ISO='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}'
    if [[ $NOASK_LINE =~ ^on\ [0-9]+-[0-9]+-[0-9a-f]{8}(\ until\ ($NOASK_ISO))?(\ handsoff)?$ ]]; then
        NOASK_WORD="noask" NOASK_COLOR="$YELLOW" NOASK_UNTIL=""
        [ -n "${BASH_REMATCH[3]}" ] && NOASK_WORD="noask handsoff" NOASK_COLOR="$RED"
        if [ -n "${BASH_REMATCH[2]}" ]; then
            read -r NOASK_EPOCH NOASK_WHEN <<< "$(date -d "${BASH_REMATCH[2]}" '+%s %d %b %H:%M' 2>/dev/null)"
            if [[ $NOASK_EPOCH =~ ^[0-9]+$ ]]; then
                [ $(( NOASK_EPOCH - $(date +%s) )) -lt 86400 ] && NOASK_WHEN=${NOASK_WHEN##* }
                NOASK_UNTIL=" until ${NOASK_WHEN}"
            fi
        fi
        NOASK_SEG=" | 🌙 ${NOASK_COLOR}${NOASK_WORD}${RESET}${NOASK_UNTIL}"
    elif [[ $NOASK_LINE == unreadable\ * ]]; then
        NOASK_SEG=" | 🌙 ${RED}noask unreadable${RESET}"
    fi
fi

echo -e "${BAR_COLOR}${BAR}${RESET} ${PCT}%${PC_SEG} |${RL_SEG} 🕐 ${DURATION}${NOASK_SEG}"
