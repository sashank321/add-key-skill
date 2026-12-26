---
name: add-key
description: Save or use API keys/tokens outside the chat. Use unprompted when a task needs one or the user adds/replaces one.
argument-hint: "[NAME or service]"
---

User only pastes and saves; fill in the rest from the project. Don't read the scripts. Windows only; run in PowerShell. `DIR` = the folder holding this file.

- Exists? `& DIR\add-key.ps1 -Check A,B` → `vault|envfile|user|missing`
- Add (timeout 600000, say which key to paste): `& DIR\add-key.ps1 -Name A -Purpose 'what, where to get it (<55 chars)'`
  - `-Name` = variable the code reads. Default target is encrypted vault; `-Target envfile` if the app loads `.env`; `-Target user` only for programs you run yourself that cannot.
  - `-ProjectDir` only if not the current folder.
  - `SAVED`: use the reported name/target (user may change them). `CANCELLED`: don't reopen.
  - No window/`ERROR`: user runs it themselves with `-Manual` added.
- Run with vault key: `& DIR\use-key.ps1 -Name A { cmd }`
- `user` key before app restart: `$env:A=[Environment]::GetEnvironmentVariable('A','User')`

Never print or read a key, `.env` or `~\.add-key`; never ask for one in chat (if pasted, suggest revoking).
