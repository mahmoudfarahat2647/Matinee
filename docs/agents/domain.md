# Domain docs

This repo has one context: `CONTEXT.md` at the root for the glossary, and `docs/adr/` for decisions. Neither exists yet, and that is expected; carry on without them.

## Before exploring, read these

- **The glossary**: `CONTEXT.md`. Until it exists, use the names in the "الأسماء" section of `docs/superpowers/specs/2026-12-29-matinee-design.md`.
- **Decisions**: the ADRs in `docs/adr/` that touch your area. Until there are any, the spec holds the decisions and `docs/research/` holds the facts behind them.

Name things in tickets, tests and code the way the glossary does. A concept missing from it is either a name the project doesn't use, or a gap to raise with `/domain-modeling`.

## Creating them

`CONTEXT.md` is a new top-level doc, so ask the owner before creating it (see "Updating documentation" in `AGENTS.md`).

## Conflicts

When your work contradicts an ADR or the spec, say so and let the owner decide:

> _Contradicts ADR-0007 (one download at a time), but worth reopening because…_
