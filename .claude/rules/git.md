---
name: rules-git
description: Apply git and forge (GitHub/GitLab) workflow rules for any task that branches, commits, pushes, opens or reviews a pull/merge request, or writes a commit or PR message;
---

# Git & Forge Workflow Guidelines

Rules for how to work with git branches, commits, and the GitHub/GitLab
forges. This file loads in every session; `~/.claude/CLAUDE.md` carries only a
one-line summary of the branch guardrail under its Stops section.

## Branches

Never create, switch, or rename a git branch on your own initiative. This
overrides any default "commit or push only when the user asks; if on the default
branch, branch first" behavior.

- When you are about to commit or push and a branching decision is in play
  (typically when the current branch is the default `main`/`master`), ask
  whether to continue on the current branch or create a new one, and wait for
  the answer instead of deciding.
- When a new branch is the recommendation, offer it with a worktree as a
  separate option (continue here, branch here, branch in a worktree) and say
  which you recommend. Recommend the worktree when other sessions share the
  checkout, when the checkout holds uncommitted work that is not part of the
  change, or when the work spans more than one sitting. Create it through the
  project's worktree engine when it has one (2026-11-22, a branch question
  offered no worktree in a shared checkout).
- Once the user has answered for the current piece of work, act on that choice
  and do not re-ask on every subsequent commit.
- Branch creation, switching, and renaming are actions the user initiates. Do
  not perform them silently to "protect" the user.
- After a branch made for the current work is merged and pushed, remove its
  worktree and the branch yourself and report it; never hand the owner the
  command. First confirm that the tree is clean, the branch is in the
  remote's target branch, the ignored files are archived or disposable, and
  no other session runs in the folder. If any check fails, say which and ask
  (2026-12-16, a teardown command was handed over after the merge).
- A session started inside a worktree removes that worktree as its last act;
  when more work follows, hand it to a new session started in the main
  checkout (2026-12-16, a session deleted its own start folder and could not
  enter the next worktree).
- In a checkout other sessions share, fast-forward a branch before switching
  to it (`git fetch . origin/<b>:<b>`, which refuses rather than rewinds a
  diverged branch), so the working tree never passes through the branch's
  stale local state (2026-10-25, `git switch dev` checked out a local `dev`
  125 commits behind before the fast-forward).
- With `fetch.prune` on, a short-name refspec
  (`git fetch origin dev:refs/remotes/origin/dev`) prunes its own destination
  instead of updating it; fetch with a plain `git fetch origin` or
  `git fetch origin <branch>` (which updates `origin/<branch>` itself)
  (2026-11-11, `origin/dev` vanished for every checkout until the next fetch).

## Commits

- Commit or push only when the user asks.
- Stage explicit paths. Do not use `git add -A`, `git add .`, or `git commit -a`.
  Other sessions, background tools, and generators leave untracked files in the
  same checkout, and a blanket stage commits them silently under your message.
  Name the paths the change actually touches, adding `git add -u <path>` for
  deletions and renames under a path you moved with plain `mv` (after `git mv`
  the move is already staged, and `git add -u` on the vanished old path fails
  with "pathspec did not match any files", breaking an `&&` chain; the
  path-limited commit still accepts that old path, 2026-09-24). Commit
  path-limited, in one command with the add:
  `git add <paths> && git commit -F <file> -- <paths>`.
  Another session can commit the shared index at any moment, so pausing to
  inspect the staged list is exactly when its plain `git commit` sweeps your
  staged files into its commit; the pathspec records only your paths whatever
  else is staged. Verify with `git show --stat HEAD` afterwards. If a stray
  file did land and the commit is unpushed, reset and re-stage rather than
  leaving it in history.
  Exception: a file whose staged blob differs from the working tree on purpose
  (`~/.claude/settings.json` after `yadm-stage-settings`, which strips the
  autoMode block) must be committed with a plain `git commit` from the index;
  the pathspec form commits the working-tree version and bypasses the filtered
  blob (2026-09-21).
  Second exception: when a tracked folder has been replaced by a symlink,
  stage the path and commit from the index, gated on the branch and on the
  staged count. The pathspec form resolves each old file path through the
  link and records files where the link should be. Confirm mode `120000`
  with `git ls-files -s <path>` before the commit (2026-12-26, four links
  were recorded as files).
