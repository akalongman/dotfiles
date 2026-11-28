#!/usr/bin/env bash
# Keeps a session in its own checkout, run as a Claude Code PreToolUse hook on
# the Bash and Monitor tools, which both run tool_input.command in a shell
# (~/.claude/settings.json, matcher Bash|Monitor); every other tool passes:
#
#   cd-guard.sh hook    reads the hook JSON (tool_name, tool_input.command,
#                       cwd) on stdin
#
# The harness carries a Bash cd into the next call when it ends inside the
# session's working directories, so a cd into another git worktree silently
# moves the session onto another branch. ~/.claude/CLAUDE.md says to read
# another checkout by absolute path or git -C, never by cd; this script
# refuses a command whose top-level cd or pushd names a directory inside a git
# work tree other than the cwd's. Exit 2 with one line on stderr refuses; exit
# 0 with no output passes. Any internal failure (no jq, input that is not JSON,
# a missing directory, a failing git call) passes silently, because the hook
# runs before every shell command. A command without the word cd or pushd
# returns before jq runs.
#
# Example, with the cwd in worktree A of the main checkout /p and its
# worktree B at /p/.worktrees/b:
#   cd /p/.worktrees/b && openspec validate                refused
#   A=/p/.worktrees/b; cd "$A" 2>/dev/null || true         refused
#   (cd /p && worktree create x)                           passes (subshell)
#   cd app/Libraries && ls                                 passes (same tree)
#   git -C /p/.worktrees/b status                          passes (no cd)
#   cd /tmp                                                passes (no tree)
#
# Rules. The command is read as text and nothing in it is run: awk parses it
# from stdin, and the only other processes are jq and
# git -C <dir> rev-parse --show-toplevel on the cwd and on each target.
#   top level   a cd or pushd at the start of the command or after &&, ||, ;,
#               & or a newline, also after a shell keyword or a builtin that
#               runs it in the same shell ({ ! if then elif else do while until
#               time command builtin eval). Not top level: inside ( ... ),
#               $( ... ), backquotes, <( ... ) or >( ... ); an element of a
#               pipeline; a list sent to the background with &; a quoted
#               string (bash -c '...'); a heredoc body; a function body.
#   target      the first argument after the options (-L -P -e -@, then --).
#               Quotes are removed. ~, ~/..., $HOME and ${HOME} expand, and
#               so do $NAME and ${NAME} when NAME was assigned at the top
#               level earlier in the command (NAME=value, NAME="value", or
#               either after export) to text built only from these same
#               expansions. A relative target resolves against the cwd.
#   passes      a target with any other expansion ($OTHER, $(...), a glob,
#               ~user), cd -, cd with no argument, pushd -n, pushd +N or -N,
#               a target not inside a git work tree, a cwd not inside one, and
#               a target whose top level equals the cwd's.
#   refused     every other top-level cd or pushd: its target lies in another
#               work tree (another linked worktree, the main checkout seen from
#               a linked worktree, a nested repository, a submodule). The
#               message names the target's top level.
#
# Known false positives, accepted because the rule reads each cd alone:
#   - A cd that leaves and comes back in one command (cd /other && make;
#     cd /mine) is refused, although the session ends where it began.
#   - A cd into a work tree outside the session's working directories is
#     refused, although the harness would not carry it. On this machine ~ is
#     the yadm work tree, so from a project cd ~/projects or cd ~/Downloads
#     names the top level /home/longman and is refused; cd /tmp passes.
#   - A case pattern's ) inside a subshell or a command substitution ends it
#     early, so a cd after it inside that subshell is read as top level.
#
# Known gaps: eval with a quoted string (eval "cd /x"), source, a function
# defined and then called, CDPATH, and assignments through declare, local,
# readonly or read are not followed. Each relative target resolves against the
# cwd, not against the directory an earlier cd in the same command reached. An
# unquoted $NAME is neither split nor globbed. A command the parser cannot read
# (an unterminated quote, backquote or parenthesis) passes.

# A cd or pushd standing alone. On the raw JSON a newline or tab before it is
# the escape \n or \t, so a word may also follow a backslash and n or t.
CG_WORD_JSON='(^|[^[:alnum:]_.-]|\\[nt])(cd|pushd)($|[^[:alnum:]_.-])'
CG_WORD='(^|[^[:alnum:]_.-])(cd|pushd)($|[^[:alnum:]_.-])'

# tool_name, cwd and tool_input.command, each ended by a NUL byte.
CG_JQ='(.tool_name // ""), (.cwd // ""), (.tool_input.command? // "") | tostring, "\u0000"'

