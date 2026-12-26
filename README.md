# add-key

A skill that lets an AI coding assistant ask you for an API key in a masked window, so the key never goes into the chat. Works with Claude Code, Codex and Antigravity. **Windows only.**

## Install

```powershell
git clone https://github.com/sashank321/add-key-skill
powershell -ExecutionPolicy Bypass -File add-key-skill\install.ps1
```

Then start a new session in your tool. To update: `git pull`, then run the installer again.

The installer also adds one line to each tool's global instructions so the assistant uses the skill on its own. Pass `-NoRules` to skip that.

If you downloaded a zip instead of cloning, Windows may block the scripts: run `Get-ChildItem -Recurse | Unblock-File` in the unzipped folder first.

## Use

Ask for something that needs a key, or call the skill by name (`add-key`). Paste the key and press Enter.

## Where keys go

| Choice | Storage |
|---|---|
| Encrypted vault (default) | `%USERPROFILE%\.add-key\keys`, locked to your Windows account |
| Project `.env` | plain text, kept out of git |
| Windows environment variable | plain text |

If the window will not open, run `add-key.ps1 -Manual -Name NAME` in your own terminal.

## Limits

- Any program running under your account can read your keys.
- Output masking is a safety net: a key that is encoded or written to a file gets past it.
- A tool that sandboxes commands may block the window or the key storage.

## Test

`powershell -File add-key\tests.ps1` uses dummy keys and removes them.
