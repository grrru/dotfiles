package main

import (
	"errors"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"strings"

	"github.com/spf13/cobra"
)

// setupRepo 는 브랜치를 만들고 worktree 를 붙인다. 돌려주는 note 는 경고 한 줄이다.
// fetch 가 실패하면 마지막으로 받아 둔 origin 기준으로 만들고 경고만 남긴다.
func setupRepo(repo, branch, wp string) (string, error) {
	note := ""
	if _, _, code := gitNet(repo, "fetch", "--quiet"); code != 0 {
		note = "fetch 실패 · 기존 origin 기준"
	}
	def := defaultBranch(repo)
	if !showRef(repo, "refs/heads/"+branch) {
		if _, _, code := gitErr(repo, "branch", branch, "origin/"+def); code != 0 {
			if _, stderr, code := gitErr(repo, "branch", branch, def); code != 0 {
				return note, errors.New(errMsg(stderr))
			}
		}
	}
	if _, stderr, code := gitErr(repo, "worktree", "add", "--quiet", wp, branch); code != 0 {
		return note, errors.New(errMsg(stderr))
	}
	return note, nil
}

// setupEvent 는 레포 하나의 진행이다. kind 는 start(준비 중) · exist(이미 있음) · ok · fail 이고,
// note 는 ok 의 경고나 fail 의 까닭이다.
type setupEvent struct {
	repo, wt, kind, note string
}

type setupResult struct {
	ok, existed, failed int
	interrupted         bool
}

// setupTree 는 레포마다 브랜치와 worktree 를 만들고 tracker 를 쓴다. 진행은 report 로 알린다.
// tracker 에는 성공한 레포만 남고, 새로 만든 폴더는 모두 실패하면 지운다. Ctrl-C 는 지금 레포까지만 하고 멈춘다.
// tracker 에 이미 ISSUE_REPO 가 있으면 issueRepo 대신 그 값을 그대로 둔다. session 이 비면 tracker 의
// SESSION_CWD 를 그대로 둔다.
func setupTree(dir, num, issueRepo, branch, session string, repos []string, report func(setupEvent)) setupResult {
	var entries []repoRow
	id := ""
	newDir := false
	if hasTracker(dir) {
		id = treeID(dir)
		entries = repoRows(dir)
		if r := trackerGet(dir, "ISSUE_REPO"); r != "" {
			issueRepo = r
		}
		if session == "" {
			session = trackerGet(dir, "SESSION_CWD")
		}
	} else {
		newDir = true
		os.MkdirAll(dir, 0o755)
	}

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt)
	defer signal.Stop(sig)

	var res setupResult
	for _, repo := range repos {
		select {
		case <-sig:
			res.interrupted = true
		default:
		}
		if res.interrupted {
			break
		}
		wp := filepath.Join(dir, base(repo)+"_"+base(dir))
		report(setupEvent{repo: repo, wt: wp, kind: "start"})
		if exists(wp) {
			report(setupEvent{repo: repo, wt: wp, kind: "exist"})
			entries = addRow(entries, repoRow{repo, wp})
			res.existed++
			continue
		}
		note, err := setupRepo(repo, branch, wp)
		if err == nil {
			report(setupEvent{repo: repo, wt: wp, kind: "ok", note: note})
			entries = append(entries, repoRow{repo, wp})
			res.ok++
		} else {
			res.failed++
			msg := err.Error()
			if msg == "" {
				msg = "실패"
			}
			report(setupEvent{repo: repo, wt: wp, kind: "fail", note: msg})
			if isDir(wp) {
				os.Remove(wp)
			}
		}
		select {
		case <-sig:
			res.interrupted = true
		default:
		}
	}

	if len(entries) > 0 {
		if id == "" {
			id = newID()
		}
		writeTracker(dir, num, issueRepo, branch, id, session, entries)
	} else if newDir {
		os.Remove(dir)
	}
	return res
}

// printSetupHeader 는 setup 진행 앞의 "브랜치 → 폴더" 줄이다.
func printSetupHeader(branch, dir string) {
	fmt.Printf("%s%s%s  %s→ %s/%s\n", BOLD, branch, RESET, MUTED, tilde(dir), RESET)
	fmt.Println()
}

// printSetupEvent 는 레포마다 결과 한 줄을 쓴다. TTY 면 준비 중 줄을 쓰고 결과 줄로 덮어쓴다.
func printSetupEvent(e setupEvent) {
	tty := isTTY(os.Stdout)
	eol := ""
	if tty {
		eol = "\r\x1b[K"
	}
	name := base(e.repo)
	switch e.kind {
	case "start":
		if tty {
			fmt.Printf("  %s⋯%s %s %s준비 중%s", MUTED, RESET, name, MUTED, RESET)
		}
	case "exist":
		fmt.Printf("%s  %s %s  %s기존 · %s%s\n", eol, SKIP, name, MUTED, tilde(e.wt), RESET)
	case "ok":
		extra := ""
		if e.note != "" {
			extra = "  " + YELLOW + e.note + RESET
		}
		fmt.Printf("%s  %s %s  %s%s%s%s\n", eol, OK, name, MUTED, tilde(e.wt), RESET, extra)
	case "fail":
		fmt.Printf("%s  %s %s  %s%s%s\n", eol, FAIL, name, RED, e.note, RESET)
	}
}

