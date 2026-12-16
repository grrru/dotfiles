package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	"github.com/spf13/cobra"
)

type wsJSON struct {
	ID    string `json:"id"`
	Label string `json:"label"`
	How   string `json:"how"`
}

type repoJSON struct {
	Repo          string   `json:"repo"`
	Worktree      string   `json:"worktree"`
	Exists        bool     `json:"exists"`
	Dirty         int      `json:"dirty"`
	Ahead         int      `json:"ahead"`
	Last          int64    `json:"last"`
	CurrentBranch string   `json:"current_branch,omitempty"`
	Subject       string   `json:"subject,omitempty"`
	Changed       []string `json:"changed,omitempty"`
}

// treeJSON 은 list·show 가 내는 tree 하나다. 여는 쪽(herdr, Rex)이 그대로 쓰도록 tree 를 열 때의 모양도
// 싣는다: session_cwd 는 오른쪽 패널이 뜨는 폴더, right_cmd 는 거기서 띄울 명령(빈 값이면 셸만),
// ratio 는 왼쪽 패널 너비 비율이다. workspace 는 `issue-tree herdr` 로 부를 때만 찾는다.
type treeJSON struct {
	Dir          string     `json:"dir"`
	Name         string     `json:"name"`
	Num          string     `json:"num"`
	Tag          string     `json:"tag"`
	IssueRepo    string     `json:"issue_repo"`
	Branch       string     `json:"branch"`
	ID           string     `json:"id"`
	SessionCwd   string     `json:"session_cwd"`
	RightCmd     string     `json:"right_cmd"`
	Ratio        string     `json:"ratio"`
	Latest       int64      `json:"latest"`
	Workspace    *wsJSON    `json:"workspace,omitempty"`
	Repos        []repoJSON `json:"repos"`
	OtherEntries []string   `json:"other_entries,omitempty"`
}

// cachedLabel 은 wsLoad 가 읽어 둔 워크스페이스 이름이다.
func cachedLabel(ws string) string {
	for _, w := range wsState.tags {
		if w.WorkspaceID == ws {
			return w.Label
		}
	}
	return ""
}

// collectTree 는 tree 하나의 상태다. detail 이면 레포별 브랜치·마지막 커밋 제목·바뀐 파일과 이슈 폴더의
// 다른 항목까지 읽는다.
func collectTree(dir string, detail bool) treeJSON {
	t := treeJSON{
		Dir: dir, Name: base(dir), Num: issueNum(dir), Tag: treeTag(dir),
		IssueRepo: trackerGet(dir, "ISSUE_REPO"), Branch: trackerGet(dir, "BRANCH"), ID: treeID(dir),
		SessionCwd: rightCwdFor(dir), RightCmd: rightCmd, Ratio: ratio, Repos: []repoJSON{},
	}
	if fi, err := os.Stat(filepath.Join(dir, trackerName)); err == nil {
		t.Latest = fi.ModTime().Unix()
	}
	if herdrMode {
		if ws, how, ok := workspaceFor(dir); ok {
			t.Workspace = &wsJSON{ws, cachedLabel(ws), how}
		}
	}
	tracked := map[string]bool{}
	for _, r := range repoRows(dir) {
		tracked[base(r.Worktree)] = true
		rj := repoJSON{Repo: r.Repo, Worktree: r.Worktree}
		if st, ok := repoInfo(r.Worktree); ok {
			rj.Exists, rj.Dirty, rj.Ahead, rj.Last = true, st.Dirty, st.Ahead, st.Last
			t.Latest = max(t.Latest, st.Last)
			if detail {
				rj.CurrentBranch = currentBranch(r.Worktree)
				rj.Subject, _ = git(r.Worktree, "log", "-1", "--format=%s")
				if st.Dirty > 0 {
					rj.Changed = changedNames(r.Worktree)
				}
			}
		}
		t.Repos = append(t.Repos, rj)
	}
	if detail {
		t.OtherEntries = otherEntries(dir, tracked)
	}
	return t
}

