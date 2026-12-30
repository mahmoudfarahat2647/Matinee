# Issue tracker: GitHub

Tickets live as GitHub issues in this repo, written in English. Specs are files in `docs/superpowers/specs/`, written in the owner's Egyptian Arabic. A spec is the reference; each ticket links the section it builds.

## Conventions

Use REST through `gh api`: in Claude Code cloud sessions `gh issue` and `gh pr` fail with a 403, because they use GraphQL. `R` below is `repos/<owner>/<repo>`.

- **Create an issue**: `gh api $R/issues --input -` with a JSON `title`, `body` and `labels`.
- **Read an issue**: `gh api $R/issues/<n>`, then `gh api $R/issues/<n>/comments`.
- **List issues**: `gh api "$R/issues?state=open&labels=<label>&per_page=100"`. The list includes pull requests; keep the entries without a `pull_request` key.
- **Comment**: `gh api $R/issues/<n>/comments -f body=...`
- **Add a label**: `gh api $R/issues/<n>/labels -f "labels[]=<label>"`. **Remove one**: `gh api -X DELETE $R/issues/<n>/labels/<label>`.
- **Close**: `gh api -X PATCH $R/issues/<n> -f state=closed -f state_reason=completed`

## Blocking

Use GitHub's native issue dependencies.

- **Add an edge**: `gh api $R/issues/<n>/dependencies/blocked_by -F issue_id=<id>`, where `<id>` is the blocker's database id (`gh api $R/issues/<blocker> --jq .id`).
- **Check**: `issue_dependencies_summary.blocked_by` on an issue counts its open blockers. A ticket can start when it is 0.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repo treats external PRs as feature requests; `/triage` reads this flag.)_

## When a skill says "publish to the issue tracker"

Create a GitHub issue. A spec is the exception: it is a file in `docs/superpowers/specs/`.

## When a skill says "fetch the relevant ticket"

Read the issue and its comments, then the spec section it links.

## Wayfinding operations

Used by `/wayfinder`. The **map** is one issue labelled `wayfinder:map`; its tickets are its sub-issues, each labelled `wayfinder:research`, `wayfinder:prototype`, `wayfinder:grilling` or `wayfinder:task`.

- **Link a ticket to the map**: `gh api $R/issues/<map>/sub_issues -F sub_issue_id=<id>`, with the ticket's database id.
- **Frontier**: from `gh api "$R/issues/<map>/sub_issues?per_page=100"`, the open tickets with no open blocker and no assignee, in map order.
- **Claim**: `gh api $R/issues/<n>/assignees -f "assignees[]=<owner>"`, the session's first write.
- **Resolve**: comment the answer, close the ticket, then add its gist and link to the map's Decisions so far.
