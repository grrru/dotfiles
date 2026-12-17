# issue-tree

[Back to README](../../README.md)

One folder per issue under `WORKTREE`, holding a worktree of the issue branch
(`issue/<number>[-<tag>]`) for each repository involved. The CLI makes, changes, and cleans
up trees. Rex opens them with a shell in the issue folder on the left and `claude agents` on
the right: see [`rex/lib/issue_tree.lua`](../../rex/lib/issue_tree.lua) (`cmd+i` list,
`shift+cmd+i` new, `alt+cmd+i` clean up).

## Install

```sh
./install.sh   # build and link to ~/.local/bin/issue-tree
```

Needs Go 1.27.3+ (`ISSUE_TREE_GO=/path/to/go` to pick one). Run it again after pulling
changes.

## Command line

```sh
issue-tree list                       # --json for scripts
issue-tree show 42-auth
issue-tree setup 42 --tag auth --repo backend-api --repo frontend
issue-tree issue 42-auth https://github.com/o/r/issues/42
issue-tree session 42-auth worktree:backend-api
issue-tree clean 42-auth --remote keep   # --dry-run to preview
```

`issue-tree <command> --help` documents every flag. Exit codes: 0 success, 1 failure,
2 usage error, 3 confirmation needed (`--yes` answers it without a terminal).

A tree is named by its folder path or name, or by its issue number or link plus `--tag`.
Issues are told apart by repository and number, so two issues with the same number need
different tags.

Cleanup asks for `y` before deleting a remote branch, or before losing uncommitted
changes, unpushed commits, or other files in the issue folder.

## Settings

`WORKTREE` (issue folders) and `WORKSPACE` (repositories) come from the environment, then
from `KEY=VALUE` lines in `$ISSUE_TREE_CONFIG` (default `~/.config/issue-tree/config.sh`);
the later one wins. `issue-tree --help` lists the other keys (right pane command, folder,
and split ratio).
