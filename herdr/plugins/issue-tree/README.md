# issue-tree

[Back to README](../../../README.md)

One folder per issue under `WORKTREE`, holding a worktree of the issue branch
(`issue/<number>[-<tag>]`) for each repository involved. The CLI makes, changes, and cleans
up trees; herdr or Rex opens them with a shell in the issue folder on the left and
`claude agents` on the right.

- herdr: `issue-tree herdr …` and the popups below (this folder is also a herdr plugin).
- Rex: [`rex/init.lua`](../../../rex/init.lua) (`cmd+i` list, `shift+cmd+i` new,
  `alt+cmd+i` clean up).

## Install

```sh
./install.sh           # build and link to ~/.local/bin/issue-tree
./install.sh --build   # build only
```

Needs Go 1.27.3+ (`ISSUE_TREE_GO=/path/to/go` to pick one), herdr 0.9.5+, and fzf 0.58+.
Run it again after pulling changes.

## Keys

`C-a i` opens the tree list, most recently worked on first; `C-a I` the new tree form.

| Key in the list | Action |
| --- | --- |
| `Enter` | Open the tree's workspace |
| `C-o` | New tree |
| `C-r` | Add repositories to the tree |
| `C-e` | Set the tree's issue repository (issue link or `host/owner/repo`) |
| `C-s` | Choose the session folder (the right pane's folder) |
| `C-x` | Clean up: worktrees, branches, Claude sessions in the issue folder, workspace |

Cleanup asks for `y` before deleting a remote branch, or before losing uncommitted
changes, unpushed commits, or other files in the issue folder.

## Command line

```sh
issue-tree list                       # --json for scripts
issue-tree show 42-auth
issue-tree setup 42 --tag auth --repo backend-api --repo frontend
issue-tree issue 42-auth https://github.com/o/r/issues/42
issue-tree session 42-auth worktree:backend-api
issue-tree clean 42-auth --remote keep   # --dry-run to preview

issue-tree herdr open 42-auth         # the same, plus opening or closing the workspace
issue-tree herdr setup 42-auth --repo web
issue-tree herdr clean 42-auth --remote delete
```

`issue-tree <command> --help` documents every flag. Exit codes: 0 success, 1 failure,
2 usage error, 3 confirmation needed (`--yes` answers it without a terminal).

A tree is named by its folder path or name, or by its issue number or link plus `--tag`.
Issues are told apart by repository and number, so two issues with the same number need
different tags.

## Settings

`WORKTREE` (issue folders) and `WORKSPACE` (repositories) come from the environment, then
from `KEY=VALUE` lines in `$ISSUE_TREE_CONFIG` (default `~/.config/issue-tree/config.sh`),
then inside herdr from the plugin's `config.sh`; the later one wins. `issue-tree --help`
lists the other keys (right pane command, folder, and split ratio).
