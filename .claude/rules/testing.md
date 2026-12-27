---
name: rules-testing
description: Apply when running, diagnosing, or designing automated tests in any language.
paths:
  - "**/tests/**"
  - "**/test/**"
  - "**/spec/**"
  - "**/*Test.php"
  - "**/*.test.*"
  - "**/*.spec.*"
  - "**/*_test.rs"
  - "**/*_test.go"
  - "**/phpunit.xml"
  - "**/phpunit.xml.dist"
  - "**/Pest.php"
  - "**/jest.config.*"
  - "**/vitest.config.*"
---

# Testing Discipline

Rules that apply to any test suite, in any language. Language-specific
testing conventions live in the matching language rule file (for example the
Testing section of `php.md`).

## Diagnosing a failing run

When a test run fails, establish whether the cause is the code or the test
environment before naming a cause, and prefer a cheap direct measurement over a
plausible story.

- The signature of polluted shared state is a scatter of failures across
  unrelated areas, typically list or count assertions on reference tables
  (degrees, currencies, statuses), with no connection to what changed. Measure
  it: query the committed row counts of those tables from a separate
  connection and compare against what a freshly migrated database should hold.
  Rows visible from another connection were committed, so a non-zero count is
  the proof.
- Assume every full-suite run leaves committed residue, whether it was killed
  or finished normally. Reset the test database before any run whose result
  you intend to act on, and reset and re-run before touching application code.
- Never truncate a failing run's output; the failure messages are the evidence.
- Read every failure before naming a cause. N failures are not automatically
  one cause, and generalising from the first stack trace produces a confident
  fix for a problem that was never there. After a fix, re-read the new
  failures instead of assuming the remaining ones are the old ones.
- Never edit source while a validation run is in flight; the runner loads code
  from the working tree as it goes, so tests before and after the edit run
  different code.
- Verify claimed shared state instead of recalling it; per-worktree or per-job
  database cloning may already isolate what a note says is shared.
- Run a suite in the foreground, or from a shell with job control
  (`set -m`). A background job (`&`) of a non-interactive shell starts with
  SIGINT ignored, every child inherits that across `exec`, and a shell cannot
  trap a signal ignored on entry, so a test that interrupts a child sees it
  end on the escalation instead (exit -15, not 130). A parallel harness
  checks the `SigIgn` mask in `/proc/self/status` before its first step
  (2026-11-23, four stop tests failed only in a parallel local CI run).

## Designing a regression test

A regression test can only turn red on a decision made by the code it drives.
Before designing a reproduction, name the exact boundary where the wrong value
is chosen (the caller that hands over leaked state, the request that picks the
wrong tenant) and drive that unit. If the test supplies the disputed value
itself (a probe fed its target, a service fed its scope), the defect sits
outside the test's reach and the test is green on buggy code.

This also decides commit order: a red-then-green sequence needs the
reproduction against unchanged code first, never a behaviour-preserving
extraction that changes the tested constructor between red and green
(2026-09-12, a probe-level test that chose its own target could never
fail).

A mutation check (break the code on purpose, watch the test turn red) proves
something only when the mutation applied. Before reading the mutated run's
result, confirm the target changed (a non-empty `git diff` of it, or a checksum
that differs from the original), and stop when it did not: a mutated run
against an unchanged file is the original run again, and its result says
nothing about the test (2026-10-20, a mutation script crashed on the last
job, left the YAML untouched, and the "mutated" run passed). Confirm also
that the change reached what runs: for compiled code, the built class or
artifact contains it, since a block comment or a dead branch can swallow an
edit (2026-12-20, a probe method inserted at a file's last brace landed in a
trailing block comment, and the run reported nothing new).

In Python, run each mutant, and the run after the original is restored, with
a fresh `PYTHONPYCACHEPREFIX` (or `-B`). The interpreter reuses a cached `.pyc`
whose recorded source modification time (in whole seconds) and size match, so
a file of the same size written within the same second, mutant or restored
original, runs the previous bytecode (2026-11-09, a gate run after a mutation
check failed three tests on the mutant's cached bytecode).

## Fakes for credentialed tools

A suite that shadows a credentialed CLI (`op`, `aws`, `gh`, `glab`) with a
fake on PATH must stop when the fake is missing: guard the copy or the PATH
setup with an explicit exit, because a silent failure leaves the real binary
first on PATH and the suite runs against the real account. Whenever the
setup of such a suite changes (a fixture path, the PATH line, the copy), run
it with the real binary blocked by a failing stub placed behind the fakes on
PATH, and confirm the stub was never hit (2026-10-26, a renamed fixture path
let `op` export the real vaults for eight minutes).

## Data commits

A commit that changes a committed data file a test reads (an import's input,
a seed sheet, a fixture) runs those tests before it is made; a data-only
commit is not exempt from the gate (2026-11-09, two data loads broke 9 tests
that read the committed file).
