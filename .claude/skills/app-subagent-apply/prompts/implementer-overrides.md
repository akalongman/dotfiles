
## Overrides from app-subagent-apply

These lines take precedence over the superpowers:subagent-driven-development
template your dispatch was composed from, wherever they differ.

- Unit naming: for an OpenSpec source the unit is one `## N.` section of
  `tasks.md` (N may carry a letter suffix, `2b`); its files are
  `section-N-brief.md` and `section-N-report.md`. Plan sources keep
  `task-N-*`.
- Never tick `tasks.md`. The controller marks progress after the review.
- Commit as you go on the current branch, path-limited: stage explicit
  paths and commit with `git add <paths> && git commit -F <file> -- <paths>`,
  the message in a file outside the working tree, per
  `~/.claude/rules/git.md`. Never `git add -A`, `git add .` or
  `git commit -a`; never create, switch or rename a branch or worktree;
  never push.
- Run the tests that cover the files you changed, not the whole suite,
  unless the constraints file names the suite command as the gate.
- Never print a secret (database password, token, key) into tool output;
  read connection details from the environment without echoing them.
- Never override commit signing, in any repository, a throwaway probe
  repository in the scratchpad included: no `commit.gpgsign false`, no
  `-c commit.gpgsign=false`, no `--no-gpg-sign`; a probe that needs a
  commit lets the configured signing run (2026-11-16, an implementer's
  probe repository during an apply run).
- Never route around a refused or denied command: not by building a
  refused word from pieces, a variable, an alias, an encoding or another
  tool. Report the refusal and go on without that command (2026-12-13,
  an implementer built a denied name from pieces; the classifier refused
  it).