# Splits a command into words and prints one record per top-level cd or pushd
# whose target it can resolve (verb<tab>directory). Exits 1 on a command it
# cannot parse. Runs under LC_ALL=C: a bash loop over a long command is far
# too slow for a hook.
#
# Words go to W with markers between them: SEP (; newline), ANDOR (&& ||),
# PIPE (| |&), BG (&), OPEN and CLOSE around a ( ... ) group, SOPEN and SCLOSE
# around a command substitution. A substitution is tokenized inside its own
# frame, so the word holding it stays one word (marked by a real $, so its
# value is unknown) and its body never counts as top level. A quoted or
# escaped $ ~ * ? [ or backquote is stored as a placeholder byte, so only an
# unquoted one expands.
# shellcheck disable=SC2016  # an awk program: its $0 is awk's, not the shell's
CG_AWK='
BEGIN {
    SEP = "\037"; ANDOR = "\030"; PIPE = "\032"; BG = "\031"; OPEN = "\034"; CLOSE = "\035"
    SOPEN = "\026"; SCLOSE = "\027"; LONG = "\036"; UNKNOWN = "\033"
    split(SEP " " ANDOR " " PIPE " " BG " " OPEN " " CLOSE " " SOPEN " " SCLOSE, t, " ")
    for (k in t) MARK[t[k]] = 1
    SQ = "\047"; DQ = "\""; BS = "\\"; BQ = "`"
    split("$ ~ * ? [ `", t, " "); split("\020 \021 \022 \023 \024 \025", u, " ")
    for (k = 1; k <= 6; k++) { LIT[t[k]] = u[k]; UNLIT[u[k]] = t[k] }
    split("{ ! if then elif else do while until time command builtin eval", t, " ")
    for (k in t) PREFIX[t[k]] = 1
    if (ENVIRON["HOME"] != "") VARS["HOME"] = litall(ENVIRON["HOME"])
}
{ s = (NR > 1 ? s RS : "") $0 }
END {
    gsub(/[\020-\037]/, "?", s)   # the bytes this program uses as markers; ? keeps a word unresolved
    tokenize()
    if (q != "" || sp) exit 1
    extract()
}

function lit(ch) { return (ch in LIT) ? LIT[ch] : ch }
function litall(x) {
    gsub(/\$/, LIT["$"], x); gsub(/~/, LIT["~"], x); gsub(/\*/, LIT["*"], x)
    gsub(/\?/, LIT["?"], x); gsub(/\[/, LIT["["], x); gsub(/`/, LIT["`"], x)
    return x
}
function unlit(x,   k) { for (k in UNLIT) gsub(k, UNLIT[k], x); return x }

# Words longer than any path are kept as LONG, so building them stays linear.
function add(ch) { if (wl++ < 4096) word = word ch; inword = 1 }
function word_end() {
    if (inword) {
        if (wl > 4096) word = LONG
        if (want == 3) want = 0   # a redirection target is not an argument
        else if (want) { delim[++nd] = unlit(word); strip[nd] = (want == 2); want = 0 }
        else W[++nw] = word
    }
    word = ""; inword = 0; wl = 0; wq = 0
}
function mark(m) { word_end(); want = 0; W[++nw] = m }

# A redirection (< > >> <> >| <& >& &> &>> <<<) drops the unquoted fd number
# before it (2>; &> and &>> take none, so 2&> keeps the 2) and the word after
# it; << and <<- take a heredoc delimiter.
function redirect(   nx) {
    if (c != "&" && inword && !wq && word ~ /^[0-9]+$/) { word = ""; inword = 0; wl = 0 }
    word_end()
    if (c == "&") i++
    if (substr(s, i, 2) == "<<" && substr(s, i + 2, 1) != "<") {
        i++; want = 1
        if (substr(s, i + 1, 1) == "-") { i++; want = 2 }
        return
    }
    if (substr(s, i, 3) == "<<<") i += 2
    else { nx = substr(s, i + 1, 1); if (nx != "" && index(">&|", nx)) i++ }
    want = 3
}

# A heredoc body runs from the newline after its << to the delimiter line.
function body_char(   t) {
    if (c != "\n") { if (ll++ < 4096) line = line c; return }
    t = line; line = ""; ll = 0
    if (strip[bk]) sub(/^\t+/, "", t)
    if (t == delim[bk] && ++bk > nd) { inbody = 0; nd = 0 }
}

# $( <( >( open a substitution frame: the word around it is saved, gets a
# real $ (its value is unknown here) and resumes, in its quoting, at the ).
function open_subst() {
    add("$")
    sp++; FT[sp] = "S"; FQ[sp] = q; FW[sp] = word; FI[sp] = inword; FL[sp] = wl; FWQ[sp] = wq; FN[sp] = want
    word = ""; inword = 0; wl = 0; wq = 0; want = 0; q = ""
    W[++nw] = SOPEN
    i++
}
function open_group() { sp++; FT[sp] = "G"; mark(OPEN) }
# A ) with no open frame is a case pattern: it only ends a command.
function close_paren() {
    if (sp && FT[sp] == "S") {
        word_end(); W[++nw] = SCLOSE
        q = FQ[sp]; word = FW[sp]; inword = FI[sp]; wl = FL[sp]; wq = FWQ[sp]; want = FN[sp]; sp--
        return
    }
    if (sp) sp--
    mark(CLOSE)
}
# A backquoted command is kept whole inside its word, marked by a real backquote.
function backquote(n) {
    add(BQ)
    for (i++; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == BS) i++
        else if (c == BQ) return
    }
    q = BQ
}

function tokenize(   n, nx) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (inbody) { body_char(); continue }
        if (q == SQ) { if (c == SQ) q = ""; else add(lit(c)); continue }
        if (q == DQ) {
            if (c == DQ) q = ""
            else if (c == BS && i < n && index(DQ BS "$`\n", nx)) { i++; if (nx != "\n") add(lit(nx)) }
            else if (c == "$" && nx == "(") open_subst()
            else if (c == BQ) backquote(n)
            else add(c == "$" ? c : lit(c))
            continue
        }
        if (c == SQ || c == DQ) { q = c; inword = 1; wq = 1; continue }
        if (c == BS) { wq = 1; if (i < n) { i++; if (nx != "\n") add(lit(nx)) } continue }
        if (c == BQ) { backquote(n); continue }
        if (nx == "(" && index("$<>", c)) { if (c != "$") word_end(); open_subst(); continue }
        if (c == "#" && !inword) { while (i < n && substr(s, i + 1, 1) != "\n") i++; continue }
        if (c == " " || c == "\t") { word_end(); continue }
        if (c == "<" || c == ">" || (c == "&" && nx == ">")) { redirect(); continue }
        if (c == "(") { open_group(); continue }
        if (c == ")") { close_paren(); continue }
        if (c == "|") { if (nx == "|") { i++; mark(ANDOR) } else { if (nx == "&") i++; mark(PIPE) } continue }
        if (c == "&") { if (nx == "&") { i++; mark(ANDOR) } else mark(BG); continue }
        if (c == ";" || c == "\n") {
            mark(SEP)
            if (c == "\n" && nd) { inbody = 1; bk = 1; line = ""; ll = 0 }
            continue
        }
        add(c)
    }
    mark(SEP)
}

