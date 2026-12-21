# Wayfinder (local-markdown tracker)

This repo has no online issue tracker, so wayfinder maps live here as markdown.

## Layout

```
wayfinder/<map-slug>/map.md          the map (label wayfinder:map)
wayfinder/<map-slug>/tickets/NN-*.md one file per ticket (child of the map)
```

## Ticket frontmatter

```yaml
id: 3                      # unique within the map; the file is named NN-slug.md
title: Short name          # what everyone calls the ticket
type: grilling             # wayfinder:<type>: research | prototype | grilling | task
status: open               # open | closed
assignee:                  # empty = unclaimed; a name = claimed
blocked_by: [1, 5]         # ids of tickets that must close first
```

## Wayfinding operations

- **Claim:** set `assignee` before starting any work.
- **Frontier:** open tickets whose `assignee` is empty and whose `blocked_by` tickets are all closed.
- **Resolve:** add a `## Resolution` section to the ticket, set `status: closed`, and add a line to the map's *Decisions so far*.
- **Out of scope:** set `status: closed`, add `## Out of scope` with the reason, and add a line to the map's *Out of scope*.
- Assets (prototypes, research notes) are linked from the ticket, not pasted in.
