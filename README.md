# nvim-charm

Pure-Lua Neovim configuration inspired by Charmbracelet's Crush, Soft-Forge, and Glow TUIs. Zero plugin managers, zero external plugins, zero `vim.pack`.

```sh
git clone https://github.com/sam0uly/purenvim ~/.config/nvim-charm
NVIM_APPNAME=nvim-charm nvim
```

Leader is `<Space>`. Open the stateful Crush command palette with `<Space><Space>` or `<C-p>`.

## Features

- **Pure CharmTone Themes** — Official CharmTone dark (`charmtone` / Panther) and light (`charmtone-light` / Tigra Blanca) palettes with inline hex color swatches, gradient wordmarks, and persisted selection (`<leader>ut` / `<leader>uT`).
- **Twig Animated Footer Notices** — Non-intrusive, animated bottom-right Twig-style status notices and notification history (`<leader>sn`) with live level badges.
- **Window & Layout Management** — Sidebar-safe buffer cycling, floating-terminal-safe window navigation, automatic editor option restoration, and LazyVim-inspired split/zoom/equalize keybinds (`<leader>-`, `<leader>|`, `<leader>wd`, `<leader>wm`, `<leader>w=`, `<leader>ww`).
- **Stateful Architecture** — Reactive state store (`lua/charm/state.lua`) persisted to `prefs.json` across restarts (format-on-save, inlay hints, diagnostics, inline git blame, Glamour rendering, line wrap, relative numbers, explorer settings). Live state pills appear in the command palette, statusline, and dashboard.
- **Per-Project Sessions** — Automatic per-`cwd` session save on exit (closing transient sidebars first, only when real file buffers are open) and one-key restore (`<leader>qs`) or project session picker (`<leader>qS`).
- **Crush AI Panel** — Native unix-socket HTTP/SSE client for a local `crush server` with linked message/prompt windows, multiline prompts (`<C-j>` / `<S-CR>` for newline), Glamour markdown rendering in chat, session switching, permission prompts, and Sidekick-style context senders (file, visual selection, buffer diagnostics).
- **Soft-Forge Git TUI & Glow Bar** — Built-in Soft-Forge Git browser (`<leader>G`) with top action bar, hunk navigation/preview/stage/reset, inline blame, and optional LazyGit float (`<leader>gG`).
- **Glow Markdown & Glamour** — Built-in Glow markdown reader (`<leader>M`) with top action bar, markdown stash picker (`<leader>ms`), and toggleable inline Glamour rendering (`<leader>mm`).
- **Fuzzy Picker & Explorer** — Files, live grep, recent files with timestamps, projects, buffers, symbols, diagnostics, git status/log, keymaps, commands, highlights, marks, jumps, undo tree, and notification history, paired with a left-rail Charmed Icons file tree (`<leader>e`).
- **Zero-Download LSP, Runner & Terminal** — Native `vim.lsp.config` auto-enables installed servers on `PATH` (Lua, Go, TypeScript, Python, Rust, C/C++, Bash, JSON, YAML), paired with a file/test runner (`<leader>T*`, `<leader>cx`) and multi-layout terminal (`<leader>t*`, `<C-t>`).

## Keymaps

### Navigation & Global

| Key | Action |
| --- | --- |
| `<leader><leader>`, `<C-p>` | Crush command palette (with live state pills) |
| `<C-h/j/k/l>` | Move between windows (float-safe) |
| `<C-Up/Down/Left/Right>` | Resize windows |
| `<S-h>` / `<S-l>`, `[b` / `]b` | Previous / next buffer (sidebar-safe) |
| `[d` / `]d` | Previous / next diagnostic |
| `[c` / `]c` | Previous / next git hunk |
| `<C-t>` | Toggle last active terminal (normal, terminal) |
| `<C-.>` | Focus / toggle Crush panel (normal, insert, terminal) |
| `<Esc>` | Clear search highlight & LSP references |

### Leader Groups

- **Files & Search (`<leader>f*`, `<leader>s*`, `<leader>/`)**: `ff`/`f` files, `fr` recent, `fp` projects, `fn` new file, `fs`/`w` save, `/`/`sg` live grep, `sw` grep word, `sr` resume picker, `ss`/`sS` document/workspace symbols, `sd`/`sD` buffer/workspace diagnostics, `sk` keymaps, `sc` commands, `sh` highlights, `sm` marks, `sj` jumps, `sn` notifications.
- **Explorer (`<leader>e`, `<leader>E`)**: `e` toggle file tree, `E` reveal current file.
- **Windows (`<leader>w*`, `<leader>-`, `<leader>|`)**: `-`/`ws` horizontal split, `|`/`wv` vertical split, `wd` close window, `wm` zoom/restore window, `w=` equalize splits, `ww` switch window.
- **Buffers & Sessions (`<leader>b*`, `<leader>q*`)**: `bb`/`,` buffers, `bd`/`q` smart close, `bo` close others, `qs` restore session, `qS` select session, `qq` quit all.
- **Code & LSP (`<leader>c*`)**: `ca` code action, `cr` rename, `cf` format, `cl` lint, `ci` LSP info, `cx` run current file (`gd`, `gD`, `gi`, `gr`, `K` on `LspAttach`).
- **Git & Soft-Forge (`<leader>g*`, `<leader>G`)**: `G`/`gg` Soft-Forge TUI, `gG` LazyGit float, `gs` status, `gl` log, `gp` preview hunk, `gS` stage hunk, `gr` reset hunk, `gb` blame line.
- **Terminal (`<leader>t*`)**: `tt` float, `th` horizontal, `tv` vertical, `ts` select instance, `tk` kill.
- **Tests (`<leader>T*`)**: `Tr` nearest test, `Tt` file tests, `Ta` all tests, `Tl` re-run last, `To` toggle output.
- **AI / Crush (`<leader>a*`, `<leader>k`)**: `k`/`ac` toggle panel, `an` new session, `as` switch session, `af` send file, `av` (visual) send selection, `ad` send diagnostics.
- **Markdown / Glow (`<leader>m*`, `<leader>M`)**: `M`/`mr` Glow reader, `ms` markdown stash, `mm` toggle inline Glamour.
- **UI Toggles (`<leader>u*`)**: `ut` cycle theme, `uT` theme picker, `up` CharmTone swatches, `uz` zen mode, `uf` format-on-save, `uh` inlay hints, `ud` diagnostics, `ub` inline git blame, `uw` line wrap, `un` relative numbers, `uu` undo tree, `uy` yank relative path, `uD` dashboard.
- **Help (`<leader>?`)**: Open built-in help float.

### Commands

`:Charm`, `:CharmFiles`, `:CharmGrep`, `:CharmTheme`, `:CharmPalette`, `:CharmHelp`, `:CharmExplorer`, `:CharmForge`, `:CharmGlow`, `:CharmDashboard`, `:CharmRun`, `:CharmTest`, `:CharmSession`, `:CharmNotifications`.

## Requirements

- **Neovim >= 0.11** (tested on 0.11+)
- **Recommended**: `rg`, `fd`, `git`, and a Nerd Font for Charmed Icons
- **Optional**: `crush`, `glow`, `lazygit`, plus any language servers or formatters on your `PATH`

Run `:checkhealth charm` to inspect your environment.
