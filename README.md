<div align="center">
  <img src="docs/images/icon.png" width="120" alt="Fettle icon: a pottery bowl half dipped in green glaze">
  <h1>Fettle</h1>
  <p><b>The Mac cleaner that explains itself.</b></p>
  <p>Clear caches, old project files and apps you don't use. See what each one is and what happens if you remove it, and put it back if you change your mind.</p>
  <p>
    <a href="https://github.com/keshav75/fettle/actions/workflows/test.yml"><img src="https://github.com/keshav75/fettle/actions/workflows/test.yml/badge.svg" alt="Tests"></a>
    <a href="https://github.com/keshav75/fettle/releases"><img src="https://img.shields.io/github/v/release/keshav75/fettle?include_prereleases&label=download" alt="Download"></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-2A4A9C" alt="macOS 14 or later">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-4F8571" alt="License: GPL 3.0"></a>
  </p>
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/clean-dark.png">
  <img src="docs/images/clean-light.png" alt="Fettle's main window: found caches on the left, and a plain-language note about the selected one on the right">
</picture>

> **fettle** /ˈfɛt(ə)l/
> 1. *noun.* Condition or shape. "Your Mac is in fine fettle."
> 2. *verb.* To trim the rough edges off a freshly cast piece of pottery or metal.

> [!NOTE]
> Fettle is in beta. It moves things to the Trash before anything else, but please start with something small and [tell us](https://github.com/keshav75/fettle/issues) how it goes.

## Why Fettle

Most cleaners show you a list of folder names and a big button, and you have to trust them. Fettle is for the moment before you press the button.

- **It tells you what each thing is.** The notes are written for people, not for developers.
- **It tells you the downside.** If your tests will stop working until you run a command, the note says so and gives you the command.
- **It can put things back.** Items go to the Trash first. Fettle can return them to where they were, even after a restart.
- **It's honest about space.** Moving something to the Trash doesn't free any space, so Fettle doesn't say it did.
- **It's small and private.** The app is under 3 MB. It has no account, no tracking and no network code, and it doesn't ask for Full Disk Access.

## What it clears

**Caches**, grouped by what happens after you remove them:

| Group | What it means | Selected for you |
|---|---|---|
| **Rebuilds itself** | Apps make these again on their own | Yes |
| **Downloads again when needed** | You'll need internet, or a command | No |
| **Check first** | You could lose something, or Fettle doesn't know this one | No |

**Old projects.** Fettle finds projects with no changes in the last 30 days and offers the files your tools can make again, such as `node_modules`, `.venv` and Rust's `target`. The note gives you the command that brings them back. If a folder holds anything its tool wouldn't put there, or anything saved in git, Fettle leaves it alone.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/projects-dark.png">
  <img src="docs/images/projects-light.png" alt="The Projects page: old projects grouped by age, and a note with the command that brings the selected one's files back">
</picture>

**Apps.** Fettle removes an app together with its caches and settings. What the app saved for you in your Library is listed separately and stays unless you tick a box. It also tells you what it can't remove, so you're never told something is gone when it isn't.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/apps-dark.png">
  <img src="docs/images/apps-light.png" alt="The Apps page: apps grouped by when they were last opened, and a note that lists the selected app's own data separately">
</picture>

## Install

You need macOS 14 or later, on Apple silicon or Intel.

1. Download the zip from the [releases page](https://github.com/keshav75/fettle/releases), unzip it and move Fettle to your Applications folder.
2. Open Fettle. macOS will say it can't check the app for malicious software. That's because Fettle isn't registered with Apple, which costs $99 a year.
3. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You'll need to do this again after an update.

Would you rather not trust a download? Build it yourself with Xcode installed:

```bash
git clone https://github.com/keshav75/fettle.git
cd fettle
./scripts/package.sh
open dist/Fettle.app
```

## How it stays safe

Fettle follows a fixed set of rules. It doesn't use AI, and it doesn't guess.

- **Short list of allowed places.** The app can only touch [certain folders](Sources/FettleCore/PathGuard.swift). The list is in the code, separate from the cleanup rules, so a mistake in a rule can't reach your documents or photos.
- **Proof, not guesses.** A project folder is only offered if there's proof a tool made it, such as `package.json` next to `node_modules`, and no sign that someone keeps their own files in it. An app's files are matched by its exact name or identifier, never by something similar.
- **Checked twice.** Each item is checked during the scan and again just before it's moved. A project or app that has changed in between stays where it is. Links to other places are refused.
- **Things in use are left alone.** If Chrome is running, its cache can't be selected. The same goes for any folder where a program has a file open.
- **Undo is recorded first.** If Fettle can't save the record it needs for undo, it doesn't move anything.
- **Deleting for good is separate.** It asks first, and only covers what Fettle itself put in the Trash.

Read the [design notes](docs/design.md) for more. Found a way around any of this? Please [report it privately](SECURITY.md).

## Questions

**Will it make my Mac faster?**
Probably not, unless your disk is almost full. It frees up space.

**Why is something under "Check first"?**
Either removing it could lose something, which the note explains, or nobody has written a note for it yet.

**I removed something and want it back.**
Open **History** and click **Put Back**. This works until the item is deleted from the Trash.

**Why isn't my project listed?**
Something in it, or in a repository it belongs to, changed in the last 30 days. Or its folders are saved in git, or Fettle couldn't read git's records and left it alone. Projects in Desktop, Documents and Downloads aren't listed until you click **Search Another Folder**, because macOS guards those three.

**Why does an app say "Use Finder"?**
An administrator has to remove it, and Fettle never asks for your password. Drag it to the Trash in Finder, then come back to Fettle to clear what it left behind.

## Help out

The most useful contribution is also the easiest: **write a note for a cache Fettle doesn't know yet**. It's a few lines of JSON, with no Swift needed. [Here's how](CONTRIBUTING.md).

Planned next: more notes, showing what has grown since last time, a large file finder, and optional on-device explanations for items without a note.

## Credits and license

[Mole](https://github.com/tw93/Mole), by tw93 and its contributors, informed many of the cleanup locations and safety checks. Fettle is a separate project and isn't affiliated with Mole.

Fettle is free software under the [GNU General Public License v3](LICENSE).
