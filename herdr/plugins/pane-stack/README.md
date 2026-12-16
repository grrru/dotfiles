# pane-stack

[Back to README](../../../README.md)

A herdr plugin that lets several terminals take turns in one pane slot while the rest of
the tab stays put. It also adds a tmux-style marked pane: mark a pane, focus another one
anywhere, then join, swap, or move the marked pane into this pane's stack.

## Install

```sh
./install.sh           # build and link
./install.sh --build   # build only
```

Needs Go 1.25+ (`PANE_STACK_GO=/path/to/go` to pick one), herdr 0.9.5+, and fzf 0.58+.
Run it again after pulling changes. The keys are in `herdr/config.toml`.

## Keys

| Key | Action |
| --- | --- |
| `C-a S` | List this pane's stack, with a preview of each terminal |
| `C-a C-c` | Add a shell to this pane's stack and show it |
| `C-a C-n` / `C-a C-p` | Show the next / previous terminal |
| `C-a C-x` | Close this terminal and show the next one |
| `C-a m` | Mark or unmark this pane |
| `C-a C-h` / `C-j` / `C-k` / `C-l` | Join the marked pane left / below / above / right of this pane |
| `C-a C-s` | Swap the marked pane and this pane |
| `C-a C-m` | Move the marked pane into this pane's stack |

In the list: `Enter` or `1`–`9` shows a terminal, `C-o` adds one, `C-x` closes the one
under the cursor, `Esc` closes the list.

A stack's borders read `⧉ 1:zsh [2:vim] 3:claude` (the shown one in brackets); the marked
pane's reads `◆ marked`.

## How it works

- Terminals not shown wait in a `⧉ pane-stack` tab of the same workspace and keep running.
- When the shown terminal exits or is closed, the next one takes its place.
- Stacks live in pane metadata and in a state file, so they survive a herdr restart.
- Join and swap work across tabs and workspaces and keep the other panes' layout. They
  come from [herdr-mark](https://github.com/y4le/herdr-mark) (MIT, `LICENSE.herdr-mark`).

## Limits

- A stack lives in one workspace. Zoomed tabs are refused.
- A slot refilled after a resize comes back at the ratio saved at the last action.
- Closing the tab or workspace that holds a slot leaves its parked terminals parked.
- `C-a C-m` needs a terminal that reports `ctrl+m` apart from Enter (kitty keyboard
  protocol, as Ghostty does).

## Tests

```sh
go test ./...
./install.sh --build && tests/live.sh   # private herdr server; size tests need tmux
```
