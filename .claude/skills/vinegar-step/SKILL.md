---
name: vinegar-step
description: Run one roadmap step of vinegar (the Odin terminal file manager in this repo) from start to pull request. Covers reading docs/roadmap.md and docs/spec.md for the step, implementing it, proving the new tests with broken builds, updating the spec, roadmap and README, reporting with a manual check list, then (when asked) commit, push and PR. Use it whenever the user says "next step", "go next", "go for step N", "whats next", "implement the listing/keys/planner", "continue phase N", or asks to commit, push or open the PR for a step, even if they do not name the roadmap.
---

# vinegar: one roadmap step

The user owns vinegar and decides by reading the report and by a short manual check in
alacritty. They want Claude to write the code, not to coach them. Each step ends as one branch
and one pull request that they merge on GitHub. This file is the loop that worked for the
steps of phase 1.

## 1. Start

- `git switch master && git pull --ff-only`. If the PR of the last step is not merged yet, check
  with `gh pr view N --json state`. Branch from the last step's branch, and say so in the report
  and in the PR.
- Branch: `phase-<N>-<topic>`, for example `phase-1-listing`.
- Read the phase in `docs/roadmap.md` (tasks, exit test, progress paragraphs) and the spec
  sections it names. List what the spec does not decide. Decide each one with a default you can
  defend, and record it (step 5). Ask the user only when the choice changes what gets built.
- Check every Odin API in the installed compiler (`odin root`, then grep `core:`), not from
  memory. The compiler is pinned by `flake.lock`, and core packages change between releases.
  Known traps are in spec section 10.
- When a spec choice has a cost that a goal cares about (G6: no lag on `/nix/store`), measure it
  with a small program in the scratchpad before you build on it. Step 5 of phase 1 replaced
  `core:os` `read_directory` (116 to 354 ms) with `getdents` (8 ms) this way.

## 2. Build

- Keep the logic pure where you can, and put the I/O in a thin layer: `term.decode`,
  `term.render`, `line_less`. Pure procedures get table tests and random or exhaustive tests.
- Package rules (spec 3): `term` is the only package that writes to the terminal, `apply` the
  only one that changes the disk, `editor` and `plan` do no I/O. The model types are in `editor`.
  `app` is package `main`: its tests are in `src/app/*_test.odin`, and `just test` runs them
  with `odin test src/app`.
- All text from the file system goes through the sanitising rule (`term.write_sanitised`, or the
  frame, which does it).
- Until the binary has a feature, `main.odin` can show a small temporary screen to check the
  step by hand. Behaviour that only tests need goes behind `when TEST_HOOKS`.

## 3. Test

- Unit tests: `tests/` for library packages, `src/app/` for the binary. They touch the disk
  only inside a temporary directory that they create and remove (rule S5).
- Terminal behaviour: `tests/terminal.sh` runs the hooks build in a pseudo-terminal with
  `script`. Add a case when the step changes what reaches the screen, the input loop, or the
  restore. A check of "never on the screen" proves more than "on the screen" for hostile text.
- Then run `just check`, `just build` and `just test`. All three must pass.

## 4. Prove the tests with broken builds

A test that cannot fail proves nothing. For each new test file or pty case:

1. Copy `src` (and `tests` when needed) to a folder in the scratchpad.
2. Make a one-line change that breaks exactly what the test claims to check, for example: drop
   the C1 range, the line clear, the scroll clamp, the `SIGWINCH` handler.
3. Run the tests against the copy (`odin test <copy>/tests -collection:vinegar=<copy>/src`, or
   build the hooks binary from the copy and run `tests/terminal.sh` on it).
4. Each broken build must fail. If one passes, the test is weak: fix the test, not the code.
   Example: a property test that checked `sanitise` with `is_clean` let a bug in `is_clean`
   through. It now has its own copy of the definition.

Never change the real `src` for this.

## 5. Docs

- `docs/roadmap.md`: one progress paragraph under the phase. Say what is done, the procedure
  names, what the tests cover, and the numbers you measured.
- `docs/spec.md`: each decision the spec did not cover, and each change to it, with the reason
  and the numbers. Answered open questions and gates go in section 12 and in the gate table.
- `README.md`: the status line and the dev commands, when the user can see the change.
- Style: the style the spec already uses. Short sentences, one idea per sentence, "I" for the
  owner, no filler.

## 6. Report

Lead with the result: step done, branch name, not committed, `just check/build/test` pass. Then:

- **Decisions outside the spec**: each one in a line, with the reason.
- **What changed**: files and what each one does.
- **Tests**: what they cover, and the broken builds that each failed.
- **Gaps**: what is not done or not checked.
- **Manual check in alacritty**: a short numbered list of what to run and what to look at.
- One question at the end: commit, push and open the PR?

## 7. Commit, push, PR (only when the user asks)

- `git add` the exact paths. After a `git mv`, the rename is already staged: do not add the old
  path, or the whole `git add` fails and nothing is committed.
- Commit title: `Phase <N>: <what>`. Body: what changed and why, in plain sentences, with the
  numbers. End it with the attribution lines that the session's instructions give.
- `git push -u origin <branch>`, then `gh pr create --base master` with these sections: what
  changes, decisions outside the spec, tests (with the broken builds), manual check (a checklist,
  or "done before this PR" when the user already checked), known gaps. End it with the
  attribution line that the session's instructions give.
- Never push to `master`, never merge. The user merges after the manual check.
- Report the PR link and what the next step is.
