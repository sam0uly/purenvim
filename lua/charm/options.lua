local M = {}

function M.setup()
  vim.g.mapleader = " "
  vim.g.maplocalleader = " "
  vim.g.loaded_netrw = 1
  vim.g.loaded_netrwPlugin = 1

  vim.opt.termguicolors = true
  vim.opt.ambiwidth = "single"
  vim.opt.number = true
  vim.opt.relativenumber = true
  vim.opt.signcolumn = "yes"
  vim.opt.numberwidth = 4
  vim.opt.cursorline = true
  vim.opt.cursorlineopt = "both"
  vim.opt.wrap = false
  vim.opt.linebreak = true
  vim.opt.scrolloff = 6
  vim.opt.sidescrolloff = 8
  vim.opt.smoothscroll = true
  vim.opt.mouse = "a"
  vim.opt.mousescroll = "ver:3,hor:6"
  vim.opt.breakindent = true
  vim.opt.showmode = false
  vim.opt.showcmd = false
  vim.opt.cmdheight = 0
  vim.opt.laststatus = 3
  vim.opt.showtabline = 2
  vim.opt.ruler = false
  vim.opt.shortmess:append("IcsCFW")
  vim.opt.inccommand = "split"
  vim.opt.ignorecase = true
  vim.opt.smartcase = true
  vim.opt.infercase = true
  vim.opt.hlsearch = true
  vim.opt.incsearch = true
  vim.opt.gdefault = true
  vim.opt.splitright = true
  vim.opt.splitbelow = true
  vim.opt.splitkeep = "screen"
  vim.opt.winborder = "rounded"
  vim.opt.pumheight = 12
  vim.opt.pumblend = 0
  vim.opt.winblend = 0
  vim.opt.completeopt = "menu,menuone,noselect,fuzzy,popup"
  vim.opt.wildmode = "longest:full,full"
  vim.opt.wildoptions = "pum"
  vim.opt.updatetime = 250
  vim.opt.timeout = true
  vim.opt.timeoutlen = 350
  vim.opt.ttimeoutlen = 40
  vim.opt.undofile = true
  vim.opt.undolevels = 10000
  vim.opt.swapfile = false
  vim.opt.backup = false
  vim.opt.writebackup = false
  vim.opt.confirm = true
  vim.opt.hidden = true
  vim.opt.autoread = true
  vim.opt.fileencoding = "utf-8"
  vim.opt.expandtab = true
  vim.opt.shiftwidth = 2
  vim.opt.tabstop = 2
  vim.opt.softtabstop = 2
  vim.opt.shiftround = true
  vim.opt.smartindent = true
  vim.opt.list = true
  vim.opt.listchars = {
    tab = "  ",
    leadmultispace = "│ ",
    trail = "·",
    nbsp = "␣",
    extends = "›",
    precedes = "‹",
  }
  vim.opt.fillchars = {
    horiz = "─",
    horizup = "┴",
    horizdown = "┬",
    vert = "│",
    vertleft = "┤",
    vertright = "├",
    verthoriz = "┼",
    eob = " ",
    fold = "─",
    foldopen = "▾",
    foldclose = "▸",
    diff = "╱",
    msgsep = " ",
  }
  vim.opt.foldmethod = "indent"
  vim.opt.foldlevel = 99
  vim.opt.foldlevelstart = 99
  vim.opt.foldenable = true
  vim.opt.foldcolumn = "0"
  vim.opt.grepprg = "rg --vimgrep --smart-case --hidden --glob !.git"
  vim.opt.grepformat = "%f:%l:%c:%m"
  vim.opt.clipboard = "unnamedplus"
  vim.opt.virtualedit = "block"
  vim.opt.formatoptions:remove({ "o", "r" })
  vim.opt.sessionoptions = "buffers,curdir,folds,help,tabpages,winsize,terminal"
  vim.opt.diffopt:append({ "linematch:60", "algorithm:histogram" })
  vim.opt.guicursor = table.concat({
    "n-v-c:block-CharmCursor",
    "i-ci-ve:ver25-CharmInsertCursor",
    "r-cr-o:hor20-CharmReplaceCursor",
  }, ",")
  vim.opt.title = true
  vim.opt.titlestring = "neovim · %t"
end

return M