// listTrees 는 tree 를 최근 작업순(레포 마지막 커밋과 tracker 수정 시각 중 늦은 쪽)으로 돌려준다.
func listTrees() []treeJSON {
	dirs := treeDirs()
	trees := make([]treeJSON, len(dirs))
	for i, d := range dirs {
		trees[i] = collectTree(d, false)
	}
	idx := map[string]int{}
	for i, d := range dirs {
		idx[d] = i
	}
	sort.SliceStable(trees, func(a, b int) bool {
		if trees[a].Latest != trees[b].Latest {
			return trees[a].Latest > trees[b].Latest
		}
		return strconv.Itoa(idx[trees[a].Dir]) > strconv.Itoa(idx[trees[b].Dir])
	})
	return trees
}

// repoBadges 는 목록의 레포별 상태 "api ✎4   web ✓" 다.
func repoBadges(t treeJSON) string {
	out := ""
	for _, r := range t.Repos {
		if !r.Exists {
			out += "   " + base(r.Repo) + " " + RED + "없음" + RESET
			continue
		}
		out += "   " + base(r.Repo) + " " + badges(r.Dirty, r.Ahead)
	}
	return strings.TrimPrefix(out, " ")
}

func writeJSON(v any) error {
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return &exitError{exitFail, err.Error()}
	}
	return nil
}

func listCmd(herdr bool) *cobra.Command {
	var asJSON bool
	cmd := &cobra.Command{
		Use:   "list",
		Short: "List trees, most recently worked on first",
		Long:  listLong(herdr),
		Args:  cobra.NoArgs,
		RunE: func(*cobra.Command, []string) error {
			if err := needEnv(); err != nil {
				return err
			}
			trees := listTrees()
			if asJSON {
				return writeJSON(trees)
			}
			numw, tagw := 0, 1
			for _, t := range trees {
				numw = max(numw, len(t.Num)+1)
				tagw = max(tagw, len(t.Tag))
			}
			for _, t := range trees {
				dot := ""
				if herdrMode {
					dot = MUTED + "○" + RESET + " "
					if t.Workspace != nil {
						dot = GREEN + "●" + RESET + " "
					}
				}
				tag := t.Tag
				if tag == "" {
					tag = "—"
				}
				when := ago(t.Latest)
				when += strings.Repeat(" ", max(0, 10-cellWidth(when)))
				fmt.Printf("%s%s%s%s  %s%s%s  %s%s%s  %s\n", dot, BLUE, pad("#"+t.Num, numw), RESET,
					BOLD, pad(tag, tagw), RESET, MUTED, when, RESET, repoBadges(t))
			}
			return nil
		},
	}
	cmd.Flags().BoolVar(&asJSON, "json", false, "print a JSON array")
	return cmd
}

func showCmd(herdr bool) *cobra.Command {
	var tag string
	var asJSON bool
	cmd := &cobra.Command{
		Use:               "show <tree>",
		Short:             "Show a tree's details",
		Long:              showLong(herdr),
		Args:              cobra.ExactArgs(1),
		ValidArgsFunction: completeTree,
		RunE: func(_ *cobra.Command, args []string) error {
			if err := needEnv(); err != nil {
				return err
			}
			dir, err := treeArg(args[0], tag)
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(collectTree(dir, true))
			}
			printShow(dir)
			return nil
		},
	}
	addTreeFlags(cmd, &tag)
	cmd.Flags().BoolVar(&asJSON, "json", false, "print JSON")
	return cmd
}

