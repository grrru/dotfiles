package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/spf13/cobra"
)

const (
	exitFail    = 1
	exitUsage   = 2
	exitConfirm = 3
)

// exitError 는 명령이 정한 종료 코드와 stderr 문구다. 문구가 비면 아무것도 쓰지 않는다.
type exitError struct {
	code int
	msg  string
}

func (e *exitError) Error() string { return e.msg }

func fail(code int, format string, a ...any) error {
	return &exitError{code, fmt.Sprintf(format, a...)}
}

// codeErr 는 종료 코드를 그대로 돌려주는 오류다. 0 이면 nil.
func codeErr(rc int) error {
	if rc == 0 {
		return nil
	}
	return &exitError{code: rc}
}

const rootLong = `Create, open, and clean up issue trees. An issue tree is a folder under $WORKTREE with a
worktree of the issue branch for each repository involved. The herdr popups (list C-a i,
new tree C-a I) run the same operations.

<tree> is one of:
  path          an issue folder, starting with / or ~
  folder name   a folder right under $WORKTREE, such as 42 or 42-auth
  issue         42, #42, or an issue link; add --tag unless the issue has only one tree

Settings come from the environment, and inside herdr also from KEY=VALUE lines in
"$(herdr plugin config-dir dotfiles.issue-tree)/config.sh":
  WORKTREE, WORKSPACE    issue folders, and repositories one level below
  ISSUE_TREE_RIGHT_CMD   right pane command; empty opens a shell (default "claude agents")
  ISSUE_TREE_RIGHT_CWD   right pane folder of a tree without a session folder:
                         main (first repository's main checkout) | worktree | issue
  ISSUE_TREE_RATIO       left pane width ratio (default 0.65)

Exit codes: 0 success, 1 failure, 2 usage error, 3 confirmation needed (clean).
setup exits 0 when at least one repository is attached; clean exits 1 when any step fails.

Requires git, and fzf 0.58+ for the popups.`

// execute 는 명령을 실행하고 종료 코드를 돌려준다. exitError 가 아닌 오류는 cobra 와 pflag 가 낸 사용법 오류다.
func execute(args []string) int {
	root := newRootCmd()
	root.SetArgs(args)
	cmd, err := root.ExecuteC()
	if err == nil {
		return 0
	}
	var e *exitError
	if errors.As(err, &e) {
		if e.msg != "" {
			fmt.Fprintln(os.Stderr, e.msg)
		}
		return e.code
	}
	fmt.Fprintln(os.Stderr, err)
	fmt.Fprintf(os.Stderr, "도움말 · %s --help\n", cmd.CommandPath())
	return exitUsage
}

func newRootCmd() *cobra.Command {
	root := &cobra.Command{
		Use:           "issue-tree",
		Short:         "Create, open, and clean up issue trees",
		Long:          rootLong,
		SilenceUsage:  true,
		SilenceErrors: true,
		Args:          cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			cmd.Help()
			return &exitError{code: exitUsage}
		},
	}
	root.AddGroup(&cobra.Group{ID: "tree", Title: "Tree commands:"}, &cobra.Group{ID: "popup", Title: "Popup commands:"})
	for _, c := range []*cobra.Command{listCmd(), showCmd(), openCmd(), setupCmd(), issueCmd(), sessionCmd(), cleanCmd()} {
		c.GroupID = "tree"
		root.AddCommand(c)
	}
	for _, c := range []*cobra.Command{
		{Use: "pick", Short: "Open the issue tree list popup", Args: cobra.NoArgs,
			RunE: func(*cobra.Command, []string) error { return codeErr(openPluginPane("picker")) }},
		{Use: "new", Short: "Open the new issue tree popup", Args: cobra.NoArgs,
			RunE: func(*cobra.Command, []string) error { return codeErr(openPluginPane("creator")) }},
	} {
		c.GroupID = "popup"
		root.AddCommand(c)
	}

	// popup 본체, herdr hook, fzf 콜백. fzf 가 넘기는 입력은 - 로 시작할 수 있어서 옵션으로 해석하지 않는다.
	root.AddCommand(
		internalCmd("picker", 0, func([]string) int { return popup(cmdPicker) }),
		internalCmd("creator", 0, func([]string) int { return popup(cmdCreator) }),
		internalCmd("restore-tags", 0, func([]string) int { return cmdRestoreTags() }),
		internalCmd("sync-tags", 0, func([]string) int { saveTags(); return 0 }),
		internalCmd("issue-preview", 1, func(a []string) int { return cmdIssuePreview(a[0], arg(a, 1)) }),
		internalCmd("form-items", 1, func(a []string) int { return cmdFormItems(a[0]) }),
		internalCmd("form-event", 2, func(a []string) int { return cmdFormEvent(a[0], a[1], arg(a, 2), arg(a, 3)) }),
		internalCmd("form-preview", 1, func(a []string) int { return cmdFormPreview(a[0], arg(a, 1), arg(a, 2)) }),
		internalCmd("form-repos", 1, func(a []string) int { return cmdFormRepos(a[0]) }),
		internalCmd("form-session", 1, func(a []string) int { return cmdFormSession(a[0]) }),
		internalCmd("repo-key", 2, func(a []string) int { return cmdRepoKey(a[0], a[1]) }),
		internalCmd("repo-preview", 1, func(a []string) int { return cmdRepoPreview(a[0]) }),
	)
	return root
}

