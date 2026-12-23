# Changelog

## Unreleased

- **Projects:** finds projects with no changes in the last 30 days and offers the files your tools can make again, with the command that brings them back
- **Apps:** removes an app with its caches and settings, and keeps your data unless you say otherwise
- Putting something back updates the list straight away, without a new scan
- Each project and app is searched for again right before it moves, so an old list can't take something that has changed since
- If macOS uses a separate Trash that Fettle can't undo from, the item goes straight back
- Quitting and reopening Fettle quickly no longer says it's open twice

## 0.1.0-beta.1

First public version.

- Finds caches from browsers, developer tools and other apps, and explains each one it knows
- Moves items to the Trash, puts them back, or deletes them for good after asking
- Leaves alone anything a program is using
- Keeps a history, so undo works after a restart or a crash
- Leaves out space that's shared with copies elsewhere, because removing those wouldn't free it
