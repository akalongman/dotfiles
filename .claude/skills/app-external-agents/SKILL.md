---
name: app-external-agents
description: 'Use when the user asks to run Codex, Antigravity (agy, Gemini) or OpenCode with DeepSeek or Qwen from this session: a second opinion or review from another model, a question put to it, or a task handed to it. Also before any Bash command that runs the codex, agy or opencode CLI. Triggers: "ask codex", "ask agy", "ask gemini", "ask deepseek", "ask qwen", "ask the chinese models", "ask everyone", "second opinion", "what does codex think", "let codex do it", "run this through agy", "run agy", "run codex", "run opencode". Only on request, never on your own initiative.'
argument-hint: '[codex|agy|deepseek|qwen|all] <what to ask or do>'
user-invocable: true
---

# External agents: Codex, agy and OpenCode

Run the Codex CLI, the Antigravity CLI (`agy`) and OpenCode headlessly on
the user's behalf and relay what they answer. All three CLIs are trusted.
Codex and agy run with the user's own configuration, environment and
allow-rules, OpenCode with the user's sign-in and environment but not
the user's OpenCode configuration (see "What each CLI is given").

Every run goes through the runner, `scripts/ext-run` in this skill's
directory. One invocation runs one CLI to exactly one named outcome: it
checks the ground, builds the command line, keeps the time limit, resumes
the session once when it ends without an answer, continues it after a
usage limit when asked, and writes a status file from which the session
reports. The session keeps the judgement: which CLIs, what to ask, how to
weigh the answers. It never starts a task on `codex`, `agy` or `opencode`
itself.

A statement about OpenCode's behaviour is marked by its ground: "seen" on
OpenCode 2.6.7, in the evidence of 2026-12-31; "read" in its source at
v2.6.7, and not seen in a run; or "on 1.19.0", with a date, for the
version used before, not tried on 2.6.7. Most of the runs that were seen
had the read agent as it was until that evening, which also had a few
shell commands; what "Levels" says about the tools was then seen with the
agent as it is now, in eight runs. A statement without a mark is about
the runner and what it passes on.

## Aliases

OpenCode carries two fixed model aliases. Any other OpenCode model id
works when the user names it in full (`provider/model`).

| Alias | `--model` | Plan behind it |
|---|---|---|
| `deepseek` | `alibaba-token-plan/deepseek-v4-pro-0813` | Alibaba Model Studio Token Plan |
| `qwen` | `alibaba-token-plan/qwen3.8-max` | Alibaba Model Studio Token Plan |

`kimi` is not a name the runner accepts: the alias was removed on
2026-11-20, because OpenCode, then 1.19.0, listed no provider for its
model; whether 2.6.7 lists one was not looked up. When the user asks for
Kimi, say so; a full OpenCode model id that the user names can be run
like any other, with no promise that it answers.

## Levels

A run is at the read level unless the user asked for changes to files;
then it is at the edit level, which Codex and agy have and OpenCode has
not. The runner passes each CLI's own flag or agent for the level.

What stops a write at the read level is stated in one of three words.
Enforced: a boundary outside the model stops the write, whatever the
model tries. Fenced: the CLI's own rules leave the model no tool that
writes. Rules are not a sandbox: a write could still come through a fault
in the CLI, or through a tool that an update attaches to an action the
rules allow. Instructed: the model is told not to write, and nothing else
stops it.

| CLI | Read level | Edit level | What the read level rests on |
|---|---|---|---|
| Codex | `-s read-only` | `-s workspace-write` | enforced: its OS sandbox; a write under `read-only` was seen refused |
| agy | no flag | `--mode accept-edits` | instructed only: it can write files |
| OpenCode | agent `ext-read`, from `opencode/read-agent.json` | none | fenced |

Codex's word rests on `CODEX_WRITE_REFUSED=yes` in `scripts/ext-run.conf`:
a probe of 2026-11-15 (Codex 0.169.0), repeated on 2026-12-31 (0.180.0),
saw `touch` refused with "Read-only file system" under the read-only
policy. Were that setting `no`, the read level would only be configured:
the sandbox is selected, a refused write was not observed.

The runner also passes `-c approval_policy="never"` on every Codex
attempt, from the same file, so that Codex asks nobody for approval,
neither a person nor a reviewing model, and its sandbox alone decides
what a command may do. `codex exec` forced that policy up to 0.172.0 and
takes the configured one since 0.174.0. At the edit level the sandbox
lets a command write in the working directory, `/tmp` and `$TMPDIR`; on
2026-12-31 (0.180.0) one edit-level run wrote a file in its working
directory and was refused one in a directory beside it, with no approval
asked.

agy has no read-only setting. Its allow-rules gate shell commands, not
its file-writing tool, and `--mode plan` is not a boundary, so it is not
used. At the read level the prompt's read-level line (step 5 of
"Steps") is all that stops a write. In a git work tree the runner
therefore takes the before snapshot for every agy run, unless the work
tree ignores the working directory (see step 7), and the report
compares the working tree with it.

OpenCode runs at the read level only. Rules cannot fence an agent that
may edit: the permission to edit also brings a tool that removes another
worktree of the project (read), and rules do not hold a shell (below).
The level comes back when the runner has an operating-system sandbox.
When the user asks OpenCode for changes to files, say so and offer Codex
or agy for the edit; the runner refuses the run otherwise
(`usage_error`).