func internalCmd(use string, minArgs int, run func([]string) int) *cobra.Command {
	return &cobra.Command{
		Use:                use,
		Hidden:             true,
		DisableFlagParsing: true,
		Args:               cobra.MinimumNArgs(minArgs),
		RunE:               func(_ *cobra.Command, a []string) error { return codeErr(run(a)) },
	}
}

func arg(args []string, i int) string {
	if i < len(args) {
		return args[i]
	}
	return ""
}

// needEnv 는 WORKTREE 와 WORKSPACE 가 폴더가 아니면 exit 1 오류다.
func needEnv() error {
	if p := envProblem(); p != "" {
		return &exitError{exitFail, p}
	}
	return nil
}

// treeByName 은 폴더 경로나 $WORKTREE 바로 아래 폴더 이름이 가리키는 tree 다. 아니면 빈 값.
func treeByName(input string) string {
	dir := ""
	switch {
	case strings.HasPrefix(input, "/") || strings.HasPrefix(input, "~"):
		dir = filepath.Clean(expandValue(input))
	case input != "" && !strings.Contains(input, "/"):
		dir = filepath.Join(worktreeDir, input)
	}
	if dir != "" && hasTracker(dir) {
		return dir
	}
	return ""
}

// treeArg 는 <tree> 인자를 이슈 폴더로 바꾼다. 하나로 정할 수 없으면 exit 2 오류다.
func treeArg(input, tag string) (string, error) {
	tag = sanitizeTag(tag)
	if strings.HasPrefix(input, "/") || strings.HasPrefix(input, "~") {
		dir := filepath.Clean(expandValue(input))
		if !hasTracker(dir) {
			return "", fail(exitUsage, "tree 아님 · %s (.issue-tracker 없음)", tilde(dir))
		}
		return dir, nil
	}
	if tag == "" && input != "" && !strings.Contains(input, "/") {
		if dir := filepath.Join(worktreeDir, input); hasTracker(dir) {
			return dir, nil
		}
	}
	num, ok := parseIssueRef(input)
	if !ok {
		return "", fail(exitUsage, "tree 없음 · '%s'\n목록 · issue-tree list", input)
	}
	issueRepo := parseIssueRepo(input)
	if tag != "" {
		dir, isTree, why := treeFor(num, tag, issueRepo)
		if isTree {
			return dir, nil
		}
		if why == "" {
			why = "없음"
		}
		return "", fail(exitUsage, "tree 없음 · %s (%s)\n목록 · issue-tree list", base(dir), why)
	}
	trees := treesForIssue(num, issueRepo)
	switch len(trees) {
	case 1:
		return trees[0], nil
	case 0:
		if others := sameNumberTrees(num); len(others) > 0 {
			return "", fail(exitUsage, "tree 없음 · %s\n번호가 같은 다른 이슈의 tree · %s", issueLabel(issueRepo, num), strings.Join(others, " "))
		}
		return "", fail(exitUsage, "tree 없음 · %s\n목록 · issue-tree list", issueLabel(issueRepo, num))
	}
	var names []string
	for _, d := range trees {
		names = append(names, base(d))
	}
	return "", fail(exitUsage, "tree 여러 개 · %s\n폴더 이름이나 --tag 로 고르기", strings.Join(names, " "))
}

