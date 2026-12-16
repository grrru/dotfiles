# Gruvim

[Back to README](../README.md)

Neovim configuration, linked to `~/.config/nvim`. Plugin specs live in `lua/plugins/`.

| Area | Main components |
| --- | --- |
| Plugin management | lazy.nvim with a pinned `lazy-lock.json` |
| Editing | blink.cmp, friendly-snippets, mini.pairs, Yanky, Treesitter comments |
| Navigation and search | Snacks picker, nvim-tree (floating), Flash, Grug Far, Dropbar |
| Language support | Native Neovim LSP, nvim-lspconfig, Mason, SchemaStore, LazyDev |
| Syntax | Treesitter highlighting, context, textobjects, and autotagging |
| Formatting | Conform with format-on-save enabled by default |
| Git | Gitsigns, Snacks Lazygit and Git pickers |
| UI | Catppuccin, nightfox, lualine, bufferline, Noice, which-key |
| Markdown | In-buffer rendering and browser preview |
| Sessions and AI | persistence.nvim and Sidekick |

## Language tooling

Run `:GruvimMasonInstall` after the first start and after changing the managed list in
`lua/config/mason.lua`.

- LSP servers: `ansible-language-server`, `bash-language-server`, `basedpyright`,
  `docker-compose-language-service`, `dockerfile-language-server`,
  `gh-actions-language-server`, `gopls`, `jinja-lsp`, `json-lsp`, `lua-language-server`,
  `marksman`, `ruff`, `taplo`, `vtsls`, `yaml-language-server`, `kotlin-lsp`,
  `gradle-language-server`, and `terraform-ls`
- Formatters: `biome`, `gdscript-formatter`, `goimports`, `shfmt`, `stylua`, and Ruff's
  formatter
- Supporting tools: `ansible-lint` and `shellcheck`
- External servers: `clangd` must be available on `PATH`; GDScript connects to Godot at
  `127.0.0.1:6005`

Tools installed by `install.sh` win over Mason's. Diagnostics come from the language
servers only. Conform formats on save with the formatters above, else with the LSP.

## Keymaps

`Space` is the leader key and `\` is the local leader. Press `<leader>?` for mappings
local to the current buffer or `<leader>sk` to search all mappings.

| Key | Action |
| --- | --- |
| `<leader><space>` / `<leader>ff` | Find files from the current directory / project root |
| `<leader>e` | Toggle the floating nvim-tree explorer at the current directory |
| `<leader>sg` / `<leader>sG` | Grep from the current directory / project root |
| `<S-h>` / `<S-l>` | Move to the previous / next buffer |
| `<leader>bd` | Delete the current buffer |
| `gd` / `grr` / `gri` / `grt` | LSP definition / references / implementation / type definition |
| `gra` / `<leader>cd` | LSP code action / line diagnostics |
| `<leader>cf` | Format the current buffer or selection |
| `<leader>uf` / `<leader>uF` | Toggle format-on-save globally / for the current buffer |
| `<leader>gg` | Open Lazygit at the Git root |
| `<leader>gv` / `<leader>gV` / `<leader>gm` | Open working-tree diff / history / main-branch review |
| `Ctrl-/` | Toggle the terminal |
| `<leader>cp` / `<leader>um` | Toggle Markdown preview / in-buffer rendering |
| `<leader>cv` | Select a Python virtual environment |
| `<leader>cm` | Open Mason (`:Lazy` manages plugins) |

## Sidekick

Sidekick sends files, lines, and selections to an AI CLI such as Claude Code
(`<leader>at`, `<leader>al`, `<leader>af`, `<leader>av`). Inside herdr or Rex the CLI runs
in a pane of the multiplexer (`lua/config/sidekick_herdr.lua`, `sidekick_rex.lua`);
elsewhere in a Neovim terminal.

- With exactly one agent in Neovim's tab, sends go straight to it; otherwise a picker asks.
- `<leader>aa` focuses the agent's pane.
- A new session opens in a split taking 32% of the Neovim pane.