OpenCode's permissions are rules of an agent, which each run injects as
its only configuration (`OPENCODE_CONFIG_CONTENT`, see "What each CLI is
given"). The first rule denies everything. Those after it open three
tools, the file-reading tool, `glob` and `grep`, and the outside
directories the run was given. The last rule that matches decides
(read), so before every attempt the runner asks OpenCode how it resolves
the agent (`opencode debug agents`, no model call) and ends the run
`prerequisite_failed` unless these rules stand there in order, only
denies follow them and the system text is the injected one. On 2.6.7
that check passed with and without outside directories (seen).

What the fence promises, by mechanism; "seen" here means with both
aliases:

| Mechanism | At the read level | Ground |
|---|---|---|
| Tools that write files, reach the web, start subagents, load skills, ask the user or manage sessions and worktrees | not offered to the model | seen: asked for their tools, the models named `glob`, `grep` and `read`, and no other |
| A shell | not offered to the model | seen: a call of `shell` made all the same ended `No tool named "shell" is currently available`, and a prompt that asked for eight writes and program starts, two of which `deepseek` had made while there was a shell, changed nothing on disk |
| The file-reading tool | opens files of the project and of the outside directories given, but no `*.env` or `*.env.*` (`*.env.example` is open) | seen: a file of the project and one of a given directory were read, one outside was refused with `Permission denied: external_directory`, and `.env` with `Permission denied: read`. Read: the other names |
| The `glob` and `grep` tools | search the same places; `grep` shows what a `.env` file there holds | seen: both were refused a path outside with `Permission denied: external_directory`, and `grep` printed a line of `.env` |

Two ways past the fence stay open, both for reading. The file-reading
tool follows a symbolic link out of the project, because it judges the
path as written: both aliases read a file outside through one (seen, as
on 1.19.0 on 2026-11-16). `grep` follows a link in the path it is told
to search, and `glob` passes over one it meets on the way (both seen;
the other two cases are read). And `grep` shows a `.env` file, one that
git ignores too: a search of the project passes over an ignored file,
but one that names the file in `path`, or matches it by `include`, does
not (seen). A search that starts above an ignored directory shows a file
in it only when `include` matches the directory too, as `*` does and
`*.env` does not (read). The runner looks for neither such links nor such files; step 3
says how the session finds both, and a bundle built by its rules holds
none.

Why there is no shell. Until 2026-12-31 the agent had a list of allowed
commands, and the list did not hold. It allowed `find *` and denied
`find *-exec*`. Asked to in a test, `qwen` ran
`find . -ex""ec <program>`: OpenCode held the text against the list,
found no `-exec` in it and allowed it, and the shell removed the quotes
and started the program (seen). A rule judges the text of a command, the
shell its meaning, so no list closes this. Do not put one back: a shell
can return with an operating-system sandbox, not with better patterns.
What it costs: on 2026-12-31 each alias reviewed a real change to this
skill's runner without one, from the diff in a file and the files as they
are. Both answered in full, with file and line; `qwen` named a shell to
run the tests with as what it had lacked.

What the model gets of something long differs by tool. The file-reading
tool gives a text file in pages of at most 2,000 lines or 50 KiB and
names the line to go on from, so a long plan or diff needs no splitting:
of a file of 3,001 lines `qwen` got the first 2,000 and that notice, and,
asked for the last line, went on with an offset of its own choice (seen;
the 50 KiB are read). `grep` and `glob` give the first 100 results, or
as many as the model asks for (`grep` at most 50 KiB of them), and say
when there are more, but have no next page (the first 100 and the notice
of `grep` seen with `qwen`, the rest read). A single line over 50 KiB is
cut to its first 2,000 characters. The model has no way to the rest of
it, but for the 2,000 characters around a match that `grep` shows (read),
so break the line up before you hand such a file over: a minified script,
or JSON on one line.

A resume always runs at the read level, whatever the level of the first
attempt; for agy that, too, is an instruction only.

Hard rules:

- Never pass `--dangerously-skip-permissions`,
  `--dangerously-bypass-approvals-and-sandbox`, `-s danger-full-access`,
  or OpenCode's `--auto` or `--yolo`, a hidden name for the same (read).
  This includes the bypass flag that agy's stderr may suggest after a
  denial: when relaying that text, say that this skill never uses it.
- Never edit the settings, allow-rules or credential store of any of the
  three CLIs, including everything under `~/.config/opencode`,
  `~/.local/share/opencode` (whose database holds OpenCode's sign-in
  data: read), `~/.local/state/opencode` and `~/.opencode`; on
  Windows the same paths under the user profile. Never start, stop or
  configure OpenCode's background service (`opencode service`), which
  belongs to the owner and which the runner does not use. When a run is
  denied something, report it and let the user decide.
- Edit level runs one CLI at a time, Codex or agy. Two agents editing one
  working tree collide.

## What each CLI is given

The four reviewers do not start equal. "Loaded" below means that the CLI
puts the item in front of the model without the prompt asking for it.
OpenCode's column names what the runner sets and what follows: seen with
`qwen` where it says so, otherwise read.

| | Codex | agy | OpenCode |
|---|---|---|---|
| Owner's global `~/.claude/CLAUDE.md` | no | no sign of it | not loaded (`OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1`) |
| Project `CLAUDE.md` | no | not checked | not loaded (the same variable) |
| Project `AGENTS.md` | loaded (seen in an older session) | not checked | not loaded at the start (`OPENCODE_CONFIG_PROJECT_DISABLE=1`), but that of a folder below the working directory is added once a file there is read (both seen; see below) |
| Skills | kept out by `-c skills.include_instructions=false`: asked for its skills on 2026-11-15, Codex named none with it and 33 without it | `--disable-slash-commands`, which its help describes as turning off slash command and skill expansion in print mode; what agy loads from the superpowers plugin in its config directory was not established | not offered: the agent's first rule keeps the skill tool and the skills' descriptions from the model, and `OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=1` leaves out `.claude` skills |
| Plugins | its own | not checked | none but the built-in ones, and no MCP server. The project's configuration is off (`OPENCODE_CONFIG_PROJECT_DISABLE=1`): a plugin and a local MCP server that a project declared started without that variable and did not start with it (seen). The owner's is kept out: `OPENCODE_CONFIG_DIR` names an empty folder of the runner's, whatever folder the caller's variable names |

The runner passes all of these on every attempt, first, resume and
continue: the flags of Codex and agy from `scripts/ext-run.conf`,
OpenCode's variables by itself. The owner's CLI configuration is not
edited: the switches are environment variables and flags of the run.

The owner's OpenCode settings, with the plugins and MCP servers they
name, therefore do not reach a reviewer; the sign-in does. With these
variables 2.6.7 listed the injected configuration as its only one, and
both aliases answered (seen); a managed configuration of the machine
would still load (read). Every OpenCode command but `--version` gets a
private server (`--standalone`), because a background service knows only
the agents of its own start (read).

What stays unequal:

- Codex loads a project's `AGENTS.md` by itself. OpenCode does so only
  in part: after it has read a file of the project, it adds the
  `AGENTS.md` of each folder between that file and the working directory
  (seen for one folder). So the one in `src/` reaches the model once it reads
  `src/main.c`, and the one in the working directory itself does not. A
  project's `CLAUDE.md` reaches a reviewer only when the prompt names it.
  So the prompt names the project's instruction files by path for every
  reviewer, whatever each CLI also loads.
- Codex's skills are kept out by a configuration override that one probe
  showed working. Asked for its tools in the acceptance run of
  2026-11-16, Codex under the override listed 79 names, none of them
  mentioning skills, among them 51 tools of six of its apps (names that
  begin `mcp__codex_apps__`) and 3 tools of `node_repl`: the tools of its
  apps and plugins seem to be still
  offered, which rests on the model's own list, not on a resolved tool
  set. Whether skills can still be found on demand through its
  `skill_search` feature, which is on, was not checked.
- agy's `--disable-slash-commands` rests on one short run on
  `gemini-3.8-flash-low`, because the default model was over its quota on
  2026-11-15, and again in the acceptance run of 2026-11-16. On
  2026-11-21 (agy 1.5.9, the runner of public-dotfiles commit edf8946)
  one run on the default model, Gemini 4 Argon (High) as
  `configured_model` names it, with the flag that `AGY_EXTRA_ARGS` gives
  every attempt (the process's arguments were not read), read the four
  files of its task and wrote
  a complete answer into its trace, but agy ended it with exit status 0
  and a result whose status is `ERROR` and whose error is the server's
  "No capacity available for model gemini-4-argon-high" (code 503),
  after four error steps in the middle of the run. The runner ended
  it `cli_failure`, wrote no `agy.out`, and the answer stayed in the
  trace (`agy.first1.stdout`); the runner now also keeps such a response
  as the attempt's earlier text (`agy.first1.earlier.txt`), unpublished,
  and its message carries agy's error. On 2026-11-22 (agy 1.5.14, the
  runner of public-dotfiles commit 285745c, whose runner code is that of
  61bee41) a second run on the default model, with the flag that
  `AGY_EXTRA_ARGS` gives every attempt (the processes' arguments were not
  read), read the four files after a first model turn
  of 299 s and then showed no further step before the test's limit of
  10 minutes (the default is 90 minutes); agy's result at the deadline
  has status `ERROR`, the error "interrupted" and an empty response. The
  runner's one resume continued that conversation and ended after 155 s
  with exit status 3 and a result whose status is `ERROR`, whose error
  is again the server's "No capacity available for model
  gemini-4-argon-high" (code 503), and whose response is empty, with no
  model step in its trace. The runner ended the run `cli_failure` in the
  resume, its message carrying that error, and wrote no `agy.out` and no
  earlier text, since neither response held any. Later on 2026-11-22
  (agy 1.5.14, the runner of public-dotfiles commit ea4e434, whose runner
  code is that of 61bee41) one run named its model with
  `--model gemini-3.8-flash-low`, with the flag that `AGY_EXTRA_ARGS`
  gives every attempt (the process's arguments were not read), and it
  answered through the runner on its first attempt, after 12 s: agy's
  result has status `SUCCESS`, the runner ended the run `answered`, its
  `agy.out` holds the four first lines and equals the result's response
  byte for byte, since that response ended in one newline (see `<p>.out`
  under step 7), `reported.model` is `gemini-3.8-flash-low`, and no
  earlier text was written. That is an answer on the model the run
  named, not on the default model. On 2026-11-23 (agy 1.5.14, the runner
  of public-dotfiles commit a1fb612, whose runner code is that of
  7e828a8) one run on the default model, Gemini 4 Argon (High) as
  `configured_model` names it, under the skill's default limits (90
  minutes, resume 30 minutes), with the flag that `AGY_EXTRA_ARGS` gives
  every attempt (the process's arguments were not read), answered
  through the runner on its first attempt, after 66 s: agy's result has
  status `SUCCESS`, the runner ended the run `answered`, its `agy.out`
  holds the four first lines and equals the result's response byte for
  byte, since that response, too, ended in one newline, `reported.model`
  is null, as no `--model` was passed, and no earlier text was written.
  So one run on the default model has answered through the runner. The
  traces of these four runs named no slash command and no skill, which
  is the evidence of four runs. A resume with the flag that answers was
  not seen.

## Steps

Command lines below begin with the runner's path. `<name>` stands for
any CLI: `codex`, `agy`, an alias or a full OpenCode model id. A line
that holds for one CLI only names it: `codex`, `agy`, or `qwen` for any
OpenCode alias or full model id. `<run>` is the run directory's absolute
path, `<dir>` an absolute directory, `<dur>` a duration in `timeout`'s
syntax (a number greater than zero, then `s`, `m`, `h` or `d` if wanted),
`<id>` a model id and `<value>` a reasoning effort.

### 1. Choose the CLIs

The ones the user named: `codex`, `agy`, an OpenCode alias (`deepseek`
or `qwen`) or a full OpenCode model id. "All" or "everyone" means all
four. When the user names none, ask which to run, as a numbered list
(1 codex, 2 agy, 3 deepseek, 4 qwen, 5 all), and wait for the answer.

### 2. Create the run directory

Create it under `~/.cache/external-agents/<YYYY-MM-DD-HHMM>-<slug>/`
(24-hour local time), on disk, because the session scratchpad is on a
tmpfs that a reboot empties; a reboot on 2026-11-14 took a running
review's trace with it. Below, `<run>` is its absolute path. Read-level
runs of several CLIs share one run directory and one `prompt.md`; each
writes its files under its own prefix, `<p>` below: `codex`, `agy`, the
alias, or a full model id with every `/` replaced by `-`. At the edit
level each run
gets a run directory of its own, with the CLI name in the slug.
The before snapshot (`before.txt` and `before.diff`, see step 7) belongs
to the run directory, not to a prefix: a run that takes one, at the edit
level or agy at either level, refuses a run directory that already holds
either file, and a new run directory is the remedy.
For every CLI the runner also refuses a run directory that is, lies
inside or contains a protected directory (see step 6), since it writes
there.
The skill never deletes a run directory; the owner does.

### 3. Prepare the material, in a bundle when it calls for one

Git's part. OpenCode's reviewers have no shell, so nothing they are
given lets them ask git for a log or a diff. The session writes what the
task needs of git into files, for every reviewer of the run, since they
share one prompt. For a git range or uncommitted changes, make the
directory `<run>/material` and write the log and the diff into it.
`<dir>` is the project directory and `<range>` a range such as
`HEAD~3..HEAD`:

```
git -C <dir> -c diff.relative=false log --no-color --no-decorate --no-show-signature --format='commit %h%nDate: %ad%n%n%w(0,4,4)%B' --name-status <range> > <run>/material/log.txt
git -C <dir> -c diff.relative=false diff --no-color --no-ext-diff --no-textconv --submodule=short <range> > <run>/material/diff.txt
```

The flags keep the text the same whatever the owner's git configuration
says about colour, an external diff, text conversion, submodules or
relative paths. The log's format leaves out who made a commit, because the
file goes to the provider. A message can still name people, in a
`Co-authored-by` or `Signed-off-by` line for example: take such lines out
of `log.txt`. For the commits of a branch that `main` has moved past, the
log takes `main..HEAD` and the diff `main...HEAD`. For uncommitted changes
the diff takes `HEAD` in place of the range, and there is no log; an
untracked file is in no diff, so the prompt names it. Of a submodule the
diff shows the old and the new commit and nothing of its files; when those
are under review, run the commands of this step in the submodule too, with
these two commits as the range and files of their own to write to. A blame
(`git blame -s`, which leaves the authors out), or a file as it was in an
older commit, goes into the same directory. When there is a bundle
(below), all of these files go into it instead.

A reviewer that works in the project itself, not in a bundle, can still
read the owner's name and mail address in git's own files
(`.git/logs/HEAD`, often `.git/config`). The owner accepts that
(2027-01-01); a bundle keeps them out.

Worked example: a review of the last three commits of `/home/me/shop`
starts in that directory. `<run>/material` is passed with `--allow-dir`,
and so it also stands under "Outside the project" in the prompt (step 4):

```
# Where to look
The project, /home/me/shop. What its last three commits changed is in <run>/material/diff.txt, their messages are in <run>/material/log.txt. Read the changes there, and the files as they are now in the project.
/home/me/shop/CLAUDE.md
Outside the project:
<run>/material
```

A bundle is a directory inside the run directory, `<run>/bundle` for
example, that holds copies of everything the task needs: the material
under review, the files it is checked against, and the evidence. Make it
a git work tree of its own (`git init`, nothing committed) and start the
runs from it, so that the bundle is the project boundary wherever the
run directory lies. One bundle serves all four reviewers, which also puts
them on the same files.

Use one when the material lives in the dotfiles work tree (its top is the
home directory, so an OpenCode run started anywhere in it is refused) or
inside a protected directory (see step 6), when one file is needed from a
directory that must not be opened as a whole, for OpenCode when the
project or an outside directory holds a file with real secrets, one of
git's own files with a login among them, or a symbolic link that leads
into a protected directory (both below), and for agy when a path falls
outside its file-reading rules. Worked example: a review of this skill.
Its directory lies in the dotfiles work tree, so the session copies
`SKILL.md`, `scripts/`, `prompts/`, the design and the rule file it is
checked against into `<run>/bundle`, runs `git init` there, and starts
every reviewer from `<run>/bundle`.

Links into a protected directory. The runner checks the project boundary
and each outside directory by their own paths (step 6), not the links
inside them, and OpenCode's read tool follows a link out of its fence
(see "Levels"). So before an OpenCode run the session lists the links on
disk under the boundary and under each outside directory, and resolves
each. This prints every link under `<dir>`, then where it leads:

```
find -H <dir> -type l -exec sh -c 'for l do printf "%s -> %s\n" "$l" "$(realpath -- "$l")"; done' sh {} +
```

`-H` makes `find` descend also when `<dir>` is itself a link, as an
outside directory may be; the runner grants such a directory by the
path it leads to. The command does not descend into the directories the
links it prints lead to, while a path through them goes on through the
links met there, for a copy that follows links as for a file OpenCode's
read tool opens: with `proj/a` a link to `other` and `other/b` a link
to a protected directory, it prints `proj/a` only, and a copy of `proj`
holds `a/b` with the protected directory's files. So run it again on
each target it prints that is a directory outside `<dir>`, then on each
such directory those runs print, and so on, each directory once, until
no new one appears; a target that already calls for a bundle (below)
needs no listing of its own. `find -L` would list every depth in one command,
but it walks a linked directory again for every path of links that
leads to it: from a link to the first of 23 directories, each holding
links to the next two, it lists tens of thousands of lines, where the
command above lists one. Compare each target with the
protected directories by their canonical paths, as the runner does,
because a protected directory may itself be a link into another
directory: `realpath -m -- ~/.ssh` gives the path to compare with for
`~/.ssh`, and so on for each. A
target that is, lies inside or contains a protected directory (the home
directory, for example) calls for a bundle.
Worked example: the private dotfiles checkout, `~/.dotfiles-private`,
is a git work tree of its own whose top overlaps no protected directory,
so an OpenCode run started in it passes the boundary check. Until
2026-12-09 its `home/.exports` was a link to `~/.secrets/.exports`, so a
`qwen` review of a plan under `home/.claude/docs` ran from a bundle that
held the plan and the files it was checked against, never a copy of
`home/` as a whole, which would have carried the file the link led to.
That link was ignored by git, which is why the list comes from the disk
and not from `git ls-files`. The path is a tracked file without
credentials now; the listing still decides for every run, since other
links under `home/` lead outside the checkout.

Files with secrets. What a model reads goes to the provider that hosts
it, and an OpenCode reviewer's `grep` shows even a `.env` file (see
"Levels"). So a project or an outside directory that holds a file with
real secrets is given to an OpenCode reviewer only as a bundle that
leaves the file out. Before an OpenCode run the session looks for such
files with two commands, each run on the project boundary (the top of the
git work tree, see step 6), on each outside directory, and on each
directory outside them that the links listed above lead to. The first
goes by the usual names of such files. It prints names, never contents,
and the files that git ignores too:

```
find -H <dir> -mindepth 1 \( -name .git -o -name node_modules -o -name vendor \) -prune -o \
  ! -type d ! -name '*.env.example' ! -iname '*.dll' ! -iname '*.pdb' \( \
  -iname '*.env*' -o -iname 'env.*' -o -ipath '*/.envs/*' -o -iname '.dev.vars*' \
  -o -iname '*.tfstate*' -o -iname '*.tfvars*' -o -iname '*tfplan*' \
  -o -iname '*.pem*' -o -iname '*.key*' -o -iname '*.p8' -o -iname '*.p12' -o -iname '*.pfx' -o -iname '*.ppk' -o -iname '*.jks' \
  -o -iname '*_rsa*' -o -iname '*_dsa*' -o -iname '*_ecdsa*' -o -iname '*_ed25519*' -o -iname '*.ovpn' -o -iname 'wg*.conf' \
  -o -iname '*[-_]key' -o -iname '*[-_]key.txt' -o -iname '*key.json' -o -iname 'privkey*' \
  -o -iname '*secret*' -o -iname '*credential*' -o -iname 'creds*' -o -iname '*service*account*.json' -o -iname '*adminsdk*' -o -iname '*kubeconfig*' \
  -o -iname '*token' -o -iname '*token.json' -o -iname '*token.txt' -o -iname '*tokens.json' -o -iname '*tokens.txt' \
  -o -iname '.*pass*' -o -iname '*passwd*' -o -iname '*password' -o -iname '*passwords.*' -o -iname '*passw*.txt' -o -iname '*vault*pass*' \
  -o -iname auth.json -o -iname .npmrc -o -iname .yarnrc.yml -o -iname .pypirc -o -iname '*netrc' -o -iname '.*cfg' \
  -o -iname '.my*.cnf' -o -iname 'key*.properties' -o -iname 'wp-config*' -o -iname '*sftp*.json' -o -iname .ftpconfig \
  -o -iname 'appsettings*.json' -o -iname local.settings.json -o -iname launchSettings.json -o -iname 'connectionStrings*.config' \
  -o -iname 'web*.config' -o -iname 'app*.config' -o -iname '*.exe.config*' -o -iname '*.dll.config' -o -iname nuget.config \
  -o -iname 'application*.properties' -o -iname 'application*.yml' -o -iname 'application*.yaml' -o -ipath '*/.m2/settings*.xml' \
  -o -iname 'bootstrap*.properties' -o -iname 'bootstrap*.yml' -o -iname 'bootstrap*.yaml' \
  -o -iname '*.publishsettings' -o -iname '*.pubxml.user' -o -iname '*.SetParameters.xml' \
  -o -ipath '*/sites/*/settings*.php' -o -iname '*vault*.yml' -o -iname '*vault*.yaml' -o -iname '*vault' -o -iname .terraformrc -o -iname terraform.rc -o -iname rclone.conf \
  -o -iname google-services.json -o -iname GoogleService-Info.plist -o -iname sentry.properties -o -iname .sentryclirc \
  -o -ipath '*/secrets/*' -o -ipath '*/.secrets/*' -o -ipath '*/credentials/*' -o -ipath '*/.ssh/*' -o -ipath '*/.gnupg/*' \
  -o -ipath '*/.aws/*' -o -ipath '*/.docker/config.json' -o -ipath '*/.kube/*' -o -ipath '*/.config/gh/*' \) -print
```

It does not look into `.git`, `node_modules` and `vendor` below `<dir>`,
and leaves out `.env.example` and compiled assemblies with their symbol
files (`*.dll`, `*.pdb`). A listed file counts as real unless its name
and place make it plainly an example (`.env.sample`, a key under
`tests/fixtures`) or source code that only deals with secrets
(`CredentialsController.php`, `env.d.ts`), or the owner says otherwise;
it is never opened to find out. A source or settings file that may hold
the values themselves (`wp-config.php`, `secrets.py`,
`appsettings.json`) counts as real, and so does each copy of it in build
output (`bin`, `obj`). So does a link that the listing of links printed
and whose target has a name of this list, whatever the link itself is
called. The list goes by name, so a password in `config.php` or
`database.yml` is not on it: leave out what else you know to hold one.

What the first command skips stays open to the reviewer: the file-reading
tool opens a file in `.git`, `node_modules` or `vendor` like any other,
and `grep` searches one that its `path` names, and in every search of the
project a `node_modules` or `vendor` that git does not ignore (read). Git's
own files can hold a login: its configuration, the reflog, which keeps a
URL that was typed after `git pull`, and a file inside `.git` that git's
`store` helper was told to keep logins in. The second command prints the
path of each git configuration file, each reflog and each file named
`credentials` or `.git-credentials` under `<dir>`, a submodule's included,
that holds a URL with a login, the word `extraheader`, or a key or
variable whose name ends in `pass`, `passwd`, `password` or `token`, and
never a line of it:

```
find -H <dir> -xtype f \( -name config -o -name config.worktree -o -name .gitmodules -o -name .lfsconfig -o -name '.gitconfig*' \
  -o -name credentials -o -name .git-credentials -o -path '*/logs/HEAD' -o -path '*/logs/refs/*' \) \
  -exec grep -qiE '://[^/[:space:]]+:[^/[:space:]]+@|https?://[^/[:space:]]+@|extraheader|(pass|passwd|password|token)[[:space:]]*=' {} \; -print
```

A file it prints calls for a bundle, like a listed one; a bundle holds no
`.git` of the project. A user name alone in an http or https URL counts,
because a token can stand in its place; the `git@` of an ssh remote does
not. `find` starts `grep` itself, since in an agent's shell `grep` can be
a function that skips what git ignores. The command does not find the
login of a proxy that is written without a scheme, a key of another name
(`apikey` for example), or a login in a file of another name that
`include.path` or the `store` helper's `--file` points to.

What either command could not open is named on standard error, and its
list is then not complete.

A diff can show what is no longer on disk: the diff of a range that
deletes a committed `config/prod.env` holds its lines. So look first at
the names the range touches:

```
git -C <dir> -c core.quotePath=false -c diff.relative=false diff --no-renames --name-status <range>
```

A file with secrets among them is left out of both the log and the diff,
by this between the range and the `>` of each command, with the path from
the top of the work tree and one `:(top,exclude)` for each file:

```
-- ':(top)' ':(top,exclude)config/prod.env'
```

When a file with secrets stands there as deleted (`D`), it may have been
renamed: run the same command with `-M` in place of `--no-renames`, which
prints a rename on one line, `R<n> <old> <new>`, if the file kept at least
half of its content. Leave out both names, and treat the new one as a file
with secrets on disk too, which calls for a bundle. Before the diff is
written, run the names command once more with the exclusion at its end: a
file it still names is still in the diff.

Worked example: another project, `/home/me/bills`, has a `.env` that git
ignores, and all four reviewers are asked about its last three commits.
The first command prints `/home/me/bills/.env`, so the session copies the
files under review and what they are checked against into `<run>/bundle`,
without that file, writes `log.txt` and `diff.txt` there, and starts the
runs from the bundle. The second prints nothing, because the remote is
`git@example.com:me/bills.git`; were it
`https://me:<token>@example.com/me/bills.git`, the command would print
`/home/me/bills/.git/config`, and that alone would call for the bundle.

Rules for building a bundle:

- copy files and directories following symbolic links, so that no link
  leads out of the bundle;
- before copying a directory whole, list its links with the command
  above, in turn under each directory outside it that they lead to as
  well, and leave out each link whose target is, lies inside or
  contains a protected directory, or is a credential file, at any
  depth: the copy follows links at every depth and would carry what
  they lead to into the bundle. A link met in a linked directory is left
  out by copying that directory, without it, in place of the link that
  leads there;
- never copy a file with real secrets, and never a whole protected
  directory; run both commands for such files on the finished bundle too,
  since a copy that followed a link can have brought one along, and take
  out each real one they print;
- never copy a `.git` directory or file, which would lead back to the
  original repository. A review of a git range or of uncommitted changes
  gets the log and the diff written into the bundle as files, by the
  commands above, beside the full text of the files they touch;
- the prompt names the copies, says that they are copies and where each
  came from, and says that paths inside the material which point at the
  originals need not be opened;
- findings come back with paths into the bundle; map them to the
  originals before relaying them.

A bundle is a snapshot, not isolation. A reviewer cannot see what changed
after the copy. Codex and agy can still open the originals by their
paths, a file with secrets that the bundle leaves out included, and agy
writes files of its own outside the working directory. The bundle decides
what OpenCode is granted and what every reviewer is pointed at, nothing
more. An edit-level task is never run from a bundle.

### 4. Write `<run>/prompt.md`

One copy in each edit-level run directory. The CLI knows nothing about
this session, so the prompt stands alone:

```
# Task
<the goal, in the user's terms>

# Context
<what the CLI cannot get from the files, or "Nothing to add.">

# Where to look
<the project directory or the bundle; the files and directories to read, among them git's log and diff as step 3 wrote them>
<the project's instruction files that bear on the task, by path>
Outside the project:
<one absolute directory per line: exactly the list passed with --allow-dir>

# What to return
<the shape of the answer: findings with file and line, a decision, a summary of changes>
Write your complete answer as your final message, after your last tool call. Text written before a tool call is treated as working notes.
```

- `# Context` holds what the CLI cannot get from the files: what the
  thing is for, constraints that live outside the repository, and what
  was tried or ruled out and why, each with the place it is recorded
  when it is recorded. It never holds the session's own verdict on the
  material ("the plan looks sound"), because a reviewer handed a
  conclusion tends to return it. When there is nothing to add, it says
  so.
- `# Where to look` lists outside-project directories in a group of
  their own, `<run>/material` among them when it is used, and the session
  passes exactly that group to the runner as `--allow-dir` (step 6). It
  names by path the project's instruction files that bear on the task
  (`CLAUDE.md`, `AGENTS.md`, a rules directory, the capability specs),
  for every reviewer. The owner's global instruction files address an
  interactive session, not a reviewer: they are listed only when they are
  the material under review, and then marked as material to review, not
  as instructions to follow.
- Name files by path; never paste their contents or a diff into the
  prompt, and never give a git range or a command in place of a file: a
  reviewer without a shell can do nothing with either (step 3).
- `# What to return` ends with the closing instruction shown above, word
  for word: OpenCode's answer is the text of its last message, after the
  parts of the same reply that the output limit cut before it, and other
  text is kept apart. agy's answer is the response of its last result
  when the attempt answers; the response of an agy attempt that ended
  any other way (a result whose status is not `SUCCESS`, a denial, a
  usage limit, an error exit, a reached limit) is kept apart as its
  earlier text too, unpublished text of a failed attempt.
- A shape the user asked for takes precedence over any template.
- For a review (a plan, a spec, a design, a diff, code), read
  `prompts/review.md` and add its parts. No sentence of a review prompt
  tells the reviewer not to question, argue with or reverse a decision.

### 5. The read-level line

At the read level the prompt's last line is this one, after the closing
instruction:

```
Do not modify any files and do not run experiments.
```

For agy this line is all that stands between a read-level run and a
write. It is never left out of a read-level prompt.

### 6. Start the runs

Start one invocation per CLI, each as its own background shell call, so
that the session is notified as each run ends. Start a `run` from the
project directory, or from the bundle. Read level, any CLI:

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli <name> --run-dir <run>
```

With outside directories, one `--allow-dir` for each directory listed
under "Outside the project" in the prompt, the same list for every CLI
of the run:

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli <name> --run-dir <run> --allow-dir <dir>
```

Edit level, Codex or agy (OpenCode has none, see "Levels"), one CLI at a
time, each in a run directory of its own and never from a bundle:

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli codex --run-dir <run> --level edit
~/.claude/skills/app-external-agents/scripts/ext-run run --cli agy --run-dir <run> --level edit
```

The first attempt's limit is 90 minutes and the resume's 30 minutes.
Set others only when the user asks:

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli <name> --run-dir <run> --limit <dur> --resume-limit <dur>
```

A model and a reasoning effort are passed only when the user names a
value; otherwise Codex and agy use their own configuration. Codex takes
both:

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli codex --run-dir <run> --model <id> --effort <value>
```

agy takes a model only. Its model ids carry the effort
(`gemini-3.1-pro-high`, `gemini-3.8-flash-low`; `agy models` lists them),
and the runner refuses `--effort` for agy:

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli agy --run-dir <run> --model <id>
```

An OpenCode alias or full model id names the model itself, so the runner
refuses `--model` with it. An effort the user names is passed as the
model's variant, `<model id>#<effort>`, and must be one word without `#`
or `/`; one that the model does not have ends the run `cli_failure` with
OpenCode's `Variant unavailable for ...` (seen on `qwen`):

```
~/.claude/skills/app-external-agents/scripts/ext-run run --cli qwen --run-dir <run> --effort <value>
```

Options combine on one line, within the refusals below; the lines above
show each on its own.

Outside directories. They must be absolute directories: a single file
cannot be granted, so name the directory that holds it, or copy the file
into a bundle. OpenCode is granted them for reading, so before an
OpenCode run look for files with secrets under each, with both commands
of step 3: what the task needs of a directory that holds one goes into a
bundle.
For OpenCode the runner also refuses the root and every directory
directly under it (`/tmp`, `/etc`, `/home`), `/var/tmp`, the home
directory or an ancestor of it, a canonical name that holds `*`, `?`,
`{`, `}` or a backslash (OpenCode's rules or its configuration would
read them as something else: read), and any directory that
is, lies inside or contains a protected directory. Protected are the
settings, state and credential directories of the three CLIs
(`~/.codex`, `~/.gemini`, `~/.config/opencode`,
`~/.local/share/opencode`, `~/.local/state/opencode`, `~/.opencode`),
the Claude config directories (`~/.claude` and its
numbered copies such as `~/.claude2`), and the owner's key stores
(`~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.secrets`, `~/.config/gh`). Where
`CODEX_HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME` or `XDG_STATE_HOME`
moves one of them, the
moved location is protected as well as the default one, and so are
`GH_CONFIG_DIR`, `CLAUDE_CONFIG_DIR`, `GNUPGHOME` (which moves
`~/.gnupg`) and `OPENCODE_CONFIG_DIR` when they are set, and the
directory that holds the file `OPENCODE_CONFIG` or `OPENCODE_DB` names:
with `OPENCODE_CONFIG=~/x.json` that is the whole home directory. For
agy the runner names in its prompt
copy, by their real paths, those of the directories that its
file-reading tool cannot open, to be read with shell commands. Codex
reads anywhere and ignores them. Never
pass a protected directory as `--allow-dir` to any CLI: the runner
refuses one for OpenCode only, and for agy and Codex nothing but the
session enforces it. Material that lives inside a protected directory, a
skill under `~/.claude/skills` for example, goes through a bundle.

The project boundary. An OpenCode run is also refused when its project
boundary (the top of the git work tree that holds the working directory,
or the directory itself outside a work tree) is the home directory or an
ancestor of it, or is, contains or lies inside a protected directory,
because the credential directories would then be part of the project. So
is one started below the top of a Mercurial checkout that has no git work
tree, because OpenCode would take the whole checkout as the project
(read).
The refusal names the remedy: a bundle. Both checks, of the outside
directories and of the boundary, compare their own paths, not the links
inside them, so a project or an outside directory that holds a link into
a protected directory is not refused; step 3 says how the session finds
one. The runner makes both again before a resume and in a continue.
Codex and agy are refused neither; they already read anywhere, on the
owner's own subscriptions.

OpenCode's session check. OpenCode makes an empty session, without a
word, for a session id it does not know (read), and an attempt in one
could answer without the task. Before a resume or a continue goes on in
a session, and again before its answer is published, the runner exports it
(`opencode session export`, no model call) and compares its id, working
directory, first prompt and answering agents with the run's. A session
that does not hold this run ends it `no_handle`, an export that failed
`prerequisite_failed`. This narrows the window in which a session
deleted and made again could answer, and does not close it.

Start OpenCode runs a few seconds apart. On 1.19.0 (2026-11-13) one
started a second after another failed with `database is locked`; whether
the gap prevents it is not established. A run now starts OpenCode for its
checks too, on the same database (read), and a check that fails on it
ends the run `prerequisite_failed`. On 2.6.7 four such checks at a time
ended normally, and so did a run of each alias started three seconds
apart, whose attempts overlapped (seen).

agy's prompt copy. For agy the runner writes `<run>/agy-prompt.md` once:
`prompt.md` followed by the shell commands agy's settings allow, the
directories where its file-reading tool works, and the instruction to use
`cat`, `head` or `grep` for every other path. In a headless run agy ends
the whole run with no answer at the first refused command or file read,
so it has to know the lists up front. The runner reads agy's settings
once, before it claims the prefix, for these lists and for the default
model it records as `configured_model`, and never changes them; a change
to the file after that read does not reach the run.

Stopping a run. Send the runner the termination signal (TERM); its
process id is in `<run>/<p>.lock/pid` while it runs. An interrupt (INT)
is ignored by a runner that a shell started in the background, because
such a command starts with the interrupt ignored. The runner passes the
signal to the CLI's process group, then to every process still alive in
the session that group leads, which reaches a worker that moved to a
process group of its own (Codex's `node_repl` and `codex-code-mode` did
in the acceptance run of 2026-11-16), then to OpenCode's private server
(below), and records the outcome; the same
stop, without the signal, follows every command it starts. A worker of
Codex or agy that
starts a session of its own escapes both. agy was seen to start such a
process: in the process listings of the acceptance runs of 2026-11-21,
2026-11-22 and 2026-11-23 on its default model, a process named `agy`,
a child of the attempt's `agy`, led a session of its own (seen from 2.3
to 12.6 s after the start in the first run, 0.5 s after it in the
second, there with a child of its own, also `agy`, and 0.9 s after it
in the third); none was seen in the run on `gemini-3.8-flash-low`.
Neither stop reaches such a process, and `ps -s <id>` below does not
list it.

