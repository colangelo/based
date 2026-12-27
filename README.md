<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/header-dark.svg">
    <img alt="Based" src="assets/header-light.svg" height="96">
  </picture>
</h1>

<p align="center">A lightweight, native macOS code editor and document viewer that you can drive entirely from the keyboard.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/window-dark.png">
    <img alt="A project in Based: the file tree, a Swift file, and the README's preview with a table, code and a diagram beside it" src="assets/window-light.png" width="900">
  </picture>
</p>

Open a folder, find files fast, edit with syntax highlighting, commit, and read Markdown, HTML, CSV, images, PDFs and
video beside your code. Based (Basic Editor) is written in SwiftUI and AppKit: no Electron, no account.

Needs macOS 26 or later, on Apple silicon or Intel.

## What it does

- **Projects:** a file tree that follows `.gitignore`, Quick Open, find and replace across the project, tabs and
  split panes.
- **Editing:** syntax highlighting for 30 languages and formats, code folding, extra carets, a minimap, and ten
  color themes, each light and dark.
- **Git:** stage, commit, branch, stash and resolve conflicts, with changes shown inline or side by side, history
  and line blame.
- **Previews:** Markdown, alone or beside its text, with highlighted code and Mermaid sequence diagrams, HTML with
  scripts off until you allow them, and CSV as a table.
- **A terminal** under the editor, built on [libghostty](https://lib.ghostty.org), the terminal emulator inside
  Ghostty.
- **Your keys:** Based, VS Code or Xcode shortcuts, or your own. Every command is in the command palette (⇧⌘P).
- **Picks up where you left off:** tabs and unsaved edits come back, after a crash too.
- **Settings as a file:** `~/.config/based/settings.toml`, which can live in your dotfiles.

| Changes side by side | Text, preview and outline | A terminal under the editor |
|---|---|---|
| [![Source Control with a file's old and new text side by side](assets/git.png)](assets/git.png) | [![A Markdown file, its preview beside it and its headings in the outline](assets/outline.png)](assets/outline.png) | [![A Swift file with the terminal open under it](assets/terminal.png)](assets/terminal.png) |

The [guide](GUIDE.md) has every feature, all the keyboard shortcuts and the command line.

## Install

1. Download `Based-<version>.zip` from the latest [release](https://github.com/colangelo/based/releases/latest) and
   unzip it.
2. Move `Based.app` to Applications and open it.
3. macOS says it can't check the app, because it is not notarized. Open System Settings › Privacy & Security and click
   **Open Anyway**. This is needed once per version.

The app from GitHub doesn't update itself; new versions are published as releases.

Based keeps a `based` command at `~/.local/bin/based`. With that folder on your `PATH`, `based .` opens the current
folder and `based notes.md` opens a file. See [Command line](GUIDE.md#command-line).

## Build from source

You need Xcode 27 or later and [just](https://just.systems).

```bash
git clone https://github.com/colangelo/based.git
cd based
just install
```

`just install` builds Based and puts it in `~/Applications`. `just build` only builds. The terminal library
(libghostty-vt) is downloaded at build time and checked against a pinned checksum.

## Issues

Bug reports and ideas are welcome as [GitHub issues](https://github.com/colangelo/based/issues). Development happens in
a private tracker, so a reply can be slow.

## Origins and license

Based combines two editors: an unpublished macOS editor that Alfredo Colangelo wrote in 2025, and
[Silica](https://github.com/dqhieu/Silica) by Dinh Quang Hieu. Silica's later changes are still brought over, one
commit at a time.

Based is under the MIT License: see [LICENSE](LICENSE), which also carries Silica's MIT notice.

## Third-party licenses

Based includes
[Silica](https://github.com/dqhieu/Silica),
[swift-markdown](https://github.com/swiftlang/swift-markdown),
[swift-cmark](https://github.com/swiftlang/swift-cmark),
[Sparkle](https://sparkle-project.org),
[libghostty-vt](https://lib.ghostty.org) and the sequence diagrams of
[Mermaid](https://mermaid.js.org). The app icon's letters are drawn from Iosevka, JetBrains Mono,
Geist Mono, Monaspace Xenon and Kode Mono (SIL Open Font License 1.1), and ship as images. The licenses
are in `Based/Resources/Licenses` and in Settings › About.
