---
name: rules-openspec
description: Apply these rules when a project has an `openspec/` directory.
paths:
  - "openspec/**"
  - "**/openspec/**"
---

# OpenSpec Project Conventions

## The constitution lives in CLAUDE.md

The project's `CLAUDE.md` is the OpenSpec constitution. It is the single source of truth for:

- Tech stack and infrastructure
- Architectural patterns and request lifecycle
- Coding conventions and naming rules
- Authentication tiers, routing conventions, module boundaries
- Commands for development, testing, and tooling

Do not re-derive or contradict the constitution inside `openspec/` files.

## CLAUDE.md uses Progressive Disclosure

CLAUDE.md is a thin orientation layer, not a rule encyclopedia. Most rule detail belongs in capability specs under `openspec/specs/<capability>/spec.md`. CLAUDE.md points to those specs from a single dictionary table; the detail lives in the spec.

**Stays inline in CLAUDE.md:**

- Tech stack and infrastructure list (one short section).
- Layered architecture overview (the diagram + 1-2 lines per layer).
- Coarse "when to use" decisions (e.g. Service vs Action) that orient a reader.
- Operational essentials a developer types or pastes: command list (`composer test`, `composer phpcs`, etc.), test auth-helper code blocks, response-assertion enumerations.
- Domain Concepts intros: 1-2 lines per entity, NOT the detailed behavior.
- Code Style + Commands block.
- The dictionary table itself (the index that points to every spec, capability, and domain term).

**Moves to a capability spec:**

- Rule narratives with their own enforcement story (CI gate, runtime error, code review focus).
- Multi-rule clusters with worked examples (e.g. "API resources" covering attributes-vs-relationships, includeXxx pattern, threading context, named-arg gotcha, all in one spec).
- Gotchas with WHY explanations (YAML colon-space mapping error, lodash named-arg dispatch, silent failure modes).
- Verification protocols (e.g. "run `composer docs` and treat as blocking").
- Anything that needs WHEN/THEN scenarios to fully describe the contract.

**Dictionary table format** in CLAUDE.md:

```markdown
## Dictionary

For canonical detail, read the cited capability spec under `openspec/specs/<name>/spec.md`. Rules below are summaries; the spec is the source of truth.

| Term or topic | Where | One-line rule |
|---|---|---|
| <Topic name> | `<capability>` | <one-line summary capturing the most-cited rule and any gotcha keyword> |
| <Domain term> | `<capability>` (no spec yet) | <the one rule a reader must know about this entity> |
```

"Where" is the capability name from the map in `openspec/config.yaml`, marked "no spec yet" when that capability has no `spec.md` so far. A row exists because there is a rule, not because there is a file. The rule column stays under about 40 words and must be self-contained enough that a reader who never opens the spec still grasps the headline rule. The spec carries the detail, scenarios, and rationale. The `app-compact-constitution` skill audits and maintains this table.

**Extracting existing inline convention is fine.** The "do not stub empty specs" rule (in Bootstrapping below) is specifically about empty stubs that force artificial `ADDED Requirements` deltas. Extracting an existing body of inline CLAUDE.md convention into a born-populated spec is a real change with real content: run a normal `/openspec-propose` → `/openspec-apply-change` → `/openspec-archive-change` cycle for the extraction. If you find yourself about to add 5+ lines of rule detail to CLAUDE.md, that's a signal to extract instead: add a row to the dictionary table and put the detail in a new (or existing) spec.

## What belongs in `openspec/config.yaml`

Keep the file minimal and OpenSpec-native. Include only:

- A one-paragraph project summary (so a proposal reader knows which project this is).
- A pointer stating that `CLAUDE.md` is the constitution.
- A **capability map**: kebab-case capability names with one-line descriptions. This map is the taxonomy for `openspec/specs/<capability>/spec.md` entries. Group capabilities under short headings (Customer, Commerce, Integrations, Platform, etc.).
- OpenSpec workflow conventions specific to this project (for example, "scenarios must be testable against Pest feature tests", or "changes touching integration X must also update docs/http/").
- A `rules:` block with per-artifact rules (proposal / design / tasks).

Example shape:

