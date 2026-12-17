package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func runCLI(name string, args []string) int {
	return execute(append([]string{name}, args...))
}

// capture 는 f 가 stdout 에 쓴 것을 돌려준다.
func capture(t *testing.T, f func()) string {
	t.Helper()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stdout
	os.Stdout = w
	done := make(chan string)
	go func() {
		b, _ := io.ReadAll(r)
		done <- string(b)
	}()
	defer func() { os.Stdout = old }()
	f()
	w.Close()
	return <-done
}

// noTTYStdin 은 테스트 동안 stdin 을 터미널이 아닌 것으로 바꾼다.
func noTTYStdin(t *testing.T) {
	t.Helper()
	f, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stdin
	os.Stdin = f
	t.Cleanup(func() { os.Stdin = old; f.Close() })
}

func TestTreeArg(t *testing.T) {
	newRepo(t, "alpha-arg")
	for _, args := range [][]string{
		{"70", "--tag", "a", "--repo", "alpha-arg", "--no-open"},
		{"70", "--tag", "b", "--repo", "alpha-arg", "--no-open"},
		{"71", "--repo", "alpha-arg", "--no-open"},
	} {
		if rc := runCLI("setup", args); rc != 0 {
			t.Fatalf("setup %v = %d", args, rc)
		}
	}
	a, b, c := filepath.Join(worktreeDir, "70-a"), filepath.Join(worktreeDir, "70-b"), filepath.Join(worktreeDir, "71")
	for _, tc := range []struct{ in, tag, want string }{
		{a, "", a}, {"70-a", "", a}, {"70", "b", b}, {"#70", "a", a}, {"71", "", c}, {"#71", "", c},
	} {
		if got, err := treeArg(tc.in, tc.tag); err != nil || got != tc.want {
			t.Errorf("treeArg(%q, %q) = %q, %v", tc.in, tc.tag, got, err)
		}
	}
	for _, tc := range [][2]string{{"70", ""}, {"70", "zz"}, {"nope", ""}, {"99", ""}, {filepath.Join(testRoot, "ws"), ""}} {
		_, err := treeArg(tc[0], tc[1])
		var e *exitError
		if !errors.As(err, &e) || e.code != exitUsage {
			t.Errorf("treeArg(%q, %q) 는 exit 2 여야 함: %v", tc[0], tc[1], err)
		}
	}
}

func TestCLIUsageErrors(t *testing.T) {
	newRepo(t, "alpha-use")
	for _, args := range [][]string{
		{},
		{"nope"},
		{"setup"},
		{"setup", "72", "73", "--repo", "alpha-use", "--no-open"},
		{"setup", "72", "--bogus"},
		{"setup", "72", "--repo"},
		{"setup", "abc", "--repo", "alpha-use", "--no-open"},
		{"show"},
		{"clean", "72"},
	} {
		if rc := execute(args); rc != exitUsage {
			t.Errorf("%v = %d, want 2", args, rc)
		}
	}
	if exists(filepath.Join(worktreeDir, "72")) {
		t.Error("사용법 오류면 tree 를 만들지 않는다")
	}
	// 옵션을 위치 인자 앞에 두어도 된다.
	if rc := execute([]string{"setup", "--no-open", "--repo", "alpha-use", "72"}); rc != 0 || !hasTracker(filepath.Join(worktreeDir, "72")) {
		t.Errorf("옵션 먼저 = %d", rc)
	}
	// 이미 있는 레포만 다시 주면 새로 만든 것은 없지만 성공이다.
	if rc := execute([]string{"setup", "72", "--repo", "alpha-use", "--no-open"}); rc != 0 {
		t.Errorf("기존 레포 다시 = %d", rc)
	}
}