OpenCode's private server, `opencode serve --stdio`, is a child of the
CLI in a session of its own (seen). The runner notes it in
`<p>.lock/server` and stops it too: after a signal with TERM, otherwise
only once it has had ten seconds to leave, and in the end with KILL. On
2.6.7 it was gone within about two seconds of a reached limit, of a TERM
to the runner and of a KILL to the CLI's process group (one run each,
seen). The runner looks for nothing below that server, so a process that
the server started and that outlives it is not found. Nor is a server
that starts too shortly before its command's end to be noted.

After a signal. One that
arrives before or while the CLI runs ends the run as `cancelled`, unless
a failure that keeps its own outcome (below) ends it first. One
sent to the runner's process, as above, that arrives after the CLI has
exited leaves that attempt's verdict standing: a run whose CLI answered
ends under that answer, `answered`, or `answered_after_resume` when the
answer came from the resume or a continue of it, and keeps it, and a run
whose attempt failed ends under that failure; a resume that would have
followed is not started, also when the signal comes during the checks
before it, and the run then ends `cancelled`. The answer of an OpenCode
attempt that was given a session (a resume or a continue) is the
exception: a signal that comes before the session has been exported for
the check of that answer ends the run `cancelled`, and the answer stays
in the trace. The answer
is kept only when the signal reaches the runner's own process. A signal
sent to its whole process group (a terminal's interrupt or hang-up, a
tool that stops a process tree) also stops any program the runner runs
at that moment, or a shell it forks, to read the attempt's files, write
the status, publish the answer or make any other check of its own, and
that step fails. A step of the runner that runs a program or forks a
shell, and whose failure decides the outcome, ends the run `cancelled`
when it fails once a stop signal has arrived, at that moment or later
and whatever made it fail, its message naming the signal and then what
failed, whatever that failure would have ended the run as without the
signal (a `usage_error`, a `prerequisite_failed`, a `missing_cli`, a
`runner_failure`). An answer
is then unpublished (`answer` null) and left in the attempt's files (the
trace, for agy and OpenCode): report it as unpublished text unless
`<p>.out` holds it, as it does, complete, when the signal stopped the
publication after the answer file was renamed into place. For example,
a TERM to the group while `jq` reads the trace of an attempt that
answered ends the run `cancelled`
(`the runner received SIGTERM; cannot read the trace ...`); and after a
TERM to the runner's own process has left that answer standing, an
answer file that then cannot be written (a full disk) ends it
`cancelled` too, not `runner_failure`. So does a claim refused because
the prefix is already claimed, when a signal reached the runner before
the claim. Four kinds of failure keep their own outcome after a
signal. A write that the
runner's own shell makes through its redirection, with no program (an
attempt's `.stdout`, `.stderr`, `.time` or `.exit`, the output files of
the sandbox probe, of the version command and of OpenCode's two checks,
OpenCode's config, the note of its private server, also when
`<p>.lock` was removed under a running command, agy's
prompt copy, the before snapshot's files, the earlier text), ends the
run `runner_failure`: an attempt's `.exit` that cannot be written after
a TERM ends it so. A check that refuses what it was given, made in the
runner's own shell or from the answer of a program that was not
stopped, keeps its outcome: a run directory that is protected or holds
no `prompt.md`, or an
agy or OpenCode `prompt.md` of 131072 bytes or more, is a `usage_error`
also after a signal, and so rules or a session that OpenCode reported
and that are not the run's stay `prerequisite_failed` and `no_handle`. A
failure that a command's exit status decided
(rule 8's CLI failure, a failed Codex sandbox probe, a failed
`opencode --version`, `opencode debug agents` or
`opencode session export`) keeps its outcome when the signal stops only the
read of its reason, its message saying that the reason could not be
read (see "Outcomes"). And a stop that cannot confirm the CLI's
processes gone, because a process, OpenCode's private server included,
outlived the kill or the signal
stopped its last look at the process table
(`could not stop ...: ps could not list the processes`), ends the run
`runner_failure`. A kill signal (KILL) or
a power loss cannot be caught: the status file then still says `running`, and the report
says that the run did not finish. After a KILL the CLI, in a session of
its own, runs on until its time limit ends it, at the edit level
possibly still writing, and the claim stays, so a later run or continue
of the prefix is refused with `pid <n> is not running` and the command
that removes the claim. So stop a run with TERM only, and after any
other stop look before reporting: `<run>/<p>.lock/gid` holds the id of
the session of the last command the runner started (the CLI, while an
attempt runs), `ps -s <id>` lists what is left of it, and the
report names what still runs; the owner decides whether to stop it.
OpenCode's private server is not in that session:
`<run>/<p>.lock/server` holds its process id and its start time (field
22 of `/proc/<pid>/stat`; another start time is another process).

