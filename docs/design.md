# How Fettle works

**In one line:** the Mac cleaner that explains itself. Every item says what it is, what happens if you remove it, and can be put back.

## Why
Free Mac cleaners already exist (Mole's CLI, PureMac, Mac Sai). People still hesitate to press the button because they can't tell what they're deleting. v0.1 tests one idea: that a clear explanation plus a real undo is a reason to choose a cleaner.

## Goals
- Find large, known-safe caches and explain each one in plain language.
- Move to the Trash, never delete directly. Undo from inside the app, even after a restart.
- Need no Full Disk Access, no administrator password, no network and no account.
- Let anyone add a cleanup rule by editing one JSON file.

## Not included
AI, malware scanning, system monitoring, scheduled cleaning or auto-update.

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

### Projects
- A project is a git repository, or the outermost folder with a project file such as `package.json`. Repositories inside a repository count as used together.
- Its age is the newest change to any file in it, including files deep inside the folders on offer, or to git's own records. Anything in the last 30 days means it's in use.
- A folder is offered only if its name is on the list in `PathGuard`, a file next to it proves what made it, and no repository it could belong to has files in it. Common names such as `build` and `target` also need proof inside.
- A folder with a repository anywhere inside is left alone, because that's someone's own work. The exception is Swift's `.build`, where the tool downloads repositories itself.
- Fettle reads git's index itself, because running git in someone's repository can run other programs. If any part of it can't be understood, the folder is left alone.
- Nothing is preselected.

### Apps
- Files are matched by the app's exact identifier, the identifiers of helpers inside it that start with its own, or its exact name. Names are compared the way the disk does. A name or identifier that another installed app may use is never matched, including Apple's apps and variants such as "Firefox Developer Edition".
- Application Support, WebKit data and settings files over 1 MB are treated as the person's own. They stay unless someone ticks a box, and the box is cleared after every cleanup.
- An app counts as removed only if no copy of it is installed or open anywhere macOS knows about.
- If macOS doesn't let the app itself be moved, its files stay too.
- Left alone, and listed as such: private containers, which macOS locks and which can hold documents; folders another app may share; background jobs that aren't named after the app; parts that need an administrator; and anything that looks like passwords or keys.

### Right before a move
Projects and apps are found again from scratch, with all the checks above. Only what both scans agree on goes, and something either scan called personal data is treated that way. What's open is looked up after that, because the second search can take a while.

### Known limits
- Changing nothing isn't the same as not using. A project that's only run, never edited, looks old.
- Settings under 1 MB go with the app, even if an app keeps something more valuable in them. They can be put back like everything else.
- Files an app keeps under an unrelated name, such as `~/.ollama`, aren't found.
- macOS can keep an app's settings in memory for a while, so settings that are put back may need a restart to take effect.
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
