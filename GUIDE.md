# Based guide

Everything Based does, its keyboard shortcuts and its command line. The short version is the [README](README.md).

- [Features](#features)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Command line](#command-line)

## Features

- **Projects.** Open a folder to get a window with a file tree. Files and folders
  your `.gitignore` excludes are dimmed (for a folder inside a bigger repository, the repository's rules
  above it count too), and the tree updates as files change on disk.
  Create, rename, duplicate, move (drag a row onto a folder) and trash files right in the tree, and filter it as you type. Rename…, Duplicate, Move…, Move to Trash, Show in Finder, Copy Path, Copy Relative Path and Show File History are also in the menu bar and the command palette, for the tree's selected item when the tree has the keyboard, else the open file.
  In the tree, ↑ / ↓ (or ⌃P / ⌃N) select, → / ← (or ⌃F / ⌃B) expand and collapse a folder, and ⌘O or ⌘↓ opens.
  Turn on Settings › General › Show files in a preview tab and each file opens as you reach it, in one tab with
  its name in italics. The next file takes that tab over, unless you click or edit the one in it.
- **A window with just an editor.** ⇧⌘N, or `based` in a terminal with no arguments, opens a
  window with one empty tab, no folder and the sidebar hidden, like a new Sublime Text window. When
  you save, you choose a folder and a name, and the window becomes the project window of that folder
  (⌘B shows its tree, with the file selected). If that folder is already open, the file opens
  there instead. Until then ⌘B shows a sidebar with Open Folder, which opens a folder in the same
  window, keeping your tabs.
- **Git.** In a git repository, changed files carry a letter in the tree
  (M for modified, U for untracked and so on) and the status bar names the branch.
  The Source Control panel lists every changed file; select one to see its changes
  inline or side by side, with the words that changed marked. Stage whole files or
  single changes, write a message and commit (or amend or undo the last commit),
  then fetch, pull and push. The branch name opens a list you can search to switch,
  create, merge, rename or delete branches, and changes can be discarded or stashed.
  When a merge or rebase stops for conflicts, the panel offers to continue or abort
  and the editor offers to accept either side. Below the changes is the branch's
  history, or one file's: open a commit to see its files and what it did to each.
  Line Blame in the View menu shows who last changed the line you're on. The Tower menu
  still hands the project or a file to Tower.
- **A file tree that keeps its bearings.** Scrolled deep into a project, the folders
  that contain the rows you're looking at stay pinned at the top. Folders show their
  Finder icons, so custom icons and packages such as `.xcodeproj` look like what they are. Files show
  their language's icon, Justfiles and Dockerfiles included, and CSV, images and videos theirs.
- **Quick Open, project search and replace.** Jump to any file with fuzzy matching, or search
  the text of every file in the project and replace what it finds: one match, one file's, or all of them at once.
  Files open in tabs change in their editors, unsaved and undoable. Quick Open (⌘P) and the command palette (⇧⌘P) remember what you use: the
  last file or command comes first, then the ones you use most lately, and among close matches the ones you use win.
- **Tabs.** Drag tabs to reorder them, step through them with ⌃Tab, and close one with
  a middle click. With more tabs than fit, a mouse wheel scrolls the tab bar.
  Right-click a tab to reveal its file in the explorer or in Finder, to copy its path, or to
  reload it from disk (File › Reload from Disk, ⌥⌘R).
- **Title bar.** A double click on an empty part of the row with the tabs does what "Double-click a
  window's title bar to" says in System Settings: zoom, minimize or nothing ("Fill" zooms). The
  keyboard has Window › Zoom.
- **Split panes.** Split the editor to the right or downwards, as often as you like, to
  see files side by side, or two places in one file: a new pane opens on the file you're
  in, and an edit in one pane shows in the other. ⌥-click a file in the explorer to
  open it in a new pane. Each pane has its own tabs: drag a tab onto another pane to
  move it there, and drag the line between two panes to resize them. Preview a
  Markdown file in one pane while you write it in the other, or both in one (⌥⇧⌘V).
- **Syntax highlighting** for 30 languages and formats, including Swift, JavaScript, TypeScript,
  Python, Go, Rust, C, C++, Java, Kotlin, Dart, HTML, CSS, JSON, YAML and Markdown. Diff and
  patch files show added lines in green and removed lines in red.
- **Ten color themes**, each with a light and a dark palette: Atom One, GitHub,
  Xcode, Solarized, Catppuccin, Gruvbox, Tokyo Night, Rosé Pine, Dracula and Palenight
  High Contrast (which brings its own navy background), and an accent color of your choice.
- **A color for each window**, so two projects are told apart at a glance: a ring round
  the window, a band along its top, a colored status bar, a light tint, or a ring that
  marks the focused window. A window has no color until you give it one from the dot in the
  sidebar's header (or Window › Window Color…): a swatch, any color, an HTML `#RRGGBB`, a
  random one, or an automatic one picked from the project's path. Based remembers it per
  project. Settings › Fonts & Colors has the same controls (pick the window from a list)
  and the style and its width, or for the status bar and the tint a strength (Min, Med, High, Max).
  A pane with no text status bar (an empty editor, an image, a PDF, a video, a preview) shows a
  small bubble in the same corner with the folder, the git branch and the Quick Open key, so the
  status bar style marks every window.
- **A choice of app icon.** Based's icon is a page with a "B" and a text cursor, and it follows macOS between
  light and dark. In Settings › General, choose what the Dock and the app switcher show: that page or a plain
  letter, the theme (system, light, dark, or black), and for the letter the cursor's color, the weight and the
  font, with a preview of the result. The Dock keeps it after Based quits, through a Dock tile plug-in;
  Finder keeps the standard icon.
- **Your fonts.** Choose the editor's font, its weight and size, and set the sidebar's
  text size on its own, in Settings › Fonts & Colors.
- **A cursor of your own.** In Settings › Editor, choose the text cursor's shape (bar, block or
  underline, or the standard bar in the editor and block in the terminal; a block is solid and as tall as a letter, with the letter under it in reverse, as a terminal draws it), how fast it blinks, its color (the text's, the accent or one of your own), and a trail (it slides in the editor, or Comet: a glowing streak from the old place to the new one that fades tail first in a fifth of a second, drawn over the whole window, so it crosses panes, the editor and the terminal), with a live
  preview. The terminal follows the shape and the blink, and can keep your shape when a program asks
  for another. While every choice is left as it is, the editor keeps the macOS cursor.
- **Markdown preview**, with highlighted code blocks, and with Mermaid sequence diagrams
  (`sequenceDiagram` in a `mermaid` code block) drawn as diagrams: the first 20 in a file, up to
  200 KB of them; the rest, and any drawing over 2 MB, show as code. The Aa button beside the
  preview (or View › Reading in This Window) sets the window's theme (auto, light, dark), font
  (system, rounded, serif), size (small, medium, large; ⌘+ and ⌘− still zoom) and text width
  (narrow, normal, wide); View › Reading sets what a new window starts with. A window remembers
  your last choice of text, preview or both for the next Markdown file it opens; new and
  conflicted files open as text. A window Based reopens at launch keeps its own choices.
- **Markdown and its preview side by side.** ⌥⇧⌘V, the button beside the eye or View › Text and
  Preview Side by Side shows both in one pane. Scrolling one scrolls the other, and the preview
  follows as you type, without reloading. Drag the line between the two to resize them, double-click
  it to even them out, or put the preview under the text in Settings › Editor. The keyboard stays in
  the text: ⌥⌘1 goes to the preview, and Esc, ⌥⌘1 or typing goes back. ⇧⌘V goes to the preview alone.
- **Wikilinks.** Click a `[[note]]`, `[[folder/note]]`, `[[note#Heading]]`, `[[#Heading]]` or
  `[[note|text]]` in a Markdown preview, or Tab to it and press Return, to go to that file. Based looks in
  the note's folder, then in the project's, then everywhere in the project, whatever the case of the name;
  a link that leads nowhere beeps. It never leaves the project, and in a file opened from outside it stays
  in that file's folder. The note opens in a new tab, shown as the one the link is in; Settings › Editor
  can put it in the current tab, or show its text.
- **Callouts.** GitHub's alerts (`> [!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` and `[!CAUTION]`) and
  Obsidian's callouts show in color with an icon in a Markdown preview. `> [!NOTE] Title` gives one a title
  of its own, and with `[!NOTE]+` or `[!NOTE]-` it folds: click its title, or Tab to it and press Return.
- **Reading keys.** In a preview shown alone, plain letters move and follow links, and `e` goes to the text; see
  [Reading keys](#reading-keys). They are in View › Read Preview too. ⌘F finds in the page.
- **CSV preview.** See `.csv` and `.tsv` files as a table.
- **HTML preview.** `.html` files render as in a browser, with their styles and images,
  and with your unsaved changes. Scripts are off until you allow them for the file in
  the shield menu (or View › Run Scripts in Preview). ⌘+, ⌘− and ⌘0 zoom the page.
- **Images, PDFs and video.** Images, PDF files and videos open in their own tabs
  instead of as binary files. Animated GIFs, PNGs and WebPs play, a password-protected
  PDF asks for its password, and each tab keeps its place in its video. Links in a PDF open web and mail addresses only.
- **Code folding.** A ribbon beside the line numbers shows how blocks nest. Point at it
  to see a block, and click to fold it; click again, or the ••• after its first line,
  to open it. From the keyboard, Editor › Fold (⌥⌘[) folds the block the cursor is in,
  Unfold (⌥⌘]) opens it, and Fold All (⌥⇧⌘←) and Unfold All (⌥⇧⌘→) do every block.
  Going to folded text, with Find for example, opens it too. Turn the ribbon off in
  Settings › Editor.
- **Editing tools.** Line numbers, indent guides, rulers at the columns you choose (80,
  or 80 and 120), an optional minimap, word wrap (also a button beside a Markdown tab's preview eye),
  invisible characters, go to line, toggle comment, moving or duplicating lines, extra carets above and
  below that type, paste, delete, move and select together, and find and replace in a VS Code-style widget
  (⌘F). Minified files with megabyte-long lines open without hanging.
- **Outline.** ⌥⌘O, or the button in the window's top right corner, shows a sidebar on the right with a
  Markdown file's headings, or the types, functions, keys or recipes of a source file, inside one another.
  The keyboard is in it: ↑ / ↓ or ⌃P / ⌃N move, Return goes there in the text or in the preview, ← / → close
  and open an item (with ⌥, all of them), and Esc or ⌥⌘O goes back. The item the cursor is in is highlighted.
- **File Info.** ⌃⌘I shows a file's size, dates, Finder tags, permissions, owner and path in the same
  sidebar, with its encoding, line endings, and how many lines, words and characters it or the selection has.
  ↑ / ↓ go through the values and Return copies one. Each project remembers whether the sidebar is open.
- **File and project statistics.** The status bubble brightens under the pointer, with a halo in
  the window's color; its ⓘ (or Edit › File Statistics…) shows the file's lines, code, comments,
  blanks, words, characters and bytes, and a tokei-style table of the project by language.
- **Settings as a file.** Every setting is also in `~/.config/based/settings.toml`, one
  commented line each: edit it in Based (Based › Open Settings File) or anywhere else and
  it applies at once; a change in Settings writes it back. It can be a link into a dotfiles
  repo: edits to the repo's copy apply too, and Settings writes there, never over an edit
  it hasn't read yet.
- **Search in Settings.** A field at the top of Settings' sidebar finds a setting by its name, its section,
  its pane or a word like "dark", "caret" or "tab size", and each keybind by its command. ⌘F goes to the field
  (typing a letter in the pane list starts a search too); ↑/↓ or ⌃N/⌃P pick a result, Return opens its pane
  at that setting, glowing for a moment, with the keyboard on its control; Esc clears the field, then closes Settings.
- **A terminal under the editor.** ⌃`, or the button at the end of the tab bar,
  opens your shell in the project's folder, in a card of its own below the editor
  (in your home folder for a scratch window, a folder whose git settings Based doesn't trust, or a folder
  that can't be entered, which the terminal then says).
  Open as many as you need with ⌃⇧` or the card's + button: each gets a tab in the
  card's header, which you can drag to another place in the row. It runs on
  [libghostty](https://lib.ghostty.org), the terminal emulator inside Ghostty, so
  full-screen programs, true color and the mouse work as they do there. It follows
  the editor's font, and light and dark mode. ⌘-click a web address to open it, or
  a file's path to open the file in a tab, at the line a compiler or a search
  printed after it. A file outside the project, also one a link in the project leads
  to, opens with the limits of a file from outside (see the reader, below). Closing a terminal, its window or Based asks first while a
  program is running in it.
- **Picks up where you left off.** Projects reopen their tabs, and recent projects
  are on the welcome window. A single file that belongs to no project opens in a window on its
  folder, which doesn't become a recent project. Unsaved edits and untitled tabs of a project come back
  too, after a crash or a force quit as well, so quitting does not ask about them
  (Settings › General, or `projects.hotExit` in the settings file, turns this off).
- **A reader for Markdown and HTML.** A `.md` or `.html` file no open project contains, opened from Finder,
  `open` or `based`, gets a reader window: the rendered page, no sidebar, no terminal; files from
  the same repository (outside one, the same folder) share it as tabs. Files from
  outside, and the files their links open, start with scripts and remote content
  blocked; the shield menu in the title bar, or View › Run Scripts in Preview and
  View › Load Remote Content in Preview, allows them per file.
- **Works with Finder.** Use Open With, drop files on the Dock icon, or run
  `open -a Based <path>`. Drag a file or folder out of the sidebar, or the project's
  folder icon from beside its name, to hand it to Terminal, Finder or another app.

## Keyboard shortcuts

These are the defaults. Settings › Keybinds switches to the VS Code or Xcode preset, or records your own keys for any
command (F1–F12, Home, End and Page Up and Down too, with ⌘, ⌥ or ⌃); it refuses a key another command already has,
marks one that only clashes on your current keyboard layout or that no key there types, and works on any layout.
Menus, tooltips and the command palette (⇧⌘P) show your current keys. The first three rows are the same in every
preset and can't be changed.

| Shortcut | Action |
|---|---|
| ⌘N / ⌘O / ⌘S / ⌘W / ⌘, | New file, open, save, close the tab, Settings |
| ⇧⌘S / ⌥⌘S / ⇧⌘W | Save as, save all, close the window |
| ⌘] / ⌘[ | Indent or outdent the selected lines |
| ⇧⌘N | New window: an empty editor, no folder, until the first save |
| ⌃⌘1 | The Welcome window |
| ⌥⌘N | New folder in the file tree |
| ⌘P | Quick Open |
| ⇧⌘P | Command palette: every command, including those with no key |
| ⇧⌘F | Find in Project; ⌥⌘C there toggles Match Case, ←/→ fold a file's matches |
| ⌥⇧⌘F | Replace in Project: Tab between the two fields, Return replaces all (it counts and asks first), ⌥Return the selected match or file, Esc hides the Replace field |
| ⌥⌘J | Filter files in the tree |
| ⌘L | Go to Line |
| ⌃⇧G | Source Control (changed files, commit, branches, history), with the keyboard in the commit message; Esc goes back to the editor |
| Source Control › Switch Branch… | The branch picker: ↑/↓ or ⌃N/⌃P to pick, Return to switch, ⌘Return for a new branch, ⌥Return to merge, ⌘⌫ to delete, ⌘R to rename |
| ⌃⇧D | Show or hide the active file's changes (⌥⇧⌘Return in the Xcode preset) |
| ⌃⇧H | The active file's history |
| ⌃⇧B | Line Blame in the status bar |
| ⌃⌘G / ⌃⌘H / ⌃⌘B | Show the project, its history or the file's blame in Tower |
| ⇧⌘V | Toggle Markdown, CSV or HTML preview (⌥⌘Return in the Xcode preset) |
| ⌥⇧⌘V | Markdown text and preview side by side, or the text alone again |
| ⌘B | Show or hide the sidebar |
| ⌥⌘B | The right sidebar, with the keyboard in it; from there, hide it and go back to the editor (⌥⌘0 in the Xcode preset) |
| ⌥⌘O | The outline of the file, likewise |
| ⌃⌘I | File Info, likewise |
| ⇧⌘E | The file tree, with the keyboard in it; from there, hide the sidebar and go back to the editor |
| ⌥Return in the file tree | Open the selected file in a new pane (Return renames) |
| ⇧⌘J / ⇧⌘R | Reveal the active file in the tree / refresh the tree |
| ⌃` | Show the terminal, or hide it from there |
| ⌃⇧` | New terminal |
| ⌘K | Clear the terminal |
| ⌃Tab / ⌃⇧Tab | Select the next or previous tab (also ⇧⌘] / ⇧⌘[); from a terminal, the terminals' tabs |
| ⌘1 … ⌘8 / ⌘9 | Select the first to eighth tab, or the last (⌃1 … ⌃9 in the VS Code and Xcode presets) |
| ⌥⇧⌘[ / ⌥⇧⌘] | Move the tab left or right |
| ⌥⌘W / ⇧⌘T | Close the other tabs / reopen the last closed tab |
| ⌥⌘1 | Back to the editor from the sidebar or the terminal; side by side, between the text and the preview |
| ⌘1 … ⌘5 in Settings | General, Keybinds, Fonts & Colors, Editor, About |
| ⌘F in Settings | Search Settings: ↑/↓ or ⌃N/⌃P to pick, Return to open, Esc to clear, then close |
| ⌘D / ⇧⌘D | Split the editor to the right or downwards (in the file tree ⌘D still duplicates the file) |
| ⌥⌘→ / ⌥⌘← | Go to the next or previous pane |
| ⌃⌘W / ⌃⌥⌘W | Close the pane, or every other pane, keeping their tabs |
| ⌥⌘R | Reload the file from disk (also in the tab's and the file tree's right-click menu) |
| ⌘/ | Toggle comment |
| ⌥↑ / ⌥↓ | Move lines up or down |
| ⇧⌥↑ / ⇧⌥↓ | Duplicate lines up or down |
| ⌥⌘↑ / ⌥⌘↓ | Add a caret above or below; Esc goes back to one |
| ⌥Z | Word wrap |
| ⌥⌘I | Invisible characters |
| ⌘+ / ⌘− / ⌘0 | Increase, decrease or reset the font size |
| ⌥⌘T | Next appearance: System, Light, Dark |

### Reading keys

In a Markdown, CSV or HTML preview shown alone, in a project or a reader window:

| Key | Action |
|---|---|
| `j` / `k` | A line down or up, as ↓ / ↑ and ⌃N / ⌃P |
| `d` / `u` | Half a page down or up |
| Space / ⇧Space | A page down or up |
| `g` / `G` | Top or bottom of the page |
| `n` / `p` | Next or previous heading |
| `f` | Shows letters on the links in view: type one to open its link, Esc to stop |
| `h` / `l` | Back to where a link was followed from, and forward again |
| `e` | Edit: the text, at the same place |
| ⌘F, then ⌘G / ⇧⌘G | Find in the page, next or previous match |

Beside its text, a preview hands what you type to the text. In an HTML page the letters are the page's own while its
scripts run, or while you type in one of its fields (Esc leaves the field).

## Command line

Based in `/Applications` or `~/Applications` keeps a `based` command at `~/.local/bin/based` (put that folder on
your `PATH`). It starts Based if it isn't running.

| Command | What it does |
|---|---|
| `based` | A new window with one empty tab and no folder |
| `based <folder>` | Open the folder as a project window |
| `based <file>` | Open the file as a tab: in the open project that contains it, else in a window for its project or folder; Markdown and HTML outside any open project open in a reader window |
| `based <file>:<line>` | Open the file at that line (a `:column` after it is accepted, not used) |
| `based --wait <file>` | Return when the file's tab is closed, so `GIT_EDITOR="based --wait"` works |
| `based -- <path>` | Everything after `--` is a path, even `-notes.md` or `help` |
| `based --version`, `--help`, `--skill` | The version, the help, a guide for AI agents |

Exit codes: 0 done, 64 bad arguments, 66 a path does not exist or (with `--wait`) Based could not open it, 69 Based could
not be started or did not answer.