func TestIssueAndSessionCommands(t *testing.T) {
	alpha := newRepo(t, "alpha-cmd")
	if rc := runCLI("setup", []string{"74", "--repo", "alpha-cmd", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	dir := filepath.Join(worktreeDir, "74")
	if out := capture(t, func() { runCLI("issue", []string{"74"}) }); !strings.Contains(out, "저장소 없는 #74") {
		t.Errorf("issue 보기 = %q", out)
	}
	if rc := runCLI("issue", []string{"74", "https://example.com/o/r/issues/75"}); rc != exitUsage || trackerGet(dir, "ISSUE_REPO") != "" {
		t.Errorf("번호 다른 링크 = %d", rc)
	}
	if rc := runCLI("issue", []string{"74", "https://example.com/o/r/issues/74"}); rc != 0 || trackerGet(dir, "ISSUE_REPO") != "example.com/o/r" {
		t.Errorf("링크 = %d %q", rc, trackerGet(dir, "ISSUE_REPO"))
	}
	// 저장소가 생기면 번호만으로는 찾지 않으므로 폴더 이름으로 지정한다.
	if rc := runCLI("issue", []string{"74", "--clear", "x"}); rc != exitUsage {
		t.Errorf("--clear 와 값 = %d", rc)
	}
	if rc := runCLI("issue", []string{"74", "--clear"}); rc != 0 || trackerGet(dir, "ISSUE_REPO") != "" {
		t.Errorf("--clear = %d", rc)
	}

	wt := repoRows(dir)[0].Worktree
	if rc := runCLI("session", []string{"74", "worktree"}); rc != 0 || trackerGet(dir, "SESSION_CWD") != wt {
		t.Errorf("session worktree = %d %q", rc, trackerGet(dir, "SESSION_CWD"))
	}
	if rc := runCLI("session", []string{"74", "main:nope"}); rc != exitUsage || trackerGet(dir, "SESSION_CWD") != wt {
		t.Errorf("없는 레포 = %d", rc)
	}
	if out := capture(t, func() { runCLI("session", []string{"74"}) }); !strings.Contains(out, "worktree · "+base(wt)) {
		t.Errorf("session 보기 = %q", out)
	}
	if rc := runCLI("session", []string{"74", "--default"}); rc != 0 || trackerGet(dir, "SESSION_CWD") != "" || rightCwdFor(dir) != alpha {
		t.Errorf("--default = %d", rc)
	}
}

func TestListShowJSON(t *testing.T) {
	newRepo(t, "alpha-list")
	if rc := runCLI("setup", []string{"76", "--tag", "l", "--repo", "alpha-list", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	out := capture(t, func() { runCLI("list", []string{"--json"}) })
	if !strings.Contains(out, `"name": "76-l"`) || strings.Contains(out, `"workspace"`) ||
		!strings.Contains(out, `"right_cmd": "claude agents"`) || !strings.Contains(out, `"ratio": "0.65"`) {
		t.Errorf("list --json = %s", out)
	}
	out = capture(t, func() { runCLI("show", []string{"76-l", "--json"}) })
	if !strings.Contains(out, `"current_branch": "issue/76-l"`) || !strings.Contains(out, `"subject": "init"`) {
		t.Errorf("show --json = %s", out)
	}
	if out := capture(t, func() { runCLI("show", []string{"76-l"}) }); !strings.Contains(out, "#76") || strings.Contains(out, "\x1b[") {
		t.Errorf("show = %q", out)
	}
}

func TestCleanCLI(t *testing.T) {
	noTTYStdin(t)
	alpha := newRepo(t, "alpha-clean")
	if rc := runCLI("setup", []string{"77", "--repo", "alpha-clean", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	dir := filepath.Join(worktreeDir, "77")
	wt := repoRows(dir)[0].Worktree
	os.WriteFile(filepath.Join(wt, "dirty"), []byte("d"), 0o644)

	if out := capture(t, func() { runCLI("clean", []string{"77", "--dry-run"}) }); !strings.Contains(out, "삭제 대상") || !hasTracker(dir) {
		t.Errorf("--dry-run = %q", out)
	}
	if rc := runCLI("clean", []string{"77", "--remote", "keep", "--json"}); rc != exitUsage {
		t.Errorf("--json without --dry-run = %d", rc)
	}
	if rc := runCLI("clean", []string{"77", "--remote", "maybe"}); rc != exitUsage {
		t.Errorf("잘못된 --remote = %d", rc)
	}
	out := capture(t, func() { runCLI("clean", []string{"77", "--dry-run", "--json"}) })
	if !strings.Contains(out, `"confirm": true`) || !strings.Contains(out, "커밋 안 한 변경 1개") {
		t.Errorf("--dry-run --json = %s", out)
	}
	// 잃는 것이 있으면 터미널 없이 --yes 없이는 지우지 않는다.
	if rc := runCLI("clean", []string{"77", "--remote", "keep"}); rc != exitConfirm || !exists(wt) {
		t.Errorf("확인 없이 = %d", rc)
	}
	if rc := runCLI("clean", []string{"77", "--remote", "keep", "--yes"}); rc != 0 || exists(dir) || showRef(alpha, "refs/heads/issue/77") {
		t.Errorf("--yes = %d", rc)
	}

	// 잃는 것이 없으면 keep 은 확인 없이 지운다.
	if rc := runCLI("setup", []string{"78", "--repo", "alpha-clean", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	if rc := runCLI("clean", []string{"78", "--remote", "keep"}); rc != 0 || exists(filepath.Join(worktreeDir, "78")) {
		t.Errorf("keep 확인 없이 = %d", rc)
	}

	// 원격 브랜치 삭제는 언제나 확인을 받는다.
	if rc := runCLI("setup", []string{"79", "--repo", "alpha-clean", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	mustGit(t, repoRows(filepath.Join(worktreeDir, "79"))[0].Worktree, "push", "-q", "origin", "issue/79")
	if rc := runCLI("clean", []string{"79", "--remote", "delete"}); rc != exitConfirm {
		t.Errorf("delete 확인 없이 = %d", rc)
	}
	if rc := runCLI("clean", []string{"79", "--remote", "delete", "--yes"}); rc != 0 || showRef(alpha, "refs/remotes/origin/issue/79") {
		t.Errorf("delete --yes = %d", rc)
	}
	if out := mustGit(t, alpha, "ls-remote", "--heads", "origin", "issue/79"); out != "" {
		t.Errorf("원격 브랜치가 남음: %s", out)
	}

	// main 체크아웃이 그 브랜치면 브랜치를 남긴다.
	if rc := runCLI("setup", []string{"80", "--repo", "alpha-clean", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	mustGit(t, alpha, "worktree", "remove", repoRows(filepath.Join(worktreeDir, "80"))[0].Worktree)
	mustGit(t, alpha, "checkout", "-q", "issue/80")
	if rc := runCLI("clean", []string{"80", "--remote", "keep"}); rc != 0 || !showRef(alpha, "refs/heads/issue/80") {
		t.Errorf("main 체크아웃 브랜치 = %d", rc)
	}
	mustGit(t, alpha, "checkout", "-q", "main")

	// worktree 를 지우지 못하면 이슈 폴더를 남기고 exit 1 이다.
	if rc := runCLI("setup", []string{"84", "--repo", "alpha-clean", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	locked := repoRows(filepath.Join(worktreeDir, "84"))[0].Worktree
	mustGit(t, alpha, "worktree", "lock", locked)
	if rc := runCLI("clean", []string{"84", "--remote", "keep"}); rc != exitFail || !hasTracker(filepath.Join(worktreeDir, "84")) {
		t.Errorf("worktree 제거 실패 = %d", rc)
	}
	mustGit(t, alpha, "worktree", "unlock", locked)
}

func TestCompletion(t *testing.T) {
	newRepo(t, "alpha-comp")
	newRepo(t, "beta-comp")
	if rc := runCLI("setup", []string{"83", "--tag", "c", "--repo", "alpha-comp", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	complete := func(args ...string) string {
		root := newRootCmd()
		var out bytes.Buffer
		root.SetOut(&out)
		root.SetErr(io.Discard)
		root.SetArgs(append([]string{"__complete"}, args...))
		root.Execute()
		return out.String()
	}
	if out := complete(""); !strings.Contains(out, "list\t") || !strings.Contains(out, "clean\t") {
		t.Errorf("명령 후보 = %q", out)
	}
	if out := complete("show", ""); !strings.Contains(out, "83-c\t#83 c · alpha-comp") {
		t.Errorf("tree 후보 = %q", out)
	}
	if out := complete("setup", ""); !strings.Contains(out, "83-c\t") || !strings.Contains(out, "83\tc") {
		t.Errorf("setup 후보 = %q", out)
	}
	out := complete("setup", "83", "--tag", "c", "--repo", "")
	if !strings.Contains(out, "beta-comp\t") || strings.Contains(out, "alpha-comp") {
		t.Errorf("--repo 후보 = %q", out)
	}
	if out := complete("setup", "83", "--tag", ""); !strings.Contains(out, "c\t") {
		t.Errorf("--tag 후보 = %q", out)
	}
	if out := complete("clean", "83-c", "--remote", ""); !strings.Contains(out, "delete\t") || !strings.Contains(out, "keep\t") {
		t.Errorf("--remote 후보 = %q", out)
	}
	if out := complete("session", "83-c", ""); !strings.Contains(out, "main:alpha-comp\t") {
		t.Errorf("session 후보 = %q", out)
	}
}

func TestSetupRepoPath(t *testing.T) {
	// $WORKSPACE 밖의 레포는 경로로 준다.
	outside := func(dir, name string) string {
		origin := filepath.Join(testRoot, "origin-out", base(dir)+"-"+name+".git")
		repo := filepath.Join(dir, name)
		mustGit(t, testRoot, "init", "-q", "--bare", origin)
		mustGit(t, testRoot, "clone", "-q", origin, repo)
		os.WriteFile(filepath.Join(repo, "README"), []byte(name), 0o644)
		mustGit(t, repo, "add", ".")
		mustGit(t, repo, "commit", "-qm", "init")
		mustGit(t, repo, "push", "-q", "origin", "main")
		return repo
	}
	gamma := outside(filepath.Join(testRoot, "elsewhere"), "gamma")
	delta := outside(filepath.Join(testRoot, "home", "src"), "delta")
	newRepo(t, "gamma-in")

	if rc := runCLI("setup", []string{"85", "--repo", "gamma", "--no-open"}); rc != exitUsage {
		t.Errorf("이름만 준 바깥 레포 = %d", rc)
	}
	if rc := runCLI("setup", []string{"85", "--repo", gamma, "--repo", "~/src/delta/", "--repo", "gamma-in", "--no-open"}); rc != 0 {
		t.Fatalf("경로 = %d", rc)
	}
	dir := filepath.Join(worktreeDir, "85")
	var repos []string
	for _, r := range repoRows(dir) {
		repos = append(repos, r.Repo)
		if !isDir(r.Worktree) {
			t.Errorf("worktree 없음: %s", r.Worktree)
		}
	}
	if strings.Join(repos, " ") != gamma+" "+delta+" "+filepath.Join(workspaceDir, "gamma-in") {
		t.Errorf("tracker 레포 = %v", repos)
	}

	// 폴더 이름이 같은 다른 레포, 레포가 아닌 폴더, linked worktree 는 받지 않는다.
	other := outside(filepath.Join(testRoot, "elsewhere2"), "gamma")
	linked := filepath.Join(testRoot, "gamma-linked")
	mustGit(t, gamma, "worktree", "add", "-q", "--detach", linked)
	plain := filepath.Join(testRoot, "plain")
	os.MkdirAll(plain, 0o755)
	for _, p := range []string{other, linked, plain, filepath.Join(testRoot, "missing")} {
		if rc := runCLI("setup", []string{"85", "--repo", p, "--no-open"}); rc != exitUsage {
			t.Errorf("%s = %d", p, rc)
		}
	}
	if len(repoRows(dir)) != 3 {
		t.Errorf("거절한 레포가 tracker 에 들어감: %v", trackerLines(dir))
	}

	if rc := runCLI("clean", []string{"85", "--remote", "keep", "--yes"}); rc != 0 || exists(dir) || showRef(gamma, "refs/heads/issue/85") {
		t.Errorf("바깥 레포 정리 = %d", rc)
	}
}

func TestSetupExistingTree(t *testing.T) {
	for _, n := range []string{"a-ex", "b-ex", "c-ex"} {
		newRepo(t, n)
	}
	link := "https://example.com/o/r/issues/86"
	repos := func(dir string) int { return len(repoRows(dir)) }
	goal := filepath.Join(worktreeDir, "86-goal")
	if rc := runCLI("setup", []string{link, "--tag", "goal", "--repo", "a-ex", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	// 번호만 주면 저장소 있는 tree 와 다른 이슈라서, 태그 없는 새 tree 를 만들지 않고 그 tree 를 알려 준다.
	if rc := runCLI("setup", []string{"86", "--repo", "b-ex", "--no-open"}); rc != exitUsage || exists(filepath.Join(worktreeDir, "86")) {
		t.Errorf("번호만 = %d", rc)
	}
	// tree 폴더 이름이나, 그 이슈의 tree 가 하나뿐인 링크로 주면 그 tree 에 더한다.
	if rc := runCLI("setup", []string{"86-goal", "--repo", "b-ex", "--no-open"}); rc != 0 || repos(goal) != 2 {
		t.Errorf("폴더 이름 = %d, 레포 %d", rc, repos(goal))
	}
	if rc := runCLI("setup", []string{link, "--repo", "c-ex", "--no-open"}); rc != 0 || repos(goal) != 3 {
		t.Errorf("링크 = %d, 레포 %d", rc, repos(goal))
	}
	// 그 이슈의 tree 가 여럿이면 --tag 로 고르게 한다.
	if rc := runCLI("setup", []string{link, "--tag", "two", "--repo", "a-ex", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	if rc := runCLI("setup", []string{link, "--repo", "b-ex", "--no-open"}); rc != exitUsage || repos(filepath.Join(worktreeDir, "86-two")) != 1 {
		t.Errorf("tree 여럿 = %d", rc)
	}
	if rc := runCLI("setup", []string{"86-goal", "--tag", "goal", "--no-open"}); rc != exitUsage {
		t.Errorf("폴더 이름과 --tag = %d", rc)
	}

	// 번호로 만든 tree 는 번호만으로 찾고, --tag "" 를 주면 태그 없는 새 tree 를 만든다.
	if rc := runCLI("setup", []string{"87", "--tag", "x", "--repo", "a-ex", "--no-open"}); rc != 0 {
		t.Fatal(rc)
	}
	if rc := runCLI("setup", []string{"87", "--repo", "b-ex", "--no-open"}); rc != 0 || repos(filepath.Join(worktreeDir, "87-x")) != 2 || exists(filepath.Join(worktreeDir, "87")) {
		t.Errorf("번호 tree 에 더하기 = %d", rc)
	}
	if rc := runCLI("setup", []string{"87", "--tag", "", "--repo", "a-ex", "--no-open"}); rc != 0 || !hasTracker(filepath.Join(worktreeDir, "87")) {
		t.Errorf("--tag \"\" = %d", rc)
	}
}

// setup 은 --no-open 없이도 tree 만 만들고, clean 계획에는 tree 밖의 것이 없다.
func TestSetupOpensNothing(t *testing.T) {
	newRepo(t, "alpha-core")
	if rc := runCLI("setup", []string{"186", "--repo", "alpha-core"}); rc != 0 {
		t.Fatalf("setup = %d", rc)
	}
	if out := capture(t, func() { runCLI("clean", []string{"186", "--dry-run"}) }); strings.Contains(out, "워크스페이스") {
		t.Errorf("clean --dry-run 에 워크스페이스 = %s", out)
	}
	if rc := runCLI("setup", []string{"186", "--here", "w9:p1"}); rc != exitUsage {
		t.Errorf("setup --here = %d", rc)
	}
}

// 설정 파일은 $ISSUE_TREE_CONFIG, 없으면 ~/.config/issue-tree/config.sh 다.
func TestCommonConfigFile(t *testing.T) {
	cfg := filepath.Join(t.TempDir(), "config.sh")
	os.WriteFile(cfg, []byte("ISSUE_TREE_RATIO=0.5\nISSUE_TREE_RIGHT_CMD=''\n"), 0o644)
	os.Setenv("ISSUE_TREE_CONFIG", cfg)
	t.Cleanup(func() { os.Unsetenv("ISSUE_TREE_CONFIG"); loadConfig() })
	loadConfig()
	if ratio != "0.5" || rightCmd != "" || configFile != cfg {
		t.Errorf("ratio=%q rightCmd=%q configFile=%q", ratio, rightCmd, configFile)
	}
	os.Unsetenv("ISSUE_TREE_CONFIG")
	loadConfig()
	if want := filepath.Join(homeDir, ".config", "issue-tree", "config.sh"); configFile != want || ratio != "0.65" {
		t.Errorf("기본 configFile=%q ratio=%q", configFile, ratio)
	}
}