// doSetup 은 popup 의 setup 이다. 화면을 지우고 진행을 보인 뒤, 실패나 중단이 있으면 입력을 기다린다.
// 새로 만든 worktree 가 하나라도 있으면 true.
func doSetup(dir, num, issueRepo, branch, session string, repos []string) bool {
	clearScreen()
	printSetupHeader(branch, dir)
	res := setupTree(dir, num, issueRepo, branch, session, repos, printSetupEvent)
	next := "닫기"
	if res.ok > 0 {
		next = "tree 열기"
	}
	if res.interrupted {
		pause("중단 · ↵ " + next)
	} else if res.failed > 0 {
		if res.ok == 0 {
			next = "돌아가기"
		}
		pause(fmt.Sprintf("실패 %d개 · ↵ %s", res.failed, next))
	}
	return res.ok > 0
}

type setupOpts struct {
	tag, pane, here, session string
	repos                    []string
	noOpen                   bool
}

func setupCmd() *cobra.Command {
	var o setupOpts
	cmd := &cobra.Command{
		Use:   "setup <issue>",
		Short: "Create a tree or add repositories to it, then open it",
		Long: `Create the tree for <issue>, or add repositories to the issue's tree with that tag, then
open its workspace. A new tree needs at least one --repo; without --repo an existing tree
is only opened.

<issue> is a number, #number, or issue link. A link's <host>/<owner>/<repo> is kept as the
tree's issue repository. Issues are told apart by repository and number, so a folder that
belongs to another issue (another repository, or a repository on one side only) is left
alone; use another --tag.`,
		Example: `  issue-tree setup 42 --tag auth --repo backend-api --repo frontend
  issue-tree setup 42 --tag auth --here "$HERDR_PANE_ID"
  issue-tree setup https://github.com/o/r/issues/42 --repo backend-api --no-open`,
		Args:              cobra.ExactArgs(1),
		ValidArgsFunction: completeIssue,
		RunE: func(_ *cobra.Command, args []string) error {
			return runSetup(args[0], o)
		},
	}
	f := cmd.Flags()
	f.StringVar(&o.tag, "tag", "", "tree tag, appended to the folder and branch names")
	f.StringArrayVar(&o.repos, "repo", nil, "repository to add: a name under $WORKSPACE, or a path to any repository's main checkout (repeatable)")
	f.StringVar(&o.session, "session", "", "session folder: issue | worktree[:<repo>] | main[:<repo>] | path")
	f.StringVar(&o.here, "here", "", "turn this pane's workspace into the tree's workspace")
	f.StringVar(&o.pane, "pane", "", "create the tree's workspace and move this pane into it")
	f.BoolVar(&o.noOpen, "no-open", false, "do not open a workspace")
	cmd.MarkFlagsMutuallyExclusive("here", "pane")
	cmd.MarkFlagsMutuallyExclusive("here", "no-open")
	cmd.RegisterFlagCompletionFunc("tag", completeTags)
	cmd.RegisterFlagCompletionFunc("repo", completeRepos)
	cmd.RegisterFlagCompletionFunc("session", completeSetupSession)
	cmd.RegisterFlagCompletionFunc("here", completePanes)
	cmd.RegisterFlagCompletionFunc("pane", completePanes)
	return cmd
}

