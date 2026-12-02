---
name: spec-review
description: Review a WatchUnlock surface spec (docs/specs/<surface>.md), or a change to one, before any brief or code. It checks the spec's completeness, clarity, testability, security promises and conventions coverage, and marks every gap [NEEDS CLARIFICATION]. Use when a spec is written or changed, before dispatching implementation, or when asked to "review the spec" or "clarify requirements".
---

# Spec review: unit tests for English

This review tests the written requirements, not the code. A checked item means the spec is good enough to build and test from. It does not mean the feature works.

## Inputs (read all of them)

- The spec under review, and its diff if it is a change.
- `docs/specs/CONVENTIONS.md`, `docs/specs/README.md`, `AGENTS.md`, `docs/NFR.md`, `docs/THREAT-MODEL.md`.
- The surface's design docs that the spec links to, and docs/UX.md.
- The current behaviour, where it exists: the code paths the spec names, and the tests that carry its IDs (`grep -rn "<PREFIX>-" smartcard-poc watch-app`).

## Checks

For each item, record pass, or a gap with the exact line and what is missing.

1. **Conventions.** Every line of CONVENTIONS.md has an answer:
   - applies, with an ID;
   - n/a, with a reason;
   - deviates, with an approved reason;
   - or `[NEEDS CLARIFICATION]`.

   A missing line is a gap. Pay attention to these: the watch states (CONV-WU-02), device count, permissions asked in context, accessibility, and every way in having a way out.
2. **Never trade away.** No requirement weakens a promise in AGENTS.md. Check that a gate can't be turned off, that nothing types without an approval, that the scope is the lock screen only, and that logs stay clean. A requirement that comes near one names it.
3. **Testable.** Every requirement is EARS-shaped and names an observable result a check could assert. Words like "works", "fast", "nice", "properly", "should handle" and "as expected" are gaps, unless a number or an observable outcome follows them.
4. **Proof.** Every requirement names its proof (a K1/K2 test, a Mac-to-watch check, a lock-screen run), or is marked untested.
5. **Complete.** Every user story has at least one requirement. Every control has a requirement for each of its states: enabled, disabled with a reason, pending, refused, offline. Error, empty and first-run states are covered.
6. **Consistent.** There are no contradictions within the spec, with another surface's spec, with PROTOCOL.md or with AGENTS.md. Names follow CONV-WU-06 and the copy table in docs/UX.md.
7. **Stateful.** If the surface has modes, the spec has the state/event table, with ignored events named.
8. **Non-functional.** Latency, battery, privacy and range limits are stated, with numbers that link to NFR.md where they apply.
9. **Scope.** Non-goals are listed, and nothing in the requirements exceeds the stories.
10. **Assumptions.** Every assumption about the watch model, Wear OS version, macOS version or hardware (Touch ID, lid, external keyboard) is written down.

## Output

Edit the spec in place:
- Insert `[NEEDS CLARIFICATION] <question>` at each gap the spec's own sources can't settle.
- Fix any gap the sources do settle, and cite the source.

Then report in this order:
1. Questions for the person: only product decisions, at most five, each with a recommended answer.
2. The fixes you made.
3. The gaps that remain.
4. Pass or fail per check.

A spec with an open P1 gap is not ready for a brief.
