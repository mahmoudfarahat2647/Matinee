# Domain docs

This repo has one context: `CONTEXT.md` at the root for the glossary, and `docs/adr/` for decisions. `docs/adr/` does not exist yet, and that is expected; carry on without it.

## Before exploring, read these

- **The glossary**: `CONTEXT.md`. For names it does not list, use those in the "الأسماء" section of `docs/superpowers/specs/2026-12-29-matinee-design.md`.
- **Decisions**: the ADRs in `docs/adr/` that touch your area. Until there are any, the spec holds the decisions and `docs/research/` holds the facts behind them.

Name things in tickets, tests and code the way the glossary does. A concept missing from it is either a name the project doesn't use, or a gap to raise with `/domain-modeling`.

## Creating them

The owner approved `CONTEXT.md`; add a term there once it is agreed. Create `docs/adr/` with the first decision that needs it.

## Conflicts

When your work contradicts an ADR or the spec, say so and let the owner decide:

> _Contradicts ADR-0007 (one download at a time), but worth reopening because…_
