# Atlas · feature planning

Planning notes for the next Atlas cycle. The board, the cards, and these
documents all live in the same repo — everything here is plain Markdown.

## Release flow

```mermaid
flowchart LR
    idea([idea]) --> draft[draft section]
    draft --> review[team review]
    review --> backlog[[BACKLOG.md]]
    backlog --> ship([ship])
```

## Milestones

| Milestone | Focus | Status |
| --- | --- | --- |
| M1 | Quiet board surface | shipped |
| M2 | Physical card movement | in progress |
| M3 | Conflict-safe editing | next |
| M4 | Read-only board snapshots | later |

## Why a file, not a database

Atlas is a fictional reading workspace used to demonstrate how a Markdown
backlog can remain calm and expressive without becoming a project-management
database. The file is still the product; a board is simply another projection
of its structure:

- lanes come from level-two headings;
- cards remain whole Markdown sections;
- rich detail stays readable away from the board;
- edits made by people, agents, and tools converge on the same source.

## Decisions

| Date | Decision | Where it landed |
| --- | --- | --- |
| 2026-07-08 | Lanes render from `##` headings, no config required | DEMO-025 |
| 2026-07-12 | Drops rewrite the file byte for byte | DEMO-023 |
| 2026-07-18 | Retire dashboard chrome | DEMO-019 |

## Demo path

1. Open the backlog and notice the automatic Board-mode handoff.
2. Open **DEMO-025** to move from overview into a rich reading surface.
3. Edit a card, then change the same card in another editor to see the conflict choice.
4. Drag a card between lanes and inspect the resulting Markdown diff.
5. Create a card and confirm nothing is written until Save.