func issueCmd() *cobra.Command {
	var tag string
	var clear bool
	cmd := &cobra.Command{
		Use:   "issue <tree> [<issue link> | <host>/<owner>/<repo>]",
		Short: "Show or set the tree's issue repository",
		Long: `Show the tree's issue, or set its issue repository (ISSUE_REPO) from an issue link with
the tree's number or from <host>/<owner>/<repo>. --clear removes it; a tree without one
matches a bare issue number. Folder and branch names stay as they are.`,
		Args:              cobra.RangeArgs(1, 2),
		ValidArgsFunction: completeTree,
		RunE: func(_ *cobra.Command, args []string) error {
			if err := needEnv(); err != nil {
				return err
			}
			if clear && len(args) > 1 {
				return fail(exitUsage, "--clear 와 값은 함께 못 씀")
			}
			dir, err := treeArg(args[0], tag)
			if err != nil {
				return err
			}
			num, cur := issueNum(dir), trackerGet(dir, "ISSUE_REPO")
			if !clear && len(args) == 1 {
				fmt.Printf("issue      %s\n", issueLabel(cur, num))
				return nil
			}
			repo := ""
			if !clear {
				var problem string
				if repo, problem = issueRepoInput(args[1], num); problem != "" {
					return &exitError{exitUsage, problem}
				}
			}
			if repo != cur {
				if err := setIssueRepo(dir, repo); err != nil {
					return fail(exitFail, "저장 실패 · %v", err)
				}
			}
			fmt.Printf("issue      %s\n", issueLabel(repo, num))
			return nil
		},
	}
	addTreeFlags(cmd, &tag)
	cmd.Flags().BoolVar(&clear, "clear", false, "remove the issue repository")
	return cmd
}

func sessionCmd() *cobra.Command {
	var tag string
	var reset bool
	cmd := &cobra.Command{
		Use:   "session <tree> [<where>]",
		Short: "Show or set the tree's session folder",
		Long: `Show or set the tree's session folder, where the workspace's right pane (claude agents)
and the Claude sessions made from it start. <where> is issue | worktree[:<repo>] |
main[:<repo>] | a folder path, using the first repository when none is named. --default
removes the setting so ISSUE_TREE_RIGHT_CWD applies.

clean removes only sessions started inside the issue folder, so a session started in a
main checkout stays. A workspace or session that is already open picks up the change when
it is next made.`,
		Args: cobra.RangeArgs(1, 2),
		ValidArgsFunction: func(cmd *cobra.Command, args []string, toComplete string) ([]string, cobra.ShellCompDirective) {
			if len(args) != 1 {
				return completeTree(cmd, args, toComplete)
			}
			dir, err := treeArg(args[0], tag)
			if err != nil {
				return nil, cobra.ShellCompDirectiveNoFileComp
			}
			var names []string
			for _, r := range repoRows(dir) {
				names = append(names, base(r.Repo))
			}
			return sessionCompletions(names, toComplete)
		},
		RunE: func(_ *cobra.Command, args []string) error {
			if err := needEnv(); err != nil {
				return err
			}
			if reset && len(args) > 1 {
				return fail(exitUsage, "--default 와 값은 함께 못 씀")
			}
			dir, err := treeArg(args[0], tag)
			if err != nil {
				return err
			}
			rows := repoRows(dir)
			cur := trackerGet(dir, "SESSION_CWD")
			if !reset && len(args) == 1 {
				fmt.Printf("session    %s\n", sessionText(dir, rows, cur))
				fmt.Printf("path       %s\n", tilde(rightCwdFor(dir)))
				return nil
			}
			path := ""
			if !reset {
				if path, err = sessionArg(args[1], dir, rows); err != nil {
					return &exitError{exitUsage, err.Error()}
				}
			}
			if path != cur {
				if err := setSessionCwd(dir, path); err != nil {
					return fail(exitFail, "저장 실패 · %v", err)
				}
			}
			fmt.Printf("session    %s\n", sessionText(dir, rows, path))
			fmt.Printf("path       %s\n", tilde(rightCwdFor(dir)))
			return nil
		},
	}
	addTreeFlags(cmd, &tag)
	cmd.Flags().BoolVar(&reset, "default", false, "remove the session folder setting")
	return cmd
}

func listLong(herdr bool) string {
	if herdr {
		return "List trees, most recently worked on first. ● marks a tree whose workspace is open."
	}
	return "List trees, most recently worked on first."
}

func showLong(herdr bool) string {
	if herdr {
		return `Show the tree's issue, workspace, branch, and session folder, then each repository's
state, last commit, and changed files, and the other entries in the issue folder.`
	}
	return `Show the tree's issue, branch, and session folder, then each repository's state, last
commit, and changed files, and the other entries in the issue folder.`
}
