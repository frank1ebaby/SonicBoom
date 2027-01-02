---
name: sonic-boom-workflow
description: Use before any iteration or Git-tracked change, including new files intended for Git, and on “Works, commit it” or “Merge it”. Skip read-only questions, routine Git operations and local chores.
---

# Iteration workflow

## Scope

| Work | Branch | Rules |
| --- | --- | --- |
| Feature | `feat/<version>-<name>` | Full workflow |
| Bug fix | `fix/<version>-<name>` | Full workflow |
| Tracked docs or maintenance | `docs/<name>` or `chore/<name>` | Verify the edit and follow commit and PR approvals. Log version `—`. Skip iteration notes. |
| Routine Git operations, private files, ignored skills or archives | None required | Skip the workflow. |

The user chooses the version before branching. Ask only if missing. New projects start at `0.1.0` by default. Reuse the branch stem for both artifacts.

## Steps

1. Read `project.md`, the **main project artifact**. If missing, [initialize it](references/project-init.md) from the [project template](references/project-template.md). Identify the work and acceptance criteria.
2. Resume the existing branch or branch from the fast-forwarded default branch.
3. For complex work, share a short todo list. Optionally write a [plan](references/plan-template.md) in `.iteration/plan/<version>-<name>.md`.
4. Implement the change and its regression tests.
5. Compile where applicable and run relevant local checks.
6. Verify core behavior first, then the changed path and an edge case. Use Computer Use for graphical interfaces. Reproduce reported bugs and verify the fix.
7. Report results and gaps. Get user testing and feedback, then retest any revisions.
8. On **“Works, commit it”**, first write the [implementation note](references/implementation-template.md) in `.iteration/feat/<version>-<name>.md` or `.iteration/fix/<version>-<name>.md`.
9. Refresh affected sections of `project.md` and append `Date | Version | Description | Author` to its change log.
10. Make **one commit** containing the approved code, tests and documentation tracked by this repository. Keep ignored files local.
11. Push the named branch, open or update the PR and request separate merge approval.

## Git protections

- Before each public commit, check the no-reply author, review `git diff --cached` and run `gitleaks git --staged --redact .`. Resolve findings first.
- Never push directly to the default branch or bypass hooks.
- On **“Merge it”**, merge the approved PR with a merge commit after required checks pass. Sync the default branch and remove only the merged remote branch.
