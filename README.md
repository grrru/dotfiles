# dotfiles

Workstation configuration for Neovim, Zsh, Bash, Ghostty, and Rex. `install.sh`
installs the tooling and links the configs into the home directory.

## Install

Needs macOS with Homebrew, or x86_64/arm64 Linux with `dnf` ([details](docs/install.md)).

```sh
git clone https://github.com/grrru/dotfiles.git ~/dotfiles
cd ~/dotfiles
./install.sh
```

Keep the checkout where it is: the links point into it. Existing configs are moved to
`.bak`. Open Neovim once to install plugins, then run `:GruvimMasonInstall`.

## Layout

| Path | Role |
| --- | --- |
| `install.sh` | Installer for dependencies, shells, and configs ([details](docs/install.md)) |
| `gruvim/` | Neovim config, linked to `~/.config/nvim` ([README](gruvim/README.md)) |
| `zsh/`, `bash/`, `common.sh` | Shell config; `common.sh` is shared by both shells |
| `ghostty/` | Ghostty config |
| `rex/` | Rex config: layout presets, pane stacks, issue trees |
| `tools/issue-tree/` | CLI for per-issue worktrees across repositories ([README](tools/issue-tree/README.md)) |
| `claude/` | Claude Code keybindings |
| `macos/` | LaunchAgents and Korean input setup ([README](macos/README.md)) |
| `scripts/` | Commands on `PATH`, such as `toggle-theme` |
| `theme.defaults.conf` | Light/dark themes for every tool ([docs](docs/theme.md)) |

## Shell

`~/.bashrc` and `~/.zshrc` stay untracked: keep secrets, SDK paths, nvm, and host-specific
aliases there, and have them source `bash/bash_config.sh` or `zsh/zsh_config.sh`.

- Interactive Bash hands off to Zsh. A Bash started from Zsh stays Bash.
- After each command Zsh turns off mouse reporting, focus reports, and Kitty keyboard flags
  that a crashed program left on, so keys don't arrive as codes like `9;5u`.

## Claude Code keybindings

`claude/keybindings.json` adds scrolling to the fullscreen view: `M-j` / `M-k` one line,
`M-d` / `M-u` half a page.

## Theme

```sh
toggle-theme            # flip light <-> dark
toggle-theme light      # force a mode
toggle-theme --apply    # re-apply after editing theme.conf
```

Switches Ghostty, Neovim, and Claude Code together. Per-machine overrides go in the
git-ignored `theme.conf` ([docs](docs/theme.md)).
