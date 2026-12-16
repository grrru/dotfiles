# Theme switching

[Back to README](../README.md)

```sh
toggle-theme            # flip light <-> dark
toggle-theme light      # force a mode
toggle-theme --apply    # re-apply after editing theme.conf
```

`toggle-theme` is the only reader of the theme settings:

- `theme.defaults.conf` (tracked): every key with its default (Catppuccin Latte / Frappe)
- `theme.conf` (git-ignored): only the keys that differ on this machine

It writes one file per tool, rewritten on every run:

| Generated | Read by |
| --- | --- |
| `ghostty/theme.local` | Ghostty, reloaded through AppleScript on macOS |
| `~/.theme_mode` | Neovim, through a file watcher |
| `theme` in `~/.claude/settings.json` | Claude Code at startup; `auto` also follows the toggle in running sessions |
| `name` in `herdr/config.toml` | herdr server and clients |

While a herdr client runs, the toggle also runs on the saved herdr machines in
`THEME_HERDR_MACHINES`.

## Per-machine themes

```sh
# ~/dotfiles/theme.conf
GHOSTTY_DARK_THEME="NightFox"
NVIM_DARK_COLORSCHEME="nightfox"
```

Then run `toggle-theme --apply`. The override is read from `$DOTFILES_THEME_CONF`,
`<dotfiles>/theme.conf`, or `~/.config/dotfiles/theme.conf`, whichever exists first.

Neovim ships catppuccin and nightfox. For another colorscheme, add a lazy.nvim spec to the
git-ignored `gruvim/lua/local/plugins/`:

```lua
-- gruvim/lua/local/plugins/colorscheme.lua
return {
  { "folke/tokyonight.nvim", lazy = false, priority = 1000 },
}
```

A colorscheme that fails to load falls back to Catppuccin with a warning.

## Per-machine Ghostty settings

`ghostty/local.conf` (git-ignored) is read last and overrides everything else:

```sh
# ~/dotfiles/ghostty/local.conf
font-size = 15
```