// addTreeFlags 는 <tree> 를 받는 명령에 --tag 를 단다.
func addTreeFlags(cmd *cobra.Command, tag *string) {
	cmd.Flags().StringVar(tag, "tag", "", "tag of the tree when <tree> is an issue number or link")
	cmd.RegisterFlagCompletionFunc("tag", completeTags)
}

// printWorkspace 는 연 워크스페이스와, 옮긴 패널이 있으면 그 패널 줄을 쓴다.
func printWorkspace(ws, pane string) {
	fmt.Printf("workspace  %s (%s)\n", workspaceLabel(ws), ws)
	if pane != "" {
		fmt.Printf("pane       %s\n", pane)
	}
}

// 자동완성 후보는 파일과 herdr pane·workspace 목록만 읽는다. git fetch 나 claude 처럼 느린 명령은 부르지 않는다.

// completeTree 는 첫 인자 <tree> 의 후보다. 폴더 이름을 tracker 수정 시각이 늦은 순으로 낸다.
func completeTree(_ *cobra.Command, args []string, _ string) ([]string, cobra.ShellCompDirective) {
	if len(args) > 0 {
		return nil, cobra.ShellCompDirectiveNoFileComp
	}
	type item struct {
		name, desc string
		mod        int64
	}
	var items []item
	for _, dir := range treeDirs() {
		var mod int64
		if fi, err := os.Stat(filepath.Join(dir, trackerName)); err == nil {
			mod = fi.ModTime().Unix()
		}
		desc := "#" + issueNum(dir)
		if t := treeTag(dir); t != "" {
			desc += " " + t
		}
		if names := repoNames(dir); names != "" {
			desc += " · " + names
		}
		items = append(items, item{base(dir), desc, mod})
	}
	sort.SliceStable(items, func(a, b int) bool { return items[a].mod > items[b].mod })
	out := make([]string, len(items))
	for i, it := range items {
		out[i] = it.name + "\t" + it.desc
	}
	return out, cobra.ShellCompDirectiveNoFileComp
}

// completeIssue 는 setup 첫 인자의 후보다. tree 폴더 이름과, 지금 tree 들의 이슈 번호와 그 태그다.
func completeIssue(cmd *cobra.Command, args []string, toComplete string) ([]string, cobra.ShellCompDirective) {
	if len(args) > 0 {
		return nil, cobra.ShellCompDirectiveNoFileComp
	}
	out, _ := completeTree(cmd, args, toComplete)
	tags := map[string][]string{}
	var nums []string
	for _, dir := range treeDirs() {
		n := issueNum(dir)
		if _, ok := tags[n]; !ok {
			nums = append(nums, n)
			tags[n] = nil
		}
		if t := treeTag(dir); t != "" {
			tags[n] = append(tags[n], t)
		}
	}
	for _, n := range nums {
		desc := strings.Join(tags[n], " ")
		if desc == "" {
			desc = "no tag"
		}
		out = append(out, n+"\t"+desc)
	}
	return out, cobra.ShellCompDirectiveNoFileComp
}

// completeTags 는 첫 인자로 준 이슈의 tree 태그다.
func completeTags(_ *cobra.Command, args []string, _ string) ([]string, cobra.ShellCompDirective) {
	if len(args) == 0 {
		return nil, cobra.ShellCompDirectiveNoFileComp
	}
	num, ok := parseIssueRef(args[0])
	if !ok {
		return nil, cobra.ShellCompDirectiveNoFileComp
	}
	var out []string
	for _, dir := range treesForIssue(num, parseIssueRepo(args[0])) {
		if t := treeTag(dir); t != "" {
			out = append(out, t+"\t"+repoNames(dir))
		}
	}
	return out, cobra.ShellCompDirectiveNoFileComp
}