```yaml
schema: spec-driven-longish

context: |
  # Constitution
  The project constitution is CLAUDE.md. Treat it as the source of truth
  for tech stack, architecture, and conventions.

  # Project summary
  <one paragraph>

  # Capability map
  <grouped, kebab-case capability list>

  # OpenSpec workflow conventions
  <project-specific rules>

rules:
  proposal:
    - <rule>
  tasks:
    - <rule>
```

## What does NOT belong in `openspec/config.yaml`

Do not copy from the constitution:

- Tech stack details (language, framework, runtime, queues, storage)
- Architectural patterns already described in CLAUDE.md
- Coding standards
- Commands
- Infrastructure notes

If `config.yaml` and `CLAUDE.md` would say the same thing, delete it from `config.yaml`.

## Bootstrapping a project for OpenSpec

When setting up OpenSpec in a new or existing project:

1. Confirm `CLAUDE.md` exists and contains the constitution. If missing, build it first; OpenSpec on top of a blank CLAUDE.md gives poor proposals.
2. Derive the capability map by scanning the codebase (models, controllers, integrations, admin resources). Consolidate into coarse-grained capabilities (kebab-case, typically 10 to 20 per project). Do not over-fragment.
3. Write `openspec/config.yaml` following the shape above, with `schema: spec-driven-longish`. Reference CLAUDE.md as the constitution. Do not duplicate its content. Then vendor the canonical schema with `openspec-fleet schema-sync <repo>`, which copies it into `openspec/schemas/spec-driven-longish/` and writes a `SOURCE` file naming the commit. Never replace or edit that copy by hand; project-specific instruction lines go in `config.yaml`: `rules:` per artifact, `operations.apply.guidance` for the apply phase.
4. Add a "Spec-driven development" section to `CLAUDE.md` with this structure:

   ```markdown
   ## Spec-driven development

   This project uses OpenSpec for non-trivial changes. This file (CLAUDE.md) is the project constitution, the source of truth for tech stack, architecture, and conventions. The capability map and OpenSpec-native conventions live in `openspec/config.yaml`.

   Workflow: `/openspec-propose` → `/openspec-apply-change` → `/openspec-archive-change`. For exploratory thinking without committing to a change, use `/openspec-explore`.
   ```

5. Do not stub empty `openspec/specs/<capability>/spec.md` files. Let specs emerge from real changes; empty stubs fail validation and force artificial `ADDED Requirements` deltas.

## Working inside an OpenSpec project

- Prefer placing new requirements under an existing capability from the map. Justify in the proposal when creating a new capability.
- Requirement descriptions stay at 500 characters or fewer; `openspec validate --specs --strict` fails a longer one, and so does the project's `specs:lint` gate where it runs that validation.
- A change's own `openspec validate <change> --strict` length-checks its ADDED requirements, and from OpenSpec 2.1.1 a MODIFIED requirement too, but only one that is over 500 characters and longer than the main spec's text: an edit that does not lengthen a long requirement passes. The shared schema lets a requirement already over 500 characters grow (such a warning goes under Follow-ups), and the apply gate runs `openspec-validate-change`, which leaves the warning out, so editing a long requirement forces no split; a requirement taken from 500 or fewer past the limit still fails, at the dry archive. Splitting one needs a newly written scenario for every new requirement, because a MODIFIED block must keep every scenario title it has. Read the validator before telling the user a change will fail it (2026-11-11, a split was chosen on the opposite claim; 2026-12-22, a warning on growth was reported as a warning on length).
- When a change touches an external integration, pair the wrapper task with a matching `.http` request file under `docs/http/` if the project uses that pattern.
- When spec implemented, suggest a commit message.

## Precedent is not a waiver for the OpenSpec cycle

A behavior or contract change goes through `/openspec-propose`, and that includes a
bugfix that tightens the contract (turning a previously-succeeding request into a
rejection, or fixing a 500 into a new 422 while also newly requiring a field). The
absence of an existing spec line for the area is not an exemption; the cycle is what
creates the spec home. Only genuinely mechanical work (typo, dependency bump,
contract-neutral rename) is exempt.

