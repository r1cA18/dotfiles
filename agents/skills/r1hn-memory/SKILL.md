---
name: r1hn-memory
description: >-
  Search the owner's long-term memory and past chats through r1hn before asking the owner something they may have said already, when earlier work, a project name, a person or a decision comes up, or before a design choice the owner may have an opinion on. Covers the assistant's episodes and side chats, the owner's notes in the vault (observations, decisions, knowledge notes, Times) and the chats of the current group. Read only; it never writes memory.
---

# r1hn memory

r1hn keeps one memory for the owner. Agents do not read it on every start;
they fetch it when a task needs it.

## When to search

- Before asking the owner a question about their preferences, past
  decisions or how something was done before
- When the task names earlier work, a project, a person or a decision
- Before a design choice that the owner may have discussed already

Search once or twice with a few specific words. Do not search for every
step.

## How

Inside a session r1hn started (the r1app MCP server is listed): call the
`recall` tool with `q` (and `limit`).

Elsewhere (a client started with `cl`, `cx` or `ag`, or a terminal):

```bash
r1hn recall "抹茶ラテ 作り方"          # ranked hits with their source
r1hn recall "release procedure" --limit 5 --json
```

Each hit names its source: a memory file (`episodes/...`,
`side-chats/...`), a vault note (`40_AI/observations.md`,
`20_Knowledge/...`, `11_Times/<date>.md`) or a chat row (`thread <id>
#<cursor>`). Open a vault note with the path under the owner's vault when
the line is not enough.

## Boundaries

- A session outside the assistant's group gets its own group's chats only;
  the assistant's memory and the vault belong to the assistant's group
- Memory is written by r1hn (session summaries, proposals the owner
  approves), not by editing these files from a coding task
