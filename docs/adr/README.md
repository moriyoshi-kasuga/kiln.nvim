# Architecture decision records

Each record states a problem, the choice made for it and what follows from
it. Records keep the reasoning, not the details: which keys exist, which
options there are and which versions are supported are in the help file
(`doc/kiln.txt`) and change without touching a record.

A decision that changes gets a new record, and the old one changes only its
status to `Superseded by [NNNN](NNNN-title.md)`. A record whose rule is
better kept as a list, such as what kiln leaves out, is superseded by the
document that keeps the list.

| No.  | Decision                                                           |
|------|--------------------------------------------------------------------|
| 0001 | [Views are buffers](0001-views-are-buffers.md)                     |
| 0002 | [Key layout](0002-key-layout.md)                                   |
| 0003 | [Data safety](0003-data-safety.md)                                 |
| 0004 | [Editing history from the views](0004-editing-history.md)          |
| 0005 | [Non-goals](0005-non-goals.md)                                     |
| 0006 | [Support policy](0006-support-policy.md)                           |
| 0007 | [No dependencies](0007-no-dependencies.md)                         |
| 0008 | [Following rewritten commits](0008-following-rewritten-commits.md) |
| 0009 | [Checks left to git](0009-checks-left-to-git.md)                   |

A new record copies this layout:

```markdown
# NNNN. Title

Status: Accepted

## Context

## Decision

## Consequences
```