A prior commit that shipped a similar change without running the cycle is
descriptive of past practice, not a waiver. Do not cite it as precedent to skip the
cycle again. When genuinely unsure whether a change is mechanical or a contract
change, put propose-vs-direct to the user as an explicit choice rather than resolving
it to "skip" yourself.

## OpenSpec phases are user-gated

The OpenSpec step skills (`/openspec-propose`, `/openspec-apply-change`, `/openspec-archive-change`) are discrete, user-invoked checkpoints, not a single pipeline to run end to end. A project generated by OpenSpec 1.x also has `/opsx:*` commands for the same steps; always name the skill, which every project has. After completing one phase, stop and wait for the user to invoke the next.

- **Starting implementation must be initiated by the user.** Unless the user has explicitly mandated otherwise, do not begin writing or editing implementation code until the user explicitly invokes `/openspec-apply-change` (or otherwise clearly tells you to start implementing). Generating proposal artifacts is never, by itself, permission to implement them.
- After `/openspec-propose` completes, hand control back to the user (the propose flow itself ends by telling the user to run `/openspec-apply-change`). Do not self-invoke `/openspec-apply-change` or `/openspec-archive-change`, and do not start coding, on your own initiative.
- "Use the OpenSpec flow" (and equivalents like "follow the openspec process", "do this via openspec") means follow the gated workflow **including its stops**. It is not authorization to run `propose → apply → archive` autonomously in one turn.
- The only ways past a gate are: the user explicitly invokes that phase's command, or the user explicitly mandates autonomous continuation in the same instruction (e.g. "propose then apply without stopping"). Inferring "they probably want me to continue" from context is a violation.
- When handing control back at a gate, write the next command with the change name, `/openspec-apply-change <change-name>` or `/openspec-archive-change <change-name>`, never a bare `/openspec-apply-change`, so the user can paste it and two active changes cannot be confused (2026-10-19, a change).

### Why

Each gate is a review point the user relies on. The propose→apply gate lets them adjust scope, capability placement, and design before any code is written; the apply→archive gate lets them verify the implementation before it is folded into the specs. Self-advancing past a gate skips that review and can bake the wrong scope, or an unwanted change, into both the codebase and the permanent spec history.

## Warn before merging an MR while its change is unarchived

Merging (or arming merge-when-pipeline-succeeds / auto-merge on) an MR that implements an OpenSpec change without first archiving that change is a process defect. `openspec/specs/<capability>/spec.md` is only updated when the change is archived, so a merge-without-archive lands the implementation on the target branch while the spec deltas stay stranded in `openspec/changes/<name>/`. The canonical specs then silently fall behind the merged code, and the change lingers as "active" on the trunk.

Before merging an MR (or arming auto-merge) that corresponds to an OpenSpec change, verify the change has been archived: its directory has moved to `openspec/changes/archive/<date>-<name>/` and its spec deltas are folded into `openspec/specs/`. If the change is still active in `openspec/changes/`, stop and warn the user before proceeding, recommending that `/openspec-archive-change` run and the archive be committed into the MR first, so the merged branch's specs match its code. Do not merge until the archive is committed. Where the project's own OpenSpec workflow requires archive-before-merge, a remaining post-merge task is moved to the merge request description's `### Post-merge checks` checklist by a pre-merge task, and then the change is archived.

## The schema is the source of truth for artifact content

The schema's instructions define the propose interview, what each artifact contains and the tasks table shown after propose. Follow them, not a copy here. The repository's vendored copy is `openspec/schemas/spec-driven-longish/`; the canonical is `schemas/spec-driven-longish/` in `akalongman/openspec-schemas`.

The user saying "skip the interview" in the message that invokes `/openspec-propose` (or the older `/opsx:propose`) is the only bypass of the interview.

Fallback for a repository whose `openspec/config.yaml` still declares upstream `spec-driven` (no `schema:` line also means `spec-driven`); delete this fallback once no repository declares that schema:

- Interview before writing any artifact, covering scope, capability placement, acceptance criteria, and constraints / non-functionals.
- Present multiple choice wherever a question has discrete options.
- Ask about four questions a round.
- Run further rounds until no ambiguity is left.
- After propose, show the generated `tasks.md` steps verbatim (not a count or a one-line summary) before handing control back.