// setupTreeDir 는 명령줄의 이슈와 --tag 가 가리키는 기존 tree 다. 없으면 빈 값.
func setupTreeDir(cmd *cobra.Command, args []string) string {
	if len(args) == 0 {
		return ""
	}
	tag, _ := cmd.Flags().GetString("tag")
	if dir, _, _, existing, err := setupTarget(args[0], tag, cmd.Flags().Changed("tag")); err == nil && existing {
		return dir
	}
	return ""
}

// completeRepos 는 --repo 후보다. tree 에 이미 있거나 명령줄에 이미 준 레포는 뺀다. 경로를 쓰기 시작하면
// 폴더 완성으로 넘긴다.
func completeRepos(cmd *cobra.Command, args []string, toComplete string) ([]string, cobra.ShellCompDirective) {
	if strings.HasPrefix(toComplete, "/") || strings.HasPrefix(toComplete, "~") || strings.HasPrefix(toComplete, ".") {
		return nil, cobra.ShellCompDirectiveFilterDirs
	}
	skip := map[string]bool{}
	if dir := setupTreeDir(cmd, args); dir != "" {
		for _, r := range repoRows(dir) {
			skip[base(r.Repo)] = true
		}
	}
	given, _ := cmd.Flags().GetStringArray("repo")
	for _, g := range given {
		skip[base(strings.TrimSuffix(g, "/"))] = true
	}
	var out []string
	for _, r := range allRepos() {
		if !skip[base(r)] {
			out = append(out, base(r)+"\t"+currentBranch(r))
		}
	}
	return out, cobra.ShellCompDirectiveNoFileComp
}

// sessionCompletions 는 세션 폴더 값 후보다. 경로를 쓰기 시작하면 폴더 완성으로 넘긴다.
func sessionCompletions(repoNames []string, toComplete string) ([]string, cobra.ShellCompDirective) {
	if strings.HasPrefix(toComplete, "/") || strings.HasPrefix(toComplete, "~") || strings.HasPrefix(toComplete, ".") {
		return nil, cobra.ShellCompDirectiveFilterDirs
	}
	out := []string{"issue\tissue folder", "worktree\tfirst repository's worktree", "main\tfirst repository's main checkout"}
	for _, n := range repoNames {
		out = append(out, "worktree:"+n+"\t"+n+" worktree", "main:"+n+"\t"+n+" main checkout")
	}
	return out, cobra.ShellCompDirectiveNoFileComp
}

func completeSetupSession(cmd *cobra.Command, args []string, toComplete string) ([]string, cobra.ShellCompDirective) {
	var names []string
	seen := map[string]bool{}
	if dir := setupTreeDir(cmd, args); dir != "" {
		for _, r := range repoRows(dir) {
			names = append(names, base(r.Repo))
			seen[base(r.Repo)] = true
		}
	}
	given, _ := cmd.Flags().GetStringArray("repo")
	for _, g := range given {
		if n := base(strings.TrimSuffix(g, "/")); !seen[n] {
			names = append(names, n)
			seen[n] = true
		}
	}
	return sessionCompletions(names, toComplete)
}

// completePanes 는 --here, --pane 후보다. 대화 중인 패널($HERDR_PANE_ID)이 먼저 온다.
func completePanes(_ *cobra.Command, _ []string, _ string) ([]string, cobra.ShellCompDirective) {
	labels := map[string]string{}
	for _, w := range workspaceList() {
		labels[w.WorkspaceID] = w.Label
	}
	self := os.Getenv("HERDR_PANE_ID")
	var out []string
	if self != "" {
		out = append(out, self+"\tthis pane")
	}
	for _, p := range paneList("") {
		if p.PaneID == self {
			continue
		}
		out = append(out, p.PaneID+"\t"+labels[p.WorkspaceID]+" · "+tilde(p.Cwd))
	}
	return out, cobra.ShellCompDirectiveNoFileComp
}

func completeRemote(*cobra.Command, []string, string) ([]string, cobra.ShellCompDirective) {
	return []string{"delete\talso delete the remote branch", "keep\tkeep the remote branch"}, cobra.ShellCompDirectiveNoFileComp
}