// runSetup 은 레포 이름과 워크스페이스를 모두 확인한 뒤에만 만든다.
func runSetup(ref string, o setupOpts) error {
	if err := needEnv(); err != nil {
		return err
	}
	num, okNum := parseIssueRef(ref)
	if !okNum {
		return fail(exitUsage, "이슈 번호 인식 실패 · '%s'", ref)
	}
	issueRepo := parseIssueRepo(ref)
	tag := sanitizeTag(o.tag)
	dir, isTree, why := treeFor(num, tag, issueRepo)
	branch := ""
	switch {
	case isTree:
		branch = trackerGet(dir, "BRANCH")
		num = trackerGet(dir, "ISSUE_NUM")
	case why != "":
		msg := fmt.Sprintf("폴더 충돌 · %s (%s)", tilde(dir), why)
		if strings.HasPrefix(why, otherIssue) {
			msg += fmt.Sprintf("\n같은 이슈면 issue-tree issue %s <링크> · 다른 이슈면 --tag 변경", base(dir))
		}
		return &exitError{exitFail, msg}
	default:
		branch = "issue/" + issueSuffix(num, tag)
		if len(o.repos) == 0 {
			return fail(exitUsage, "새 tree 는 --repo 필요 · 후보: %s", repoBaseNames())
		}
	}
	var picked []string
	for _, name := range o.repos {
		repo, err := repoArg(name)
		if err != nil {
			return err
		}
		picked = append(picked, repo)
	}
	// worktree 폴더 이름이 <레포 폴더 이름>_<tree> 라서, 폴더 이름이 같은 다른 레포는 한 tree 에 둘 수 없다.
	byName := map[string]string{}
	for _, r := range repoRows(dir) {
		byName[base(r.Repo)] = r.Repo
	}
	for _, p := range picked {
		if other, ok := byName[base(p)]; ok && other != p {
			return fail(exitUsage, "레포 폴더 이름 겹침 · %s (%s · %s)", base(p), tilde(other), tilde(p))
		}
		byName[base(p)] = p
	}

	if o.here != "" {
		if _, err := hereCheck(dir, o.here); err != nil {
			return &exitError{exitFail, err.Error()}
		}
	} else if o.pane != "" && paneID(o.pane) == "" {
		return fail(exitFail, "패널 없음 · %s", o.pane)
	}
	if o.session != "" {
		// 만들 worktree 까지 넣어 tree 를 만들기 전에 확인한다.
		rows := repoRows(dir)
		for _, p := range picked {
			rows = append(rows, repoRow{p, filepath.Join(dir, base(p)+"_"+base(dir))})
		}
		if _, err := sessionArg(o.session, dir, rows); err != nil {
			return &exitError{exitUsage, err.Error()}
		}
	}
	if len(picked) > 0 {
		printSetupHeader(branch, dir)
		// 레포 일부가 실패하거나 Ctrl-C 로 멈춰도 붙은 레포가 하나라도 있으면 이어서 연다.
		res := setupTree(dir, num, issueRepo, branch, "", picked, printSetupEvent)
		if res.ok+res.existed == 0 {
			return &exitError{code: exitFail}
		}
		fmt.Println()
	}
	if o.session != "" {
		path, err := sessionArg(o.session, dir, repoRows(dir))
		if err == nil {
			err = setSessionCwd(dir, path)
		}
		if err != nil {
			return &exitError{exitFail, err.Error()}
		}
	}
	fmt.Printf("tree       %s\n", tilde(dir))
	if r := trackerGet(dir, "ISSUE_REPO"); r != "" {
		fmt.Printf("issue      %s#%s\n", r, num)
	}
	fmt.Printf("session    %s\n", tilde(rightCwdFor(dir)))
	switch {
	case o.here != "":
		ws, p, err := attachHere(dir, o.here)
		if err != nil {
			return &exitError{exitFail, err.Error()}
		}
		printWorkspace(ws, p)
	case !o.noOpen:
		ws, p, err := openTree(dir, o.pane)
		if err != nil {
			return &exitError{exitFail, err.Error()}
		}
		printWorkspace(ws, p)
	}
	return nil
}

func cmdCreator() int {
	if !requireEnv() {
		pause("")
		return 0
	}
	wizardNew()
	return 0
}

// repoArg 는 --repo 값을 레포 main 체크아웃 경로로 바꾼다. $WORKSPACE 후보의 이름이나 경로를 먼저 찾고,
// 경로(/ · ~ · . 로 시작하거나 / 가 든 값)면 $WORKSPACE 밖의 레포도 받는다. 경로는 .git 이 폴더인
// 레포 최상위여야 한다. linked worktree 와 submodule 은 .git 이 파일이라 받지 않는다.
func repoArg(name string) (string, error) {
	name = strings.TrimSuffix(name, "/")
	for _, repo := range allRepos() {
		if name == base(repo) || name == strings.TrimPrefix(repo, workspaceDir+"/") || name == repo {
			return repo, nil
		}
	}
	if !strings.HasPrefix(name, "~") && !strings.HasPrefix(name, ".") && !strings.Contains(name, "/") {
		return "", fail(exitUsage, "레포 없음 · %s\n후보 · %s (밖의 레포는 경로로)", name, repoBaseNames())
	}
	path, err := filepath.Abs(expandValue(name))
	if err != nil {
		return "", fail(exitUsage, "레포 경로 인식 실패 · %s", name)
	}
	switch {
	case isDir(filepath.Join(path, ".git")):
		return path, nil
	case isFile(filepath.Join(path, ".git")):
		return "", fail(exitUsage, "main 체크아웃 아님 · %s", tilde(path))
	}
	return "", fail(exitUsage, "레포 아님 · %s", tilde(path))
}

// addRow 는 같은 worktree 가 없을 때만 더한다.
func addRow(rows []repoRow, r repoRow) []repoRow {
	for _, x := range rows {
		if x.Worktree == r.Worktree {
			return rows
		}
	}
	return append(rows, r)
}
