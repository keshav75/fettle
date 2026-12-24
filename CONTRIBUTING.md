# Contributing to Fettle

## Add a note for a cache

Open [`rules.json`](Sources/FettleCore/Resources/rules.json) and add an entry above `other-caches`, which must stay last:

```json
{
  "id": "example",
  "name": "Example cache",
  "paths": ["~/Library/Caches/com.example.app"],
  "consequence": "rebuilds",
  "what": "Pictures Example has shown you before, kept so they load faster.",
  "ifRemoved": "Pictures load again the next time you see them. Your account and settings stay.",
  "apps": ["com.example.app"]
}
```

| Field | Meaning |
|---|---|
| `consequence` | `rebuilds`: the app makes it again by itself. `redownloads`: it needs internet, or a command. `review`: something could be lost |
| `what` | What it is, for someone who has never opened Terminal |
| `ifRemoved` | What they'll notice, including the bad part. If they need to run something, say what |
| `apps`, `processes` | Bundle identifiers and process names that must be closed first |

**When you aren't sure, use `review`.** Please say in the pull request how you checked: what you removed, and what the app did next.

Then run `swift test`. It checks that your rule is complete and only points at allowed places.

## Add a kind of project folder

Open [`projects.json`](Sources/FettleCore/Resources/projects.json). `beside` lists files that prove a tool made the folder: at least one must be next to it. `restore` says how to get it back, and the first entry whose `file` exists is used. If people might keep their own files in the folder, `only` lists every name the tool puts at the top of it. For folders full of packages, `eachHas` names a file that every package has, and `listedIn` names the tool's own list of them.

```json
{
  "id": "example", "folder": ".example", "beside": ["example.toml"], "consequence": "rebuilds",
  "what": "Example's build cache. The next build takes longer."
}
```

A new folder name also has to be added to `projectFolders` in `PathGuard.swift`. Please don't add names that people use for their own files, unless `inside` can prove what it is.

## Change the code

- `Sources/FettleCore`: scanning, safety and undo. No interface code.
- `Sources/Fettle`: the app.
- `PathGuard.swift` and `Cleaner.swift` decide what may be touched. Changes there need a test showing what they refuse.
- Tests use a throwaway home folder. Never write one that touches real files.
- `./scripts/selftest.sh` checks the real Trash with a dummy folder, from inside a packaged app. Run it when you change moving, undo or deleting.

`FETTLE_DEMO=1 swift run Fettle` opens the app with made-up results that can't be moved, which is handy for interface work and screenshots.