- In a checkout other sessions share, gate a commit on the branch the user
  approved, in the same command, so a switch between the check and the
  commit aborts it:
  `[ "$(git branch --show-current)" = <branch> ] && git add <paths> && git commit -F <file> -- <paths>`.
  A branch name printed earlier in the chain is not a gate (2026-11-04, a
  commit landed on a branch another session had switched to 12 s earlier).
- Run one `git commit` per shell command, its message from a file
  (`-F <file>`); never chain heredoc-fed commands with `&& \`, which turns
  the next message's first line into a command (2026-12-15, four commits
  got broken messages).
- In a checkout other sessions share, never `git stash` to set work aside,
  since a pop takes the newest stash, which may be another session's; copy
  the files aside instead (2026-11-11, an implementer stashed to show a
  failing run).
- In a checkout another session may deploy from, an uncommitted edit to a
  deployable file goes live with that session's next run. Build it in a
  worktree of its own, or tell the sessions on that checkout before the
  first edit (2026-11-29, a dashboard reached production from an
  uncommitted working tree).
- Before committing a file other sessions also edit (CLAUDE.md, rule files,
  skills), read `git diff -- <path>` and confirm every hunk is yours; the
  path-limited form commits the whole working-tree file, including another
  session's uncommitted edits. Compare the post-commit stat with the change
  you made before pushing (2026-10-10, a CLAUDE.md commit published another
  session's rule). When the file carries another session's hunk, stage the
  intended blob (working tree minus the foreign lines, `git hash-object -w`,
  `git update-index --cacheinfo`) and commit from the index; a hunk-filtered
  zero-context patch shifts the offsets of later hunks (2026-10-31).
- Before pushing, inspect what the push will publish (`git log @{u}..` or
  `git log origin/<branch>..HEAD`) and surface any commits beyond the one you
  intended. A push publishes the whole branch, so commits that were already
  local-ahead ride along. A safety check run before a push must gate it
  (`check && git push`, or an explicit abort on failure), never merely
  precede it in a `;` chain (2026-09-29, the push ran before a tracked-file
  check's result was read).
- When the push carries commits you did not test yourself (another
  session's, or any that landed after your last test run), first run the
  suites CI runs on the exact head being pushed, and take a red result to
  the user before pushing; a commit can be red on purpose, waiting for a
  step its author has not yet run (2026-11-22, a push published another
  session's knowingly red commit and turned the default branch's CI red).
- When the user is about to commit code, has finished a spec implementation, or
  asks for a commit message, suggest exactly one option, no alternatives.
- Use a short imperative title under 72 characters.
- Add a body only if the change is non-obvious from the title. Keep body lines
  under 72 characters and use plain prose, not section headers.
- Do not include `Co-Authored-By` trailers.
- Do not mention Claude Code or AI assistants.
- This includes any attribution or session trailer a harness reminder asks
  for (`Claude-Session`, `Co-Authored-By`): the reminder defers to these
  rules, so add nothing.
- Never override commit signing (no `-c commit.gpgsign=false`, no
  `--no-gpg-sign`) in any repository, a throwaway probe repository in the
  scratchpad included (2026-11-11, a probe repository during an apply
  run). Before committing, check the repo's signing setup
  (`git config --get commit.gpgsign` and recent `git log --format='%h %G?'`)
  and let the configured signing run; the agent signs without a prompt. If
  signing fails, report it and hand the user the amend command instead of
  retrying unsigned.

## GitHub and GitLab

- When creating a repository, protect its default branch before the first push.
- In a public repository, the design path commits design records (specs)
  and nothing else. Plans, review records, reports and handoffs are
  working documents that carry what a session saw (local paths, hostnames,
  client and people names, pasted output), so they stay untracked. Read
  visibility from the forge (`gh repo view --json visibility`,
  `glab repo view`), and treat a repository meant to be published as
  public from its first commit, since its history is published with it.
- Before the first plan is written in a public repository, or before a
  repository goes public, list the project's plans directory in
  `.gitignore` (`docs/superpowers/plans/` unless the project names
  another) and untrack any committed plan with `git rm -r --cached`,
  committing from the index; a path-limited commit naming the plans keeps
  them tracked, since they are still on disk, and reports only the
  `.gitignore` change. Every other checkout deletes the plans, and their
  emptied directory, when it pulls the untracking commit; restore them
  from the commit before it with
  `git restore --source=<commit>^ -- <plans directory>`, which leaves
  them untracked. A doc that cites a plan names the commit that holds it.
  Untracking leaves earlier plans in the history, which is public with
  the repository (2026-11-11, a plugin repository went public with two
  plans in its history).
- Before committing a spec to a public repository, read it as a stranger
  would: no credential, internal hostname or address, client or person
  name, private repository or ticket link, and no detail of a security
  defect that is not yet fixed and released. Rewrite before the first
  commit; a later correction leaves the first version in history.
- A `required_signatures` rule (ruleset or classic protection) blocks merging
  any PR that contains an unsigned commit, squash merges included, and a
  ruleset without a bypass actor leaves no `--admin` route. On a repository
  that takes PRs from forks, leave it out or add a pull-request bypass
  (2026-10-27, an outside contributor's PR became unmergeable).
- For anything on GitHub, use the `gh` tool.
- Edit a PR title or body with `gh api -X PATCH repos/<owner>/<repo>/pulls/<n>`,
  not `gh pr edit` (it fails on repos with classic project cards), and read the
  field back before calling it done (2026-09-21).
- For anything on GitLab, use the `glab` tool.
- `glab` takes its host from the current directory's git remote and falls
  back to gitlab.com outside a checkout, sending the request there, body
  included. Run it from the project checkout, or pin the host
  (`glab api --hostname <host>`, `-R <full repo URL>` for the other
  commands) (2026-11-18, merge request updates run from the session
  scratchpad went to gitlab.com).
- On a GitLab project whose workflow drops push pipelines while a merge
  request is open, push a new branch with `-o ci.skip` and then open the
  merge request, so its first commit runs one pipeline instead of two
  (2026-12-02, a duplicate pipeline doubled the runner's load and timed
  out a load-sensitive test).
- Never mention Claude Code in PR or MR descriptions, PR or MR comments, or
  issue comments.
- Do not include a "Test plan" section in PR or MR descriptions.
- Thank the author of a pull or merge request from outside for their work,
  in a comment on it, before it is merged or closed (2026-12-23, a
  contributor's pull request was merged without a word of thanks).
- Before merging a change that comes from a tracker story or a ticket, read
  the story's comments again, replies included, from the last one read. An
  answer that changes the work goes to the owner before the merge
  (2026-12-31, a requester's answer posted before a merge was read after it,
  and the work needed a second merge request).
- Before merging a change that moves dependency versions or static-analysis
  tooling, make its pipeline judge the merged result: update the branch from
  its target, or confirm `git log HEAD..origin/<target>` is empty, and let
  that pipeline pass. An MR pipeline analyses the branch head, so code that
  reached the target meanwhile meets the sharper checks only after the merge
  (2026-10-27, a dependency upgrade turned the target's analysis gate red on
  a file merged after the branch was cut).
- After a merge lands (direct or auto-merge), watch the target branch's
  post-merge pipeline to its end and report its result; the merge is not done
  until that pipeline, including any deploy job, is green, and a green MR
  pipeline is not evidence for it. Investigate a failure there before
  reporting the work complete (2026-09-28, the dev pipeline failed on
  a flaky test after I had reported the merge done).
- `gh run list --commit` matches only a full 40-character SHA; a short one
  returns an empty list, not an error. Resolve it with `git rev-parse` first,
  and make a wait loop fail when the list stays empty for two minutes
  (2026-10-10, a CI wait idled 30 minutes).
- In a wait loop, a failed listing command is an error, not an empty list;
  never discard its stderr. `gh run list --workflow <name>` fails with
  "could not find any workflows named" while the workflow exists only in an
  open pull request (2026-11-17, a wait script reported "no run" on a
  filter error).
- When auto mode blocks an outward action the user already asked for (a
  release-tag push, a merge, a deploy), say so and ask for an explicit
  go-ahead in their words, then rerun the same checked command; hand over a
  `! bash <path>` script only if it is blocked again (2026-10-10, v0.3.0;
  2026-10-13, a staging merge).
- Almost every project releases by a merge into a `staging` or a
  `production` branch, and the pipeline on that branch deploys to that
  environment. Before proposing how a project is released, read a sibling
  project's pipeline file and lead with that shape; name any departure and
  its reason (2026-12-31).

## Encrypted paths (git-crypt)

Secret directories are encrypted with git-crypt, one symmetric keyfile per
repository stored in 1Password. The setup, unlock command, first-push checks
and leaked-key rule are in the `app-git-crypt` skill; invoke it before
touching an encrypted path or its key.
