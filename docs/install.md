# Installation

[Back to README](../README.md)

## Requirements

- macOS with Homebrew, or x86_64/arm64 Linux with `dnf`
- Neovim 0.12+, Tree-sitter CLI 0.26.1+
- A Nerd Font (Ghostty uses D2CodingLigature Nerd Font)

Base tools come from the package manager. On Linux, Neovim, Tree-sitter CLI, Lazygit, and
the fzf fallback come from upstream releases, checked against their SHA-256 digest and
installed into `~/.local/bin` (Neovim under `/opt`); GitHub CLI comes from GitHub's RPM
repository.

## Targets

| Command | Action |
| --- | --- |
| `./install.sh` | `deps`, `shell`, and `config` |
| `./install.sh deps` | CLI dependencies |
| `./install.sh shell` | Bash and Zsh |
| `./install.sh bash` | Bash-to-Zsh hand-off only |
| `./install.sh zsh` | oh-my-zsh, Powerlevel10k, zsh-autosuggestions |
| `./install.sh config` | Link Neovim, Claude Code, and (when installed) Ghostty, herdr, Rex |
| `./install.sh tools` | Build `tools/issue-tree` and link it to `~/.local/bin` (needs Go) |
| `./install.sh macos` | Keymap LaunchAgent (macOS only) |

`--user <name>` installs the user-level files for another account, which must be able to
read the checkout. The herdr plugins are built by their own `install.sh`.
