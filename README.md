# purenvim

My Neovim config. Lua only. No plugin manager, no LazyVim, no `vim.pack`.

```sh
git clone https://github.com/sam0uly/purenvim ~/.config/nvim
```

Move an old config out of the way first. Leader is space. Space by itself, or ctrl-p, opens the menu.

## Features

- Dark theme, and a light one. Colors are CharmTone. `space T` toggles it and the choice sticks.
- Statusline, tabs, and the welcome screen read the same state. Branch, diff counts, and Crush status don't each go ask on their own.
- File and folder icons from [Charmed Icons](https://github.com/littensy/charmed-icons). Neovim can't draw those SVGs, so these are nerd-font glyphs in the same colors. No nerd font means boxes on files. The rest of the UI does not use one.
- Finder for files, grep, buffers, recent files, symbols, diagnostics, git status, git log, marks, jumps, and commands. One window. Type to filter.
- File tree. The current row is a bar on the left, not a full highlight. Git shows up as A, M, or D.
- LSP only when the binary is already on your PATH. Lua, Go, TypeScript, Python, Rust, C/C++, Bash, JSON, YAML. Nothing gets downloaded for you.
- Crush panel on `space k`. It talks to a local `crush` server over the unix socket, sends the open file, and shows permission prompts in the panel. If the server isn't running, opening the panel starts one. No `crush` binary, no panel, everything else still works.
- Terminal split, zen mode, help.

## Keys

These are all after space.

- `f` files
- `/` grep
- `e` tree
- `b` buffers
- `r` recent
- `g` git status
- `l` git log
- `k` crush
- `t` terminal
- `T` dark or light
- `z` zen
- `?` help
- `w` save
- `q` close

`gd`, `gr`, and `K` are the normal LSP ones. The menu lists the rest.

## Needs

- Neovim 0.11 or newer. Written against 0.13.
- `rg` for search. `fd` if you have it, otherwise `find`.
- A nerd font if you want the file icons. Symbols Nerd Font Mono is what I use.
- `crush` on PATH, only if you want that panel.
