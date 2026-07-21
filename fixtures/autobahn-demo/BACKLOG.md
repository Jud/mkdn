# Atlas backlog

The board is a view of this document. The document remains the source of truth.

<!--mkdn-comments
{
  "comments" : [
    {
      "body" : "interesting",
      "end" : 2074,
      "id" : "giqhy",
      "norm" : 1,
      "prefix" : "ne. done means text\ndrag on the ",
      "quote" : "board",
      "start" : 2069,
      "suffix" : "\n      ↓\nmove one Markdown block"
    }
  ],
  "v" : 1
}
-->

## Now

## This week

**Focus:** make planning feel as calm as reading.

Keep the surface quiet, let detail become immersive, and preserve every useful
Markdown byte when work moves.

## One other note

What should stay visible above the board?

## Pre-August

Need to get a few things done before August

## DEMO-024 · Keep editor changes safe

- **Status:** blocked on final copy
- **Size:** S
- **Tags:** safety, editing

### Why

A card can change in another editor while a local draft is open. Neither version
should disappear silently.

### Decision

Offer a direct choice:

| Action | Result |
| --- | --- |
| Use Latest | Reload the card from disk |
| Keep My Draft | Write the focused draft intentionally |

### Done means

The person understands what changed and can choose a version without reopening
the document or reconstructing their work.

## DEMO-025 · Make the board feel like a document

- **Status:** in progress
- **Size:** M
- **Tags:** viewer, interaction

### Why

Most boards become dense control panels. Atlas should retain the rhythm and
clarity of a beautifully typeset Markdown document.

### Shape

- Use thin rules instead of card containers.
- Let typography carry hierarchy.
- Keep metadata present but quiet.
- Open a card into a focused reading surface without losing the board behind it.

### Done means

- [ ] The lane view is useful at a glance.
- [ ] Card detail feels as rich as the normal document viewer.
- [ ] Returning to the board preserves context.

## Next

## DEMO-022 · Create without ceremony

- **Status:** planned
- **Size:** S
- **Tags:** creation, markdown

### Why

New work should begin as a useful Markdown draft, not a form with a dozen empty
fields.

### Shape

Mint the next configured identifier and open a focused template containing only
the prompts that help someone think:

- Why does this matter?
- What is the smallest useful shape?
- What would make it done?

### Done means

Cancel writes nothing. Save inserts one valid card into the chosen lane.

## DEMO-023 · Make movement feel physical

- **Status:** ready
- **Size:** M
- **Tags:** drag, source

### Why

Reordering should feel immediate on the board while remaining unsurprising in
the source file.

### Shape

Move the complete `## CARD` section, byte for byte. A drop onto a card inserts
before it; a drop into open lane space appends to that lane.

### Done means

```text
drag on the board
      ↓
move one Markdown block
      ↓
Autobahn and every editor see the same order
```

## Later

## DEMO-019 · Heavy dashboard chrome — RETIRED

- **Status:** retired 2026-07-18
- **Size:** L
- **Tags:** experiment

### Why it was retired

Panels, filters, badges, and persistent controls made the backlog feel like a
database. The quieter direction creates more room for the work itself.

## DEMO-020 · Share a read-only board snapshot

- **Status:** someday
- **Size:** L
- **Tags:** sharing

### Why

Sometimes the right collaboration surface is a link, not another account or
workspace.

> The Markdown should remain complete even when the board is unavailable.

### Done means

A snapshot communicates the current shape of the work without introducing a
second source of truth.

## DEMO-021 · Navigate lanes from the keyboard

- **Status:** exploring
- **Size:** S
- **Tags:** accessibility, navigation

### Why

Direct manipulation needs an equally clear keyboard path.

### Possibilities

- Move focus between cards with arrow keys.
- Send a card to the adjacent lane with a modified shortcut.
- Announce the destination and new position through accessibility APIs.

### Done means

Every drag operation has a discoverable keyboard equivalent.