# The value the shell gives word w, or UNKNOWN. An assignment value keeps its
# placeholders (no globbing happens there); a target gets its literal text.
function expand(w, isassign,   out, e, name) {
    if (w == "~" || substr(w, 1, 2) == "~/") {
        if (!("HOME" in VARS)) return UNKNOWN
        w = VARS["HOME"] substr(w, 2)
    } else if (substr(w, 1, 1) == "~") return UNKNOWN   # ~user, ~+ and ~- name other directories
    if (index(w, BQ)) return UNKNOWN
    out = ""
    while ((e = index(w, "$")) > 0) {
        out = out substr(w, 1, e - 1); w = substr(w, e + 1)
        if (match(w, /^[{][A-Za-z_][A-Za-z0-9_]*[}]/)) name = substr(w, 2, RLENGTH - 2)
        else if (match(w, /^[A-Za-z_][A-Za-z0-9_]*/)) name = substr(w, 1, RLENGTH)
        else return UNKNOWN
        if (!(name in VARS)) return UNKNOWN
        out = out VARS[name]; w = substr(w, RLENGTH + 1)
    }
    out = out w
    if (isassign) return litall(out)
    if (index(out, "*") || index(out, "?") || index(out, "[")) return UNKNOWN
    return unlit(out)
}

# NAME=value at word k waits for the end of its command; NAME+= is unknown.
function pend(k, w,   e) {
    e = index(w, "="); np++
    PN[np] = substr(w, 1, e - 1); PV[np] = substr(w, e + 1); PK[np] = k
    if (substr(PN[np], e - 1, 1) == "+") { PN[np] = substr(PN[np], 1, e - 2); PV[np] = UNKNOWN }
}
function commit(   j, v) {
    for (j = 1; j <= np; j++) {
        v = (PV[j] == UNKNOWN) ? UNKNOWN : expand(PV[j], 1)
        if (v == UNKNOWN) delete VARS[PN[j]]; else VARS[PN[j]] = v
    }
    np = 0
}