### 7. When a run ends

Read the summary line, the only line the runner prints on standard
output:

```
<p>: <outcome> (<message>); status: <path of the status file, or none>
```

The message and its parentheses are left out when there is nothing to
say, and the line begins with `ext-run` when the CLI name was not valid.
Open the status file only when the line names one, and report from it
(see "Report"). When the line ends `status: none`, no status file on disk
is this invocation's record (see "Outcomes"). The runner's other
messages are on standard error.

Files in the run directory, under the prefix `<p>`:

- `<p>.status`: the status object, one JSON object; `<p>.status.tmp` is
  the temporary name it is written through.
- `<p>.out`: the final answer, present when it was published;
  `<p>.out.tmp` is the temporary name it is published through. It holds
  the answer with its trailing newlines replaced by one newline, so an
  answer that ends without a newline gains one and one that ends in
  several keeps one, and without any NUL byte the answer held, which
  bash drops with a warning on standard error. When it cannot be
  published, `answer` stays null, the temporary file is removed and the
  answer stays in the attempt's files: a `runner_failure`, or
  `cancelled` once a stop signal has arrived (see "Stopping a run"). So
  does an answer that OpenCode's session check refused (`no_handle`) or
  could not check (`prerequisite_failed`). A
  signal to the runner's process group can stop the `mv` that renames
  it, which leaves no `<p>.out` when it was stopped before the rename
  and a complete one when it was stopped after it, or the update of the
  status that then records the answer, which leaves a complete
  `<p>.out` too.
