# Fettle v0.1 design

**In one line:** the Mac cleaner that explains itself. Every item says what it is, what happens if you remove it, and can be put back.

## Why
Free Mac cleaners already exist (Mole's CLI, PureMac, Mac Sai). People still hesitate to press the button because they can't tell what they're deleting. v0.1 tests one idea: that a clear explanation plus a real undo is a reason to choose a cleaner.

## Goals
- Find large, known-safe caches and explain each one in plain language.
- Move to the Trash, never delete directly. Undo from inside the app, even after a restart.
- Need no Full Disk Access, no administrator password, no network and no account.
- Let anyone add a cleanup rule by editing one JSON file.

## Not in v0.1
AI, malware scanning, system monitoring, app uninstalling, scheduled cleaning, auto-update, anything outside the home folder.

## What would make it a failure
- Removing something a person can't get back.
- Claiming space was freed when it was only moved to the Trash.
- Scare tactics: red counters, "your Mac is at risk", or promises of speed.

## Approaches considered
| Approach | Trade-off |
|---|---|
| Wrap Mole's CLI | Fastest start, but `mo clean` has no structured output and deletes permanently |
| Fork Mole | Inherits a very large shell codebase and still has no app |
| **Native Swift engine, informed by Mole's rules (chosen)** | More to write, but gives Trash, undo and explanations. GPL-3.0, with credit |

## Safety model
1. **Allowed places are in code, not in the rules file.** `PathGuard` refuses anything outside a short list, so a bad rule can't reach Documents.
2. **Checked twice:** when scanning, and again right before moving.
3. **Refused:** symbolic links anywhere along the path, other volumes, files owned by someone else, password managers, crypto wallets, keychains, and Apple's own caches (except a few named ones).
4. **Things in use are left alone.** Fettle checks for named apps, and asks macOS which programs have files open in each folder.
5. **Written down before it happens.** Each move is saved to the history first. If the history can't be saved, nothing moves. A move cut short by a crash is sorted out at the next start.
6. **One copy at a time.** A second copy of Fettle can look but not change anything.
7. **Permanent delete** only touches items Fettle itself put in the Trash, matched by inode and creation time, after a confirmation. Once it starts, the item can only be finished, not put back.

### Known limits
- Sizes come from the scan. A folder that grows between the scan and the move is recorded at its older size.
- A command line tool that is working but has no file open at that moment isn't noticed. The worst case is a failed install that has to be run again.
- Emptying the Trash in Finder is noticed the next time Fettle comes to the front.
- There's a tiny gap between the last check and the move. Using it would take another program already running under your account.

## Grouping
Items are grouped by consequence, because that's the question people have:
- **Rebuilds itself:** selected, unless something is using it.
- **Downloads again when needed:** not selected.
- **Check first:** not selected.

## Look
Named after fettling, the trimming of rough edges from fresh-cast pottery, so the colours are glazes: celadon (rebuilds), cobalt (downloads and actions), iron brown (check first). Explanations are set in New York, everything else in San Francisco. The one bold element is the strip: a bar where every found item is a slice, filled in when selected.