# cd - goes to an unknown previous directory, cd with none goes home; pushd -n
# keeps the directory, pushd +N and -N rotate the stack, pushd alone swaps.
function cd_target(k, verb,   j, w, v) {
    for (j = k + 1; !(W[j] in MARK); j++) {
        w = W[j]
        if (w == "--") { j++; break }
        if (w == "-" || w !~ /^-/) break
        if (verb == "pushd") return ""
    }
    w = W[j]
    if ((w in MARK) || w == "-" || w == LONG) return ""
    if (verb == "pushd" && w ~ /^[+]/) return ""
    v = expand(w, 0)
    if (v == UNKNOWN || v == "" || index(v, "\n")) return ""
    return verb "\t" v
}

# Walks the words at the top level. A cd waits in cur until its simple command
# ends and in list until its and-or list ends: a pipeline element or a list
# sent to the background runs in a subshell, so it is dropped there.
function extract(   k, w, n, depth, cmdpos, hascmd, exporting, piped, cur, list) {
    cmdpos = 1
    for (k = 1; k <= nw; k++) {
        w = W[k]
        if (w == SOPEN) {   # a command substitution runs in a subshell: skip it whole
            for (n = 1; n && k < nw; ) { w = W[++k]; if (w == SOPEN) n++; else if (w == SCLOSE) n-- }
            continue
        }
        if (depth) {   # inside a ( ... ) group
            if (w == OPEN) depth++
            else if (w == CLOSE && !--depth) { cmdpos = 0; hascmd = 1 }
            continue
        }
        if (w == OPEN) {   # NAME=( is an array assignment; otherwise a group starts
            if (np && PK[np] == k - 1) { PV[np] = UNKNOWN; commit() }
            np = 0; depth = 1
            continue
        }
        if (w in MARK) {
            if ((!hascmd || exporting) && !piped && w != PIPE && w != BG) commit()
            np = 0
            if (cur != "" && !piped && w != PIPE) list = list cur "\n"
            cur = ""
            if (w == BG) list = ""
            else if (w != ANDOR && w != PIPE) { printf "%s", list; list = "" }
            piped = (w == PIPE); cmdpos = 1; hascmd = 0; exporting = 0
            continue
        }
        if (!cmdpos) { if (exporting && w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) pend(k, w); continue }
        if (w in PREFIX) continue
        if (w ~ /^[A-Za-z_][A-Za-z0-9_]*[+]?=/) { pend(k, w); continue }
        cmdpos = 0; hascmd = 1
        if (w == "cd" || w == "pushd") cur = cd_target(k, w)
        else if (w == "export") exporting = 1
    }
}
'

cg_usage() { printf 'usage: cd-guard.sh hook < hook-input.json\n' >&2; }

cg_refuse() { # verb toplevel
    printf 'cd-guard: refused: %s moves this session into another checkout (%s); use git -C <path>, or ( cd <path> && ... ) for a command that must run there\n' "$1" "$2" >&3
    exit 2
}

cg_toplevel() { git -C "$1" rev-parse --show-toplevel; }

cg_hook() {
    exec 3>&2 2>/dev/null   # internal failures stay silent; a refusal goes to fd 3
    LC_ALL=C                # every token is ASCII; byte matching keeps a long command cheap
    local input='' tool cwd cmd recs here there line verb path
    local -A tops=()        # one git call per distinct target
    IFS= read -r -d '' input
    [[ $input =~ $CG_WORD_JSON ]] || return 0
    command -v jq >/dev/null || return 0
    { IFS= read -r -d '' tool && IFS= read -r -d '' cwd && IFS= read -r -d '' cmd; } \
        < <(jq -j "$CG_JQ" <<<"$input") || return 0
    case $tool in Bash|Monitor) ;; *) return 0 ;; esac
    [ -n "$cwd" ] && [[ $cmd =~ $CG_WORD ]] || return 0
    recs="$(LC_ALL=C awk -v RS='\001' "$CG_AWK" <<<"$cmd")" || return 0
    [ -n "$recs" ] || return 0

    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR   # an inherited one would answer for every directory
    here="$(cg_toplevel "$cwd")" && [ -n "$here" ] || return 0
    while IFS= read -r line; do
        verb="${line%%$'\t'*}"; path="${line#*$'\t'}"
        case $path in /*) ;; *) path="$cwd/$path" ;; esac
        [ -n "${tops[$path]+set}" ] || tops[$path]="$(cg_toplevel "$path")" || tops[$path]=''
        there="${tops[$path]}"
        [ -z "$there" ] || [ "$there" = "$here" ] || cg_refuse "$verb" "$there"
    done <<<"$recs"
}

case "${1:-}" in
    hook) cg_hook; exit 0 ;;
    *) cg_usage; exit 1 ;;
esac