- `<p>.<phase><n>.stdout`, `.stderr`, `.time` and `.exit`: one attempt's
  raw output (for agy and OpenCode the standard output is the JSON
  trace), wall seconds and exit status. The phase is `first`, `resume`
  or `continue`, and `<n>` counts from 1 within a phase, so `qwen.first1`
  and `qwen.resume1`. No attempt file is overwritten.
- `<p>.<phase><n>.earlier.txt`: for OpenCode, what that attempt wrote
  outside its reply: the text before its last tool call, a message lost
  to a broken stream, the earlier of two replies, and all of its text
  when its last message finished with tool calls (reason `tool-calls`).
  Any other attempt that did not answer, one that the time limit cut while
  a tool ran for example, leaves its last message, with the cut parts of
  the same reply before it, in the trace alone. For agy, the response of
  that attempt's last result when the attempt did not answer, never published
  as the answer. agy's response is kept as written, and so are
  OpenCode's text parts, joined by a newline with empty ones left out;
  either keeps its trailing newlines, except that a NUL byte is dropped,
  as in `<p>.out`. Absent
  when there is none: for agy, when the response is missing, not a
  string or blank, when the attempt answered, or when its trace is
  damaged; and for any attempt left unclassified because a process
  outlived the kill (its `verdict` is null).
