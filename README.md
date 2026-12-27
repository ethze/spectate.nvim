# spectate.nvim

Watch an AI agent work from Neovim. When a file in your project changes, Neovim
opens it, jumps to the change, and highlights the new lines for a few seconds.

It works with every agent, because it does not talk to the agent at all: it asks
git what changed. Claude Code, Antigravity, OpenCode, Codex, a script: anything
that writes files is followed, with nothing to install per agent or per project.

![Claude Code edits a Rust project while Neovim follows every change](https://raw.githubusercontent.com/ethze/spectate.nvim/assets/demo.gif)

[Watch in higher quality](https://github.com/ethze/spectate.nvim/blob/assets/demo.mp4)

## Features

- Follows edits, new files, and files changed by shell commands
- Keeps a log of every change, with a live preview and quick navigation
- Highlights only the lines that are new since the last look, not everything that
  is uncommitted
- Shows several changed files one after another, in the order they changed
- Never moves the view while you type, and never touches unsaved changes
- Skips your own saves, commits, pulls, and branch switches
- Reloads visible files that any other program changed

## Requirements

- Neovim 0.10 or newer (tested on 0.12)
- git, and a project that is a git repository

## Installation

With the built-in `vim.pack` (Neovim 0.12):

```lua
vim.pack.add({ "https://github.com/ethze/spectate.nvim" })
require("spectate").setup()
```

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ "ethze/spectate.nvim", lazy = false, opts = {} }
```

Open Neovim in your project and start any agent, in any terminal. Check the setup
with `:checkhealth spectate`.

## Commands

| Command | |
|---|---|
| `:Spectate` | Turn following on or off |
| `:Spectate enable` / `disable` | |
| `:Spectate status` | Show what is being watched |
| `:Spectate log` | Open the list of changes |
| `:Spectate prev` / `next` | Go through the changes without the list |

No keys are mapped by default. A suggestion:

```lua
vim.keymap.set("n", ";l", "<cmd>Spectate log<cr>")
vim.keymap.set("n", "[e", "<cmd>Spectate prev<cr>")
vim.keymap.set("n", "]e", "<cmd>Spectate next<cr>")
```

### The log

The newest change is at the top, and a dot marks changes you have not looked at.
The preview shows the file as it was right after that change, with the removed
lines in between.

| Key | |
|---|---|
| `j` / `k` | Choose a change; the preview follows |
| `Enter`, `l` | Open the file at that place, also when its lines have moved since |
| `n` / `N` | Next or previous hunk in the preview |
| `Ctrl-d` / `Ctrl-u` | Scroll the preview |
| `f` | Only this file, or all files again |
| `q`, `Esc` | Close |

The log lives in memory and is gone when Neovim closes.

## Configuration

The defaults:

```lua
require("spectate").setup({
  enabled = true,      -- follow as soon as Neovim starts
  interval_ms = 700,   -- how often to ask git for changes
  ignore = { "*.lock", "package-lock.json", "pnpm-lock.yaml" }, -- never shown
  highlight_ms = 5000, -- how long new lines stay highlighted (0 = never)
  highlight = nil,     -- e.g. { bg = "#331100" }; nil links to DiffAdd
  step_ms = 1500,      -- time per file when several change at once
  max_queue = 6,       -- drop the oldest changes beyond this
  idle_ms = 3000,      -- wait this long after your last key press
  reload_ms = 1000,    -- check visible files for changes on disk (0 = off)
  log_size = 200,      -- how many changes the log keeps
  border = "single",   -- border of the log windows
  notify = true,       -- say so when a change is not followed
})
```

## How it works

Every `interval_ms`, `git status` lists the files that differ from the last
commit. A file whose time or size differs from the previous round has changed.
Its text is compared with the text from that round, which is kept in memory, to
find the new lines. In a slow repository the interval grows by itself.

Nothing is written to the repository, and nothing leaves your computer.

## Limits

- Git knows what changed, not who changed it. A formatter, or you saving a file
  in another editor, is followed too.
- Several edits to one file within `interval_ms` are shown as one.
- A file that is changed and committed within `interval_ms` is not shown.
- Files that git ignores are not followed, nor are folders outside a repository.
  Visible files are still reloaded there.

## Development

```sh
make test    # starts its own headless Neovim instances; needs Python 3
make lint    # needs stylua and selene
```

## License

[MIT](LICENSE)
