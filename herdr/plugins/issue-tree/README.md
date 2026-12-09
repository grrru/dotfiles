# issue-tree

[Back to README](../../../README.md)

A herdr plugin for issue trees: one folder per issue under `WORKTREE`, holding a worktree
of the issue branch (`issue/<number>[-<tag>]`) for each repository involved. It opens a
tree as a herdr workspace with a shell in the issue folder on the left and
`claude agents` on the right. Claude sessions made from that pane start in its folder, the
tree's session folder.

## Install

```sh
./install.sh           # build and link
./install.sh --build   # build only
```

Building needs Go 1.27.3 or newer. The script finds it on `PATH`, under `~/sdk/go*/`, or in
`/usr/local/go/` even when the shell's `GOROOT` points at an older one;
`ISSUE_TREE_GO=/path/to/go` picks one. Running needs herdr 0.9.5 or newer and fzf 0.58 or
newer. The binary is not tracked, so run the script again after pulling changes. The
dotfiles `install.sh` does not run it.

## Keys

| Key | Action |
| --- | --- |
| `C-a i` | Issue tree list, most recently worked on first |
| `C-a I` | New issue tree form |

In the list (each key runs the same operation as the command next to it):

| Key | Action | Command |
| --- | --- | --- |
| `Enter` | Open the tree's workspace | `open` |
| `C-o` | Create a tree | `setup` |
| `C-r` | Add repositories to the tree | `setup` |
| `C-e` | Set or clear the tree's issue repository from an issue link or `host/owner/repo` | `issue` |
| `C-s` | Choose the tree's session folder: a repository's main checkout, the issue folder, or a typed path | `session` |
| `C-x` | Remove the tree's worktrees and branches, deleting the remote branch by default, and stop and remove from `claude agents` the Claude background sessions started in the issue folder | `clean` |

The list's cards and detail pane are `list` and `show`, and the cleanup preview is
`clean --dry-run`.

Deleting the remote branch always asks for `y` first. Keeping it asks only when the cleanup
would lose uncommitted changes, commits found nowhere else, or other files in the issue
folder; `C-x` lists those either way.

## Session folder

In the new tree form the session folder list opens right after the repositories are chosen,
with the cursor on the main checkout of the first repository picked, so `Enter` keeps it.
It also lists the other repositories' main checkouts and the issue folder; typing a path
that starts with `/` or `~` uses that folder instead. `Esc` leaves it to
`ISSUE_TREE_RIGHT_CWD` (the first repository's main checkout unless set). The choice is
saved as `SESSION_CWD` in `.issue-tracker` and used the next time the tree's workspace is
created, so a workspace that is already open keeps its pane. Cleanup removes only sessions
running inside the issue folder: a session started in a main checkout stays.

## Issues and trees

The issue folder's `.issue-tracker` records the issue number, the branch, and the
worktrees. A tree created from an issue link, or given one with `C-e`, also records the
issue's `host/owner/repo` as `ISSUE_REPO`. Issues are told apart by repository and number:
a tree without `ISSUE_REPO` matches only a bare number, and a tree with it matches only a
link to that repository. Folder and branch names carry only the number and tag, so two
issues with the same number need different tags.

## Command line

`install.sh` links the binary to `~/.local/bin/issue-tree`, and `zsh/zsh_config.sh` loads
its zsh completion. `issue-tree --help` and `issue-tree <command> --help` list every
command and flag.

```sh
issue-tree list                       # trees, most recently worked on first (--json)
issue-tree show 42-auth               # the detail pane (--json)
issue-tree setup 42 --tag auth --repo backend-api --repo frontend
issue-tree open 42-auth
issue-tree issue 42-auth https://github.com/o/r/issues/42
issue-tree session 42-auth worktree:backend-api
issue-tree clean 42-auth --dry-run    # what cleanup would remove and why (--json)
issue-tree clean 42-auth --remote keep
```

A tree is named by its folder path, its folder name under `WORKTREE`, or its issue number
or link with `--tag`; a bare number works when that issue has one tree.

`setup` creates the tree, or adds the repositories to an existing tree, and opens it in a
new workspace. It takes an issue or a tree's folder name (`issue-tree setup 42-auth --repo
web`). Without `--tag`, an issue with exactly one tree gets the repositories added to that
tree; with several trees, or only trees of another issue with the same number, `setup`
stops instead of making a new untagged tree (`--tag ""` makes one). `--repo` takes a repository name under `WORKSPACE`, or a path
to the main checkout of any repository elsewhere; two repositories with the same folder
name cannot share a tree, since worktrees are named `<folder>_<tree>`.

`--here <pane_id>` turns that pane's workspace into the tree's workspace instead,
`--pane <pane_id>` moves that pane into the new workspace, and `--no-open` only creates
the tree. An agent running in herdr passes its own pane as
`"$HERDR_PANE_ID"`. `--session issue|worktree[:<repo>]|main[:<repo>]|<path>` sets the
session folder, using the first repository when none is named. `open` takes the same
`--here` and `--pane`.

`clean` needs `--remote delete` or `--remote keep`. It asks for `y` on the same terms as
`C-x`; without a terminal `--yes` answers it, and without `--yes` it exits with 3 and
removes nothing. The workspace closes last, after the results are printed: a tagged
workspace always, a workspace found by pane folders only when every pane is in the issue
folder or a main checkout. `--keep-workspace` leaves it open. When the calling pane is in
that workspace, closing it ends the caller too, and `--dry-run` says so.

Exit codes: 0 success, 1 failure, 2 usage error, 3 confirmation needed. `setup` exits
with 0 when at least one repository is attached even if others fail; `clean` exits with 1
when any step fails.

## Settings

`WORKTREE` (issue folders) and `WORKSPACE` (repositories, one level below) come from the
herdr server's environment, or from `KEY=VALUE` lines in
`$(herdr plugin config-dir dotfiles.issue-tree)/config.sh`. That file can also set the
right pane's command, its working directory, and the split ratio; `issue-tree --help`
lists the keys.