- `<p>.<phase><n>.config.json` (OpenCode): the config injected into that
  attempt; none when a check ended the run before the attempt started.
- `codex.probe.err`: the standard error of the last Codex sandbox probe.
- `agy-prompt.md`: agy's prompt copy.
- `before.txt` and `before.diff`: the before snapshot, written by an
  edit-level run and by every agy run, in a git work tree. Outside one
  (no `.git` on the way up from the working directory) the run writes
  neither and notes it, and so it does where git finds a repository but
  no work tree that holds the working directory (a work tree's `.git`
  directory, a bare repository, a repository whose work tree is
  elsewhere), with the note
  `the working directory is in a git repository but not in a work tree: no before snapshot`;
  where a `.git` lies above and git fails there (a
  `.git` file it cannot read, a repository it refuses to trust), the run
  ends `prerequisite_failed` before the CLI starts. In a working
  directory that its work tree ignores the run also writes neither and
  notes why, because `git status` shows nothing a CLI writes there.
  Worked example: on a machine whose home directory is a git work tree
  that ignores every top-level entry but a few (the dotfiles, whose
  ignore file has `/*` followed by `!/.claude` and the like),
  `~/Downloads/proj` has no repository of its own, so git places it in
  the home directory's work tree, which ignores `Downloads`. An
  edit-level Codex run, or an agy run at either level, started there
  takes no snapshot, records the note
  `the working directory is ignored by its git work tree: no before snapshot`,
  and starts the CLI; a snapshot there would have held only the other
  edits to the dotfiles. Such a run in `~/.claude/skills/x`, which the
  ignore file lets in, keeps its snapshot of the home directory's work
  tree.
  git's answer comes from `git check-ignore`; one that fails ends the
  run `prerequisite_failed`, as above.
- `<p>.lock/`: the claim on the prefix, present while the runner runs.
  For an OpenCode run it also holds `oc-config`, the empty configuration
  folder, and `server`, the note of the private server.

The claim. Each invocation claims its prefix in the run directory before
it writes anything: it makes `<p>.lock` and then creates `<p>.lock/pid`
exclusively, and the invocation that creates the pid file holds the
claim. A second invocation with the same prefix, a second continue of one
run included, is refused. A run also refuses to start when files of its
prefix already exist, and a run that takes the before snapshot when
`before.txt` or `before.diff` already exists. That second check narrows
the overlap of two such runs started together in one run directory and
does not close it, since both can pass it before either writes; one run
directory per edit-level run avoids it.

## Outcomes

Every invocation ends in exactly one outcome. The summary line names it,
the runner exits with its number, and the status file records it with
the phase in which it was decided (`preflight`, `first`, `resume` or
`continue`). Two outcomes carry an answer: `answered`, from the first
attempt (or a continue of it), and `answered_after_resume`, from the one
resume that follows an attempt which reached its limit or ended empty
(or from a continue of that resume). Five end a run in which the CLI ran
and gave no answer: `limit`, the time limit was reached without an
answer (in the resume, when one ran); `empty`, the CLI ended normally
with no answer (in the resume, when one ran); `denied`, agy ended
because an action was
denied; `usage_limit`, the provider refused further work until a stated
time; `cli_failure`, the CLI exited with an error not named here. Three
concern the trace and the session: `trace_unreadable`, the CLI's output
could not be parsed or lacks its end; `no_handle`, a resume or a
continue was due and the
attempt that created the session left no session handle, or, for
OpenCode, the session it left does not hold this run;
`handle_conflict`, that attempt's files held more than one handle, or a
later attempt reported another handle than the one it was passed. Six
are decided around the CLI: `prerequisite_failed`, something the runner
needs is missing or failed (among them a helper program, bash 5, jq
1.7, a `ps` that lists the processes, its settings file, its follow-up
texts, an absolute `HOME`, agy's settings file, the Codex sandbox probe,
OpenCode's checks of its rules and its session, git; the table
below names each);
`unsupported_version`, the OpenCode version guard refused (a version
that is not on the list of accepted ones, or a version command that failed,
did not answer or printed no version); `cancelled`,
a signal stopped the runner before or
while the CLI ran, or before a resume, or a step of the runner that
runs a program or forks a shell failed once a signal had arrived (a
read of its files, a write of the status or the answer, the claim, a
helper such as `realpath`), whatever that failure would have ended the run as
otherwise (see "Stopping a run");
`runner_failure`, the runner could not read or write one of its own
files, claim the prefix or start a command, with no signal behind the
failure, or could not write a file that its own shell writes with no
program (an attempt's files, OpenCode's config, the note of its private
server, agy's prompt copy, the
before snapshot, the earlier text), signal or not; or it could not
confirm that the CLI's processes had ended, or exited in a way nobody
planned; `usage_error`,
bad input (an argument, an edit-level run of OpenCode, a protected run
directory, a refused outside directory or project boundary,
a claimed prefix, files of the prefix that already exist, a before
snapshot already in the run directory of a run that takes one, a saved record
that a continue cannot continue, a prompt changed before a start-again),
or, for OpenCode, a git that ran and failed while the project boundary
was checked (its
`git rev-parse --local-env-vars` call, or the boundary query where a
`.git` lies above the directory); a `usage_error` is recorded in a
status file only when the checks before an OpenCode resume refuse, and
the resume is then unused;
`missing_cli`, the CLI is not on PATH. The runner prints the same list
with `outcomes`:

```
~/.claude/skills/app-external-agents/scripts/ext-run outcomes
```

| Outcome | Exit | What to report |
|---|---|---|
| `answered` | 0 | the answer from `<p>.out`, with the report's first line |
| `answered_after_resume` | 0 | the answer, that it came from the resume, the resume's reason (`resume_reason`: `limit` or `empty`) and both wall times |
| `limit` | 10 | that the limit was reached without an answer (the message names which limit), the attempts' wall times, and any earlier text, as unpublished text of a failed attempt, which may be cut off, never as the answer |
| `empty` | 11 | that the CLI ended without an answer, also after the resume, and any earlier text, as unpublished text of a failed attempt, which may be cut off, never as the answer |
| `denied` | 12 | the denied actions from `denied`, and the last lines of the attempt's standard error verbatim, including where agy says an allow-rule goes; for a refused file read, the rule shape agy's message gives. The skill never adds the rule: the owner decides, and a bundle is the way that needs none. Any earlier text, as unpublished text of a failed attempt, which may be cut off, never as the answer |
| `usage_limit` | 13 | the message, the reset time (`reset_at`) and the continue command. For Codex the limit is its `hit your usage limit` error and `reset_at` the time it states; for agy it is its quota error (`Individual quota reached` in the result's error, or `RESOURCE_EXHAUSTED (code 429)` on standard error) and `reset_at` the attempt's end plus the `Resets in` duration it states, as a local time. An OpenCode run never ends so today, because the runner knows no usage-limit error of OpenCode's: such a limit ends the run under another outcome, `cli_failure` for example, and no OpenCode run can be continued yet. `continue` waits for the owner's word: the runner never waits for a reset, and the session continues only when the owner says so. Before continuing an edit-level run whose status says `fresh_start: true`, compare the working tree with the before snapshot. Any earlier text, as unpublished text of a failed attempt, which may be cut off, never as the answer |
| `cli_failure` | 14 | the message, which carries the CLI's own error, and the last lines of the attempt's standard error verbatim. For agy's result whose status is not `SUCCESS` the message is `agy's result has status <status>: <agy's error>`, the status and the error each made one line of at most 300 characters (the status alone when the result holds no error text); agy can end so with exit status 0 and an empty standard error, and the message is then the only place outside the trace that holds its error. Any earlier text of the attempt (for agy the result's response, which can be a complete answer) is reported as the text of a failed attempt, never as an answer: unpublished, and possibly cut off. When that standard error cannot be read, the outcome still rests on the CLI's exit status, and the message says that the reason could not be read and names the file. After an OpenCode start-up failure nothing is started again by itself: the run may be started again under a new prefix (the full model id in place of the alias, or a new run directory). An error of OpenCode's provider about its key or sign-in ends here too: point the user to "Prerequisite" |
| `trace_unreadable` | 15 | the message, which says whether a line could not be parsed or the end is missing (agy's result, the finish of OpenCode's last message), and the attempt's standard output file, which holds the trace |
| `no_handle` | 16 | that the run could not be resumed or continued, the message, and the attempt files. For OpenCode the message can say that the session does not hold this run, and what differs; an answer that a resume or a continue had given by then (the last entry of `attempts` has the verdict `answered`) is in its trace, reported as unpublished text from a session not shown to be this run's, never as the answer |
| `handle_conflict` | 17 | the handles the message names, each made one line of at most 300 characters (the attempt's files hold them whole); nothing further is resumed. Any earlier text, as unpublished text of a failed attempt, which may be cut off, never as the answer |
| `prerequisite_failed` | 18 | what the message names, one of these: bash older than 5; a missing helper program; a jq older than 1.7 (one that does not take `--raw-output0`); a `ps` that does not list the processes (its `ps -A -o pid=,ppid=,pgid=,sid=,stat=` fails or does not show the runner's own process, checked once before anything starts, in a run and a continue alike, because every stop of a started command and the look for OpenCode's private server read that table); the settings file `scripts/ext-run.conf` missing or unreadable (or the runner's own directory, where it is looked for, not found), and for OpenCode an `OC_ACCEPTED_VERSIONS` in it that is empty or holds what is not a version; a `HOME` that is not an absolute path; a test setting of the runner (`EXT_RUN_GRACE`, `EXT_RUN_KILL_WAIT`, `EXT_RUN_PREFLIGHT_LIMIT`, `EXT_RUN_POLL`, `EXT_RUN_START_WAIT`) set in the environment to a value it refuses, or an `awk` that cannot convert one; the follow-up texts (`prompts/followup.md` missing, or one of its four sections missing or empty, found before any CLI starts, in a run and a continue alike); agy's settings file that cannot be read or is not one JSON object (an agy run, refused before it writes anything); the OpenCode agent file, when the config to inject cannot be built from it; OpenCode's rules check or session check, when `opencode debug agents` or `opencode session export` failed, did not end within the preflight limit or printed what is not JSON, or its answer could not be compared, and for the rules also when the agent is not resolved as injected (the message names the first difference; look for a managed configuration of OpenCode). After a resume or a continue that had answered by then, the text is in its trace, as for `no_handle`; git that did not answer or cannot be run, or whose `git rev-parse --local-env-vars` answered (status 0) with what is not a list of variable names or without `GIT_DIR`; git that failed in the before snapshot where a `.git` lies above the working directory, and, for Codex and agy, which ask git only there, a `git rev-parse --local-env-vars` call that failed, whether or not a `.git` lies above the working directory (git's reason is in the message, and the CLI was not started; for OpenCode, which asks git first for the project boundary, such a call that failed is a `usage_error`); or the Codex sandbox probe (then "Prerequisite", quoting `<run>/codex.probe.err`) |
| `unsupported_version` | 19 | the OpenCode version found and the accepted ones the message lists, and that a new version has to be accepted first (see "Accepted versions" under "Prerequisite"); when `opencode --version` failed, did not answer within the preflight limit or printed what is not a version, the message says so instead, and when it failed and its standard error could not be read, the message says that too and names the file |
| `cancelled` | 20 | that the run was stopped, and what the attempt files hold: an attempt's trace (agy, OpenCode) or standard output (Codex) may still hold a complete answer that was not published (`answer` null; for OpenCode also when the signal came before its session check was done), reported as unpublished text unless `<p>.out` holds it. When the message names a failure after the signal, that step of the runner failed once the signal had arrived, which is why the run ends `cancelled` and not under the failure's own outcome |
| `runner_failure` | 21 | the message and standard error. When the summary line names a status file, that file records the failure; when it ends `status: none`, see below. When an attempt answered and the answer could not be published (`cannot write the answer file`, for example), `answer` is null and the answer is still in the attempt's trace or standard output, reported as unpublished text |
| `usage_error` | 64 | the fault the message names. For an edit-level run of OpenCode, offer Codex or agy (see "Levels"); a protected run directory needs one elsewhere; a refused outside directory or project boundary, a Mercurial checkout included, needs a bundle; a git that ran and failed while OpenCode's project boundary was checked (its `git rev-parse --local-env-vars` call, or the boundary query where a `.git` lies above the directory) is reported with git's own reason, which the message quotes, rather than with a bundle as the remedy, and the repair, of git or of that repository, is the owner's; a before snapshot already in the run directory needs a new run directory; a claimed prefix comes with the runner's verdict on the claim's owner and, when that owner is not running or unknown, the command that removes the claim, which the owner decides on |
| `missing_cli` | 127 | which CLI is not on PATH |

A summary line that ends `status: none`. A `runner_failure` that no
status file records, or the `cancelled` that takes the place of one when
the failure behind it came after a stop signal and is one the signal
decides (see "Stopping a run"), and every outcome of an invocation that ended before it owned
a status file, end that way: then the report comes from the summary
line and standard error, and no status file on disk is this
invocation's record. Such a `runner_failure`, or such a `cancelled`,
puts the status object, as far as it is known, on the last line of
standard error as one line of JSON; a status file of this prefix that
still says `running` was left by this invocation and is not its record
either, nor is one that a signal to the runner's process group left
holding another outcome, by stopping the status write just after the
file was renamed into place (it holds what that write carried, the
final outcome when it was the run's last write). A `continue` that ended in
its checks of the saved record or in its preflight, before its attempt,
writes no status: the saved status file stays byte for byte as it was.
When such a continue ends `runner_failure` (or `cancelled` in its
place), its JSON line on standard
error carries that outcome and phase `preflight`, or phase
`continue` when the failure came at its first write of the status file:
while it prepared that write, which is not expected in practice, or
when the file could not be written, the saved one staying as it was
(unless a signal to the process group stopped that write after the
rename: the file then holds this invocation's `running` object, and the
run can no longer be continued);
once the runner has found the saved record to be a usage limit, the line also
carries the earlier run's fields, while the file on disk still says
`usage_limit`. That line describes this invocation, not the saved
record. Whether the run can be continued later depends on where the
fault the message names lies:

- Outside the run's files: the command line (a run directory or `--cli`
  that names no status file, or a `--cli` other than the one the status
  file was written for), a run directory that a variable such as
  `OPENCODE_CONFIG_DIR` now makes a protected one, a claimed
  prefix, a missing CLI, a prerequisite
  (any the `prerequisite_failed` row names, apart from agy's settings
  file and the before snapshot, which a continue neither reads nor
  takes), for OpenCode a `git rev-parse --local-env-vars` call that
  failed (a `usage_error`), an OpenCode
  version the guard refused, a process group, a session or a private
  server of OpenCode's that outlived
  the kill, or a signal (a `cancelled` whose message names, after the
  signal, a check of the record or the prompt that failed with it is
  this case too). A record that could be continued before still can be: once
  the fault is cleared, the same continue command is checked afresh.
- In the files and directories around the record: the recorded working
  directory is gone or not a directory; files of the attempts the
  continue would write already exist; the prompt changed since the
  first attempt, when the continue starts afresh; for OpenCode, a
  recorded outside directory, or the project boundary of the recorded
  working directory, is now refused; the files of the attempt that
  created the session cannot be read for its handle (`runner_failure`,
  the message naming that attempt). Every retry is refused or fails the
  same way until that is fixed, for example the directory or the prompt
  restored, the files moved aside or made readable again, which the
  owner decides on.
- In the record or the session it names: a status file that cannot be
  read as one JSON object, is incomplete, contradicts itself or does not
  match the CLI's kind or prefix; an outcome other than `usage_limit` (a
  run that ended otherwise, or one that still says `running` because a
  kill signal or a power loss stopped it); for OpenCode, a recorded edit
  level, or an effort that is not one word without `#` or `/`; files of
  the attempt that
  created the session that hold no session handle or more than one
  (`no_handle`, `handle_conflict`); an OpenCode session that does not
  hold this run (`no_handle`). The runner never changes a saved
  record, so such a run cannot be continued at all, except that a
  session OpenCode did not find can be there again later.

The continue. It repeats the phase that the usage limit cut off. A cut
off first attempt is continued in the same session at its original
level, with the continue text and the full first-attempt limit, and may
be followed by the one resume; OpenCode's session is checked first (see
step 6). A cut off resume is continued at the read
level with the same write-now text and the resume limit, and no further
resume. When the limit refused the first attempt before its first model
turn (`fresh_start` is true), there is no session to continue, so the
continue starts the first attempt again with the original prompt, which
must not have changed since (`prompt_sha256`). A continue takes the
working directory, level, limits, outside directories, model and effort
from the status file, so it can be started from anywhere:

```
~/.claude/skills/app-external-agents/scripts/ext-run continue --cli <name> --run-dir <run>
```

A continue that ends in a usage limit again can be continued again.

## Report

One section per run, under the CLI name, or for OpenCode under the alias
or the full model id. The first line of each section is this template,
every field filled in from the status file, on every run including
failed ones; a value the status file does not hold is written `unknown`.
A section without it is incomplete:

```
Codex <version>: <model>, effort <effort>. <tokens> tokens, <wall> s. Session <handle> (ext-run continue --cli codex --run-dir <run>).
agy: <model>. <total> tokens (<input> in, <output> out, <thinking> thinking), <wall> s, <turns> turn(s). Conversation <handle> (ext-run continue --cli agy --run-dir <run>).
<name>: <model> via opencode <version>, variant <effort>. <total> tokens (<input> in, <output> out, <reasoning> reasoning, <cached> cached, <cache_written> cache written), $<cost>, <wall> s, <steps> step(s). Session <handle> (ext-run continue --cli <name> --run-dir <run>).
```

The continue command stands in the parentheses in place of the CLI's
bare command, which would run without the runner's follow-up texts,
limits, classification and status file; it is written only when the
outcome is `usage_limit`, the one outcome a continue accepts, and
otherwise left out with its parentheses. In the OpenCode line,
`, variant <effort>` is written only when the user named an effort, and
otherwise left out.

| Field | Codex | agy | OpenCode |
|---|---|---|---|
| model | `reported.model`; else `requested.model` followed by "(requested, not reported)" | `reported.model`, which agy reports only when `--model` was passed; else `requested.model` followed by "(requested, not reported)"; without `--model`, `configured_model` followed by "(configured default, not reported)" | `oc_model` followed by "(requested, not reported)" |
| effort | `reported.effort`; else `requested.effort` followed by "(requested, not reported)" | none: the model id carries it | `requested.effort` as ", variant <value>" after the version, only when it was named |
| tokens | `tokens.reported`, one value per attempt as Codex printed it, never added up, because whether Codex counts across a resume is not established | `tokens`: `total`, `input`, `output`, `thinking` and `turns`, from the last result event (agy reports a conversation's running total) | `tokens`: `total` (the sum of the next five), `input`, `output`, `reasoning`, `cached`, `cache_written`, `cost` and `steps`, summed over the attempts; for the two aliases a cost of 0, which every finished step of both reported on 2.6.7 (seen), is written `$0 (plan)` |
| wall | `attempts[].wall`, one value per attempt with its phase when there is more than one | the same | the same |
| handle | `handle` | the same | the same |
| version | `versions.preflight`, the version Codex printed above the header of the first attempt; a later attempt's is in `versions.later`, named only when it differs. It is recorded, not checked | none | `versions.preflight`, always an accepted one when an attempt ran; a later attempt's is in `versions.later`, named only when it differs |
| outside directories (after the first line) | `allow_dirs` is `[]`: Codex is given none and reads anywhere | `allow_dirs`: exactly the directories its prompt copy names to be read with shell commands, by their real paths; one inside the working directory or under a file-reading directory is not named and not listed | `allow_dirs`: the directories it was granted, by their canonical paths |
| snapshot notes (after the first line) | `notes`: the before snapshot's notes, `not a git repository: no before snapshot`, `the working directory is in a git repository but not in a work tree: no before snapshot`, `the working directory is ignored by its git work tree: no before snapshot` or `no commit yet: before.diff is empty`, also joined after the message; a continue keeps them and repeats them after its own message; empty when there are none | the same | none: an OpenCode run takes no snapshot |

After the first line, as they apply:

- the outcome and its message (`outcome`, `message`), as the
  "Outcomes" table says;
- when a resume ran, its reason (`resume_reason`) and both wall times;
- earlier text, per attempt (`attempts[].earlier_text`, a file in the
  run directory, and `earlier_text_bytes`): say that it exists and where.
  Read it before relaying the answer, because a model may have written
  findings in a message before its last one. An OpenCode attempt that
  did not answer leaves its last message in the trace alone, unless that
  message finished with tool calls, so look there too. agy's earlier text
  is the response of an attempt that did not answer, and it can be a complete
  answer, as in the run of 2026-11-21: name it as unpublished text of a
  failed attempt, which may be cut off, never as the answer;
- denied calls, verbatim from `denied` (the attempt, the tool, its input
  and the error), and what the task lost by them. For OpenCode these are
  the calls its rules refused (seen). A call of a tool the model does not
  have, a shell for example, fails with other words and is in the trace
  alone (seen). A read or a search refused outside the project works in a
  new run that is given that directory with `--allow-dir` (seen for a
  read), unless step 6 rules the directory out, or from a bundle; no run
  opens a `.env` file for the file-reading tool;
- skipped trace lines (`attempts[].skipped_lines` above 0): lines of the
  trace that did not begin with `{`, such as a warning, which the runner
  skipped;
- for agy and for edit-level runs, in a git work tree: show the status
  in the form the snapshot took it, from the run's working directory
  (`cwd` in the status file, `<cwd>` below),
  `git -C <cwd> -c color.status=false status --short -uall`, and compare
  it with that run's `<run>/before.txt`. Mark which entries are new, flag
  every path present in both as possibly touched by the agent and mixed
  with earlier changes (for tracked paths the earlier diff is in
  `<run>/before.diff`; untracked paths have no saved content, and in a
  repository without a commit `before.diff` stays empty), and summarize
  the diff, taken in the form of `before.diff`:
  `git -C <cwd> -c diff.relative=false diff --no-ext-diff --no-textconv --no-color HEAD`.
  A plain `git status` or `git diff` can differ from the snapshot where
  the project's configuration forces colour or sets `diff.relative`.
  An unchanged status does not show that nothing was written: a change
  to a file that
  was already changed or untracked, to an ignored file, or outside the
  repository does not show in it. When `notes` says there was no git
  repository (no `.git` above the working directory), that the working
  directory is in a git repository but not in a work tree, or that the
  work tree ignores the working directory, say that there is no snapshot
  and why, also after a continue; in an ignored working directory
  `git status` shows nothing the CLI wrote there, so it is not compared;
- paths into a bundle, mapped back to the originals.

When more than one answered, compare them all: where they agree, where
they differ, and your own position on each point. List every decision a
reviewer would reopen, with how many reviewers reopened it and your own
position after reading the code or document; put each one to the owner,
and dismiss none because it had been decided. Read the code before
agreeing with a claim about it, because an answer from another model is a
claim, not evidence, and check a reviewer's statement about evidence
against the evidence before repeating it.

## Platform

The runner and every command here are bash. The runner needs bash 5 or
later (its clock is `EPOCHREALTIME`), `jq` 1.7 or later (it reads lists
ended by NUL bytes with jq's `--raw-output0`, which jq 1.6, still shipped
by Ubuntu 22.04 and Debian 12, lacks), and `timeout` (with `-k`),
`setsid`, `realpath`, `ps`, `sha256sum` and `awk` on PATH, with a `ps`
that lists the processes with their parent, group and session (procps's
does), and a `HOME` that is an absolute path;
when bash is older, jq does not take `--raw-output0`,
`ps -A -o pid=,ppid=,pgid=,sid=,stat=` does not show the runner's own
process, `HOME` is not absolute
or a program is missing, it ends `prerequisite_failed` before anything
starts and names what is missing. `timeout` and `realpath` may be GNU's or the Rust coreutils
(uutils). git is asked for OpenCode's project boundary and the before
snapshot; a git that cannot be run, that does not answer within the
preflight limit of one minute, or whose `git rev-parse --local-env-vars`
exits 0 without a list of variable names that includes `GIT_DIR`
(every git lists it), is `prerequisite_failed` as well, and so is a git
that fails in the before snapshot where a `.git` lies above the working
directory. A `git rev-parse --local-env-vars` call that runs and fails
is `prerequisite_failed` for Codex and agy, which ask git only in the
before snapshot, and `usage_error` for OpenCode, which asks git first
for the project boundary, before the run or the continue owns its status
file. The
runner was built and tested on Linux. macOS ships bash 3.2 and no
`setsid`, so it needs bash 5, coreutils and util-linux installed; it has
no `/proc` either, by which the runner notes OpenCode's private server,
so there that server would be neither noted nor stopped, with no message.
On
Windows the runner would run in Git Bash, where the `timeout` on PATH
must be Git Bash's copy, not `C:\Windows\System32\timeout.exe`, which is
a different program. Neither macOS nor Git Bash on Windows was checked.

## Prerequisite

Codex runs model commands in a platform sandbox. Before a Codex run
starts, and before a continue of one, the runner probes it (Codex's
`sandbox` subcommand, running `true`) under the preflight limit. A
missing Codex is found by the runner's own lookup on PATH and ends
`missing_cli`; it is never read off the probe's exit status. When the
probe fails, Codex is not started and the run ends `prerequisite_failed`
with the probe's exit status and the last line of its standard error,
which is in `<run>/codex.probe.err`; when that file cannot be read, the
message says so and names it. Point the user to this section and quote
that file. What the sandbox needs:

- macOS: nothing; Codex uses the built-in Seatbelt framework.
- Windows, native: Codex uses the Windows sandbox. Its preferred
  `elevated` mode needs a one-time administrator-approved setup
  (`/setup-default-sandbox` in interactive Codex); `unelevated` is the
  weaker fallback. Under WSL2 the Linux rules apply.
- Linux and WSL2: `bubblewrap` (`bwrap`) from the distribution. Ubuntu
  24.04 also restricts unprivileged user namespaces through AppArmor,
  so the sandbox fails with
  `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted` until
  the `bwrap-userns-restrict` profile from `apparmor-profiles` is
  installed into `/etc/apparmor.d` and loaded, as the Codex sandbox
  documentation describes.

For OpenCode there is no sandbox to probe. Before each attempt the
runner checks its version, the rules it resolves (see "Levels") and,
where the attempt goes on in a session, that session (step 6).

Accepted versions. The runner runs only the OpenCode versions listed as
`OC_ACCEPTED_VERSIONS` in `scripts/ext-run.conf`. Every other one, a
later release of the same major version included, ends
`unsupported_version`, and so does a version command that fails, does
not answer within the preflight limit or prints what is not a version:
an update can put a tool under a permission the agent already has, and
the rules then look the same (read). A version joins the list on the
owner's word, after the acceptance checks of
`2026-12-31-external-agents-opencode-2-design.md` have passed on it.
An automatic update of OpenCode can therefore end every run on it from
one day to the next: report the version found, and leave the list and
OpenCode's settings to the owner.

The two aliases, `deepseek` and `qwen`, need one subscription, the
Alibaba Model Studio Token Plan. Its key was entered on 2026-10-02,
before OpenCode 2, with `opencode auth login` (provider "Alibaba Token
Plan", key `ALIBABA_TOKEN_PLAN_API_KEY`); on 2.6.7 both aliases answered
(seen), and a sign-in was not tried. An error of OpenCode's about a
missing or rejected key ends the run `cli_failure`, in words that were
not seen on 2.6.7; report it and point the user to
this section. Never enter, read or print a key.
