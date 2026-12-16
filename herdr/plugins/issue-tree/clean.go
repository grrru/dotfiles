package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/spf13/cobra"
)

type cleanRow struct {
	repo, wt                    string
	exists                      bool
	dirty, lostKeep, lostDelete int
	onMain                      bool
	ignored                     int
}

type cleanExtra struct {
	sub, repo   string
	dirty, lost int
}

// bgSession 은 `claude agents --json` 의 백그라운드 세션 한 줄이다.
type bgSession struct {
	ID    string `json:"id"`
	Kind  string `json:"kind"`
	Cwd   string `json:"cwd"`
	Name  string `json:"name"`
	State string `json:"state"`
}

// bgSessions 는 dir 안에서 시작해 아직 떠 있는 Claude 백그라운드 세션이다. claude 가 없거나 목록을
// 못 읽으면 빈 목록이다. 세션 cwd 는 심볼릭 링크를 푼 경로라서 dir 도 풀어서 비교한다.
func bgSessions(dir string) []bgSession {
	out, _, code := run("", nil, claudeBin, "agents", "--json")
	if code != 0 {
		return nil
	}
	var all []bgSession
	if json.Unmarshal([]byte(out), &all) != nil {
		return nil
	}
	real, err := filepath.EvalSymlinks(dir)
	if err != nil {
		real = dir
	}
	var found []bgSession
	for _, s := range all {
		if s.Kind == "background" && s.ID != "" && (under(s.Cwd, dir) || under(s.Cwd, real)) {
			found = append(found, s)
		}
	}
	return found
}

func (s bgSession) label() string {
	if s.Name != "" {
		return s.Name
	}
	return s.ID
}

type cleanPlan struct {
	dir, branch                 string
	rows                        []cleanRow
	extras                      []cleanExtra
	files, links, agents        []string
	sessions                    []bgSession
	repos                       []string
	dirty, lostKeep, lostDelete int

	// 워크스페이스. herdr 쪽(herdr clean, 목록 ^X)만 scanWorkspace 로 찾아 wsScanned 가 true 다.
	// wsHow 는 찾은 방법(tag | cwd), outPane·outCwd 는 닫지 않게 한 이슈 폴더 밖 패널,
	// callerIn 은 $HERDR_PANE_ID 패널이 그 워크스페이스에 있는지다.
	wsScanned          bool
	ws, wsLabel, wsHow string
	wsClose            bool
	outPane, outCwd    string
	callerIn           bool
}

// cleanScan 은 정리 계획을 만든다. 정리해도 되는 tree 가 아니면 오류 문구를 돌려준다.
// 잃는 커밋은 지울 브랜치에서만 닿고 다른 브랜치·태그·원격 ref 로는 닿지 않는 커밋이다.
func cleanScan(dir string) (*cleanPlan, string) {
	cs := &cleanPlan{dir: dir}
	parent, err1 := filepath.EvalSymlinks(filepath.Dir(dir))
	wt, err2 := filepath.EvalSymlinks(worktreeDir)
	if !hasTracker(dir) || err1 != nil || err2 != nil || parent != wt {
		return nil, fmt.Sprintf("정리 불가 · $WORKTREE 아래 tree 아님 (%s)", tilde(dir))
	}
	cs.branch = trackerGet(dir, "BRANCH")
	if cs.branch == "" {
		return nil, "정리 불가 · tracker 에 BRANCH 없음"
	}

	tracked := map[string]bool{}
	seen := map[string]bool{}
	for _, r := range repoRows(dir) {
		if !strings.HasPrefix(r.Worktree, dir+"/") {
			return nil, fmt.Sprintf("정리 불가 · 이슈 폴더 밖 worktree (%s)", tilde(r.Worktree))
		}
		tracked[base(r.Worktree)] = true
		row := cleanRow{repo: r.Repo, wt: r.Worktree}
		if isDir(r.Worktree) {
			row.exists = true
			row.dirty = dirtyCount(r.Worktree)
			out, _ := git(r.Worktree, "--no-optional-locks", "status", "--porcelain", "--ignored")
			for _, line := range lines(out) {
				if strings.HasPrefix(line, "!!") {
					row.ignored++
				}
			}
		}
		if isDir(r.Repo) {
			row.lostKeep = lostCommits(r.Repo, "refs/heads/"+cs.branch)
			row.lostDelete = lostCommits(r.Repo, "refs/heads/"+cs.branch, "refs/remotes/origin/"+cs.branch)
			row.onMain = currentBranch(r.Repo) == cs.branch
		}
		cs.rows = append(cs.rows, row)
		cs.dirty += row.dirty
		if !row.onMain {
			cs.lostKeep += row.lostKeep
			cs.lostDelete += row.lostDelete
		}
		if !seen[r.Repo] {
			seen[r.Repo] = true
			cs.repos = append(cs.repos, r.Repo)
		}
	}

	// tracker 밖의 항목: linked checkout(.git 파일), 링크, 그 밖의 파일과 폴더
	for _, name := range otherEntries(dir, tracked) {
		sub := filepath.Join(dir, strings.TrimSuffix(name, "/"))
		fi, err := os.Lstat(sub)
		if err != nil {
			continue
		}
		if fi.Mode()&os.ModeSymlink != 0 {
			cs.links = append(cs.links, base(sub))
			continue
		}
		if fi.IsDir() && isFile(filepath.Join(sub, ".git")) {
			if common, code := git(sub, "rev-parse", "--path-format=absolute", "--git-common-dir"); code == 0 {
				lost, _ := git(sub, "rev-list", "--count", "HEAD", "--not", "--branches", "--tags", "--remotes")
				cs.extras = append(cs.extras, cleanExtra{sub, strings.TrimSuffix(common, "/.git"), dirtyCount(sub), atoi(lost)})
				continue
			}
		}
		cs.files = append(cs.files, name)
	}

	cs.sessions = bgSessions(dir)
	return cs, ""
}

// scanWorkspace 는 tree 의 herdr 워크스페이스와 닫을지를 계획에 더한다. 토큰이 붙은 워크스페이스는 그 tree
// 의 것이라 닫는다. 경로로 추정한 워크스페이스는 패널이 모두 이슈 폴더나 tracker 레포 main 체크아웃 안에
// 있을 때만 닫는다.
func (cs *cleanPlan) scanWorkspace() {
	cs.wsScanned = true
	dir := cs.dir
	if ws, how, ok := workspaceFor(dir); ok {
		cs.ws, cs.wsLabel, cs.wsHow, cs.wsClose = ws, workspaceLabel(ws), how, true
		for _, p := range wsState.panes {
			if p.WorkspaceID != ws {
				continue
			}
			if how == "cwd" {
				okPane := under(p.Cwd, dir)
				for _, rp := range cs.repos {
					if under(p.Cwd, rp) {
						okPane = true
					}
				}
				if !okPane && cs.wsClose {
					cs.wsClose, cs.outPane, cs.outCwd = false, p.PaneID, p.Cwd
				}
			}
			if p.Agent != "" {
				cs.agents = append(cs.agents, p.Agent)
			}
		}
		if self := os.Getenv("HERDR_PANE_ID"); self != "" {
			if real := paneID(self); real != "" && wsOf(real) == ws {
				cs.callerIn = true
			}
		}
	}
}

// wsDecision 은 워크스페이스를 닫는지와 그 까닭이다. keep 은 --keep-workspace 다.
func (cs *cleanPlan) wsDecision(keep bool) (bool, string) {
	switch {
	case cs.ws == "":
		return false, "워크스페이스 없음"
	case !cs.wsClose:
		return false, fmt.Sprintf("밖의 패널 %s (%s)", cs.outPane, tilde(cs.outCwd))
	case keep:
		return false, "--keep-workspace"
	case cs.wsHow == "tag":
		return true, "토큰"
	default:
		return true, "경로 기준 · 밖의 패널 없음"
	}
}

// warnings 는 되돌릴 수 없이 사라지는 것들이다. 비어 있으면 확인 입력 없이 지운다.
func (cs *cleanPlan) warnings(mode string) []string {
	extraDirty, extraLost := 0, 0
	for _, e := range cs.extras {
		extraDirty += e.dirty
		extraLost += e.lost
	}
	var warn []string
	if cs.dirty+extraDirty > 0 {
		warn = append(warn, fmt.Sprintf("커밋 안 한 변경 %d개", cs.dirty+extraDirty))
	}
	lost := cs.lostKeep
	if mode == "delete" {
		lost = cs.lostDelete
	}
	if lost+extraLost > 0 {
		warn = append(warn, fmt.Sprintf("다른 곳에 없는 커밋 %d개", lost+extraLost))
	}
	if len(cs.files) > 0 {
		head := cs.files
		if len(head) > 3 {
			head = head[:3]
		}
		more := ""
		if len(cs.files) > 3 {
			more = " …"
		}
		warn = append(warn, fmt.Sprintf("이슈 폴더 항목 %d개 (%s%s)", len(cs.files), strings.Join(head, " "), more))
	}
	return warn
}

// needsConfirm 은 y 입력이 필요한지다. 원격 브랜치 삭제는 되돌리기 어려워서 언제나 묻고, 원격 브랜치를
// 남기면 잃는 것이 있을 때만 묻는다.
func (cs *cleanPlan) needsConfirm(mode string) bool {
	return mode == "delete" || len(cs.warnings(mode)) > 0
}

// confirmLines 는 확인 화면의 "복구 불가" 목록과 원격 브랜치 줄이다.
func (cs *cleanPlan) confirmLines(mode string) []string {
	var out []string
	if warn := cs.warnings(mode); len(warn) > 0 {
		out = append(out, YELLOW+"⚠ 복구 불가"+RESET)
		for _, w := range warn {
			out = append(out, "  "+w)
		}
	}
	if mode == "delete" {
		out = append(out, "원격 브랜치 삭제 · origin/"+cs.branch)
	}
	return out
}

// printCleanPlan 은 정리 계획이다 (mode: keep | delete).
func printCleanPlan(w io.Writer, cs *cleanPlan, mode string, keepWS bool) {
	fmt.Fprintf(w, "%s삭제 대상%s  %s%s/%s\n", MUTED, RESET, BOLD, tilde(cs.dir), RESET)

	width := 0
	for _, r := range cs.rows {
		width = max(width, len(base(r.repo)))
	}
	for _, e := range cs.extras {
		width = max(width, len(base(e.sub)))
	}

	fmt.Fprintln(w)
	fmt.Fprintf(w, "%sworktree%s\n", MUTED, RESET)
	for _, r := range cs.rows {
		if !r.exists {
			fmt.Fprintf(w, "  %s %s  %sworktree 없음 · 기록만 삭제%s\n", SKIP, pad(base(r.repo), width), MUTED, RESET)
			continue
		}
		if r.dirty > 0 {
			fmt.Fprintf(w, "  %s %s  %s✎%d 커밋 안 한 변경%s", FAIL, pad(base(r.repo), width), YELLOW, r.dirty, RESET)
		} else {
			fmt.Fprintf(w, "  %s %s  %s%s%s", FAIL, pad(base(r.repo), width), MUTED, base(r.wt), RESET)
		}
		if r.ignored > 0 {
			fmt.Fprintf(w, "  %s· gitignore %d개 포함%s", MUTED, r.ignored, RESET)
		}
		fmt.Fprintln(w)
	}
	for _, e := range cs.extras {
		line := fmt.Sprintf("  %s %s  %stracker 밖 checkout · %s%s", FAIL, pad(base(e.sub), width), MUTED, base(e.repo), RESET)
		if e.dirty > 0 {
			line += fmt.Sprintf("  %s✎%d 커밋 안 한 변경%s", YELLOW, e.dirty, RESET)
		}
		if e.lost > 0 {
			line += fmt.Sprintf("  %s다른 곳에 없는 커밋 %d개%s", YELLOW, e.lost, RESET)
		}
		fmt.Fprintln(w, line)
	}

	fmt.Fprintln(w)
	fmt.Fprintf(w, "%s브랜치%s %s\n", MUTED, RESET, cs.branch)
	for _, r := range cs.rows {
		if r.onMain {
			fmt.Fprintf(w, "  %s %s  %s유지 · main 체크아웃 중%s\n", SKIP, pad(base(r.repo), width), YELLOW, RESET)
			continue
		}
		lost := r.lostKeep
		remote := " " + MUTED + "· 원격 유지" + RESET
		if mode == "delete" {
			lost, remote = r.lostDelete, " · 원격"
		}
		fmt.Fprintf(w, "  %s %s  로컬%s", FAIL, pad(base(r.repo), width), remote)
		if lost > 0 {
			fmt.Fprintf(w, "  %s다른 곳에 없는 커밋 %d개%s", YELLOW, lost, RESET)
		}
		fmt.Fprintln(w)
	}

	if len(cs.files)+len(cs.links) > 0 {
		fmt.Fprintln(w)
		fmt.Fprintf(w, "%s이슈 폴더 다른 항목%s\n", MUTED, RESET)
		if len(cs.files) > 0 {
			fmt.Fprintf(w, "  %s %s%s%s\n", FAIL, YELLOW, strings.Join(cs.files, " · "), RESET)
		}
		if len(cs.links) > 0 {
			fmt.Fprintf(w, "  %s %s링크 %s%s\n", FAIL, MUTED, strings.Join(cs.links, " · "), RESET)
		}
	}

	if cs.wsScanned {
		printCleanWorkspace(w, cs, keepWS)
	}

	if len(cs.sessions) > 0 {
		fmt.Fprintln(w)
		fmt.Fprintf(w, "%sClaude 백그라운드 세션%s\n", MUTED, RESET)
		for _, s := range cs.sessions {
			busy := ""
			if s.State == "working" {
				busy = fmt.Sprintf("  %s작업 중%s", YELLOW, RESET)
			}
			fmt.Fprintf(w, "  %s %s 제거 %s· %s%s%s\n", FAIL, s.label(), MUTED, s.ID, RESET, busy)
		}
	}
}

// printCleanWorkspace 는 정리 계획의 워크스페이스 부분이다.
func printCleanWorkspace(w io.Writer, cs *cleanPlan, keepWS bool) {
	fmt.Fprintln(w)
	fmt.Fprintf(w, "%s워크스페이스%s\n", MUTED, RESET)
	label := cs.wsLabel
	if label == "" {
		label = cs.ws
	}
	closeWS, reason := cs.wsDecision(keepWS)
	switch {
	case cs.ws == "":
		fmt.Fprintf(w, "  %s %s워크스페이스 없음%s\n", SKIP, MUTED, RESET)
	case closeWS:
		fmt.Fprintf(w, "  %s %s 닫기  %s%s%s\n", FAIL, label, MUTED, reason, RESET)
		if len(cs.agents) > 0 {
			fmt.Fprintf(w, "    %s%s 종료%s\n", YELLOW, strings.Join(cs.agents, " "), RESET)
		}
		if cs.callerIn {
			fmt.Fprintf(w, "    %s호출한 패널도 닫힘%s\n", YELLOW, RESET)
		}
	default:
		fmt.Fprintf(w, "  %s %s 유지  %s%s%s\n", SKIP, label, MUTED, reason, RESET)
	}
}

// cleanFlow 는 목록의 ^X 다. 확인을 받고 정리한다. 정리했으면 true.
func cleanFlow(dir string) bool {
	cs, errText := cleanScan(dir)
	if cs == nil {
		clearScreen()
		fmt.Printf("%s %s\n", FAIL, errText)
		pause("↵ 돌아가기")
		return false
	}
	cs.scanWorkspace()
	name := base(dir)
	qd := shellQuote(dir)
	planCmd := "ISSUE_TREE_COLOR=1 " + selfCmd + " herdr clean " + qd + " --dry-run --remote"
	out, rc := fz("delete\t정리 · 원격 브랜치 삭제\nkeep\t정리 · 원격 브랜치 유지\ncancel\t취소\n", nil,
		"--delimiter=\t", "--with-nth=2", "--no-sort", "--disabled",
		"--input-label= 정리 · "+name+" ", "--input-label-pos=2",
		"--header=↑↓ 선택 · ↵ 실행 · esc 취소",
		"--preview=if [ {1} = cancel ]; then printf '변경 없음\\n\\n'; m=keep; else m={1}; fi; "+planCmd+" \"$m\"",
		"--preview-window=right,62%,wrap", "--preview-label= 정리 내용 ", "--preview-label-pos=2")
	if rc > 1 && rc != 130 {
		fzfFailed(rc)
		return false
	}
	mode := strings.SplitN(out, "\t", 2)[0]
	if rc != 0 || (mode != "keep" && mode != "delete") {
		return false
	}

	if cs.needsConfirm(mode) {
		header := strings.Join(cs.confirmLines(mode), "\n")
		out, rc := fz("", nil, "--disabled", "--print-query",
			"--input-label= y ↵ 삭제 · "+name+" ", "--input-label-pos=2",
			"--header="+header,
			"--preview="+planCmd+" "+mode,
			"--preview-window=right,62%,wrap", "--preview-label= 정리 내용 ", "--preview-label-pos=2")
		if rc > 1 && rc != 130 {
			fzfFailed(rc)
			return false
		}
		if rc == 130 {
			return false
		}
		if q := strings.TrimSpace(strings.SplitN(out, "\n", 2)[0]); q != "y" && q != "Y" {
			clearScreen()
			fmt.Printf("%s 취소함\n", SKIP)
			pause("↵ 돌아가기")
			return false
		}
	}
	doClean(cs, mode)
	return true
}

// doClean 은 popup 의 정리다. 실패가 있으면 입력을 기다린 뒤 워크스페이스를 닫는다. popup 을 연 워크스페이스를
// 닫으면 popup 도 같이 끝나서, 워크스페이스는 다른 정리를 마친 뒤 맨 끝에 닫는다.
func doClean(cs *cleanPlan, mode string) {
	clearScreen()
	fmt.Printf("%s정리%s  %s%s/%s\n", BOLD, RESET, MUTED, tilde(cs.dir), RESET)
	fmt.Println()
	failed := runClean(os.Stdout, cs, mode)
	closeWS, _ := cs.wsDecision(false)
	if failed > 0 {
		next := "목록으로"
		if closeWS {
			next = "워크스페이스 닫고 목록으로"
		}
		pause(fmt.Sprintf("실패 %d개 · ↵ %s", failed, next))
	}
	saveTags()
	if closeWS {
		if err := closeWorkspace(cs); err != nil {
			fmt.Printf("  %s %s\n", FAIL, err)
			pause("↵ 목록으로")
		}
	}
}

func closeWorkspace(cs *cleanPlan) error {
	if _, stderr, code := run("", nil, herdrBin, "workspace", "close", cs.ws); code != 0 {
		label := cs.wsLabel
		if label == "" {
			label = cs.ws
		}
		return fmt.Errorf("워크스페이스 %s  %s%s%s", label, RED, errMsg(stderr), RESET)
	}
	return nil
}

// runClean 은 계획대로 지우고 결과를 줄마다 쓴다. 워크스페이스는 닫지 않는다. 실패 수를 돌려준다.
// worktree 를 지우다 실패하면 이슈 폴더는 남긴다. 백그라운드 세션은 폴더를 지우기 전에 끄고 목록에서 지운다.
func runClean(w io.Writer, cs *cleanPlan, mode string) int {
	failed := 0

	// claude stop 은 세션을 목록에 남기므로 claude rm 으로 끄고 목록에서도 지운다. rm 은 세션이 만든
	// worktree 를 지우기 위험하면 거절하는데, 그때는 stop 으로 끄기만 한다.
	for _, s := range cs.sessions {
		out, stderr, code := run("", nil, claudeBin, "rm", s.ID)
		if code == 0 {
			fmt.Fprintf(w, "  %s %s  Claude 세션 제거\n", OK, s.label())
			continue
		}
		why := errMsg(stderr)
		if why == "" {
			why = errMsg(out)
		}
		if _, stderr, code := run("", nil, claudeBin, "stop", s.ID); code == 0 {
			fmt.Fprintf(w, "  %s %s  Claude 세션 종료만  %s%s%s\n", SKIP, s.label(), YELLOW, why, RESET)
		} else {
			fmt.Fprintf(w, "  %s %s  Claude 세션  %s%s%s\n", FAIL, s.label(), RED, errMsg(stderr), RESET)
		}
		failed++
	}
	sessionFailed := failed

	for _, r := range cs.rows {
		if !isDir(r.repo) {
			fmt.Fprintf(w, "  %s %s  %s레포 없음 · 건너뜀%s\n", SKIP, base(r.repo), MUTED, RESET)
			continue
		}
		listed, _ := git(r.repo, "worktree", "list", "--porcelain")
		registered := false
		for _, line := range lines(listed) {
			if line == "worktree "+r.wt {
				registered = true
			}
		}
		if exists(r.wt) || registered {
			if _, stderr, code := gitErr(r.repo, "worktree", "remove", "--force", r.wt); code == 0 {
				fmt.Fprintf(w, "  %s %s  worktree 제거\n", OK, base(r.repo))
			} else {
				fmt.Fprintf(w, "  %s %s  worktree  %s%s%s\n", FAIL, base(r.repo), RED, errMsg(stderr), RESET)
				failed++
			}
		}
	}
	for _, e := range cs.extras {
		if _, stderr, code := gitErr(e.repo, "worktree", "remove", "--force", e.sub); code == 0 {
			fmt.Fprintf(w, "  %s %s  worktree 제거 %s(%s)%s\n", OK, base(e.sub), MUTED, base(e.repo), RESET)
		} else {
			fmt.Fprintf(w, "  %s %s  %s%s%s\n", FAIL, base(e.sub), RED, errMsg(stderr), RESET)
			failed++
		}
	}

	if failed == sessionFailed {
		os.RemoveAll(cs.dir)
		fmt.Fprintf(w, "  %s 이슈 폴더 삭제\n", OK)
	} else {
		fmt.Fprintf(w, "  %s %s이슈 폴더 유지 · worktree 제거 실패%s\n", SKIP, YELLOW, RESET)
	}

	for _, rp := range cs.repos {
		if isDir(rp) {
			git(rp, "worktree", "prune")
		}
	}
	for _, e := range cs.extras {
		git(e.repo, "worktree", "prune")
	}

	for _, r := range cs.rows {
		if !isDir(r.repo) {
			continue
		}
		if r.onMain {
			fmt.Fprintf(w, "  %s %s  브랜치 유지 %s· main 체크아웃 중%s\n", SKIP, base(r.repo), MUTED, RESET)
		} else if showRef(r.repo, "refs/heads/"+cs.branch) {
			if _, stderr, code := gitErr(r.repo, "branch", "-D", cs.branch); code == 0 {
				fmt.Fprintf(w, "  %s %s  로컬 브랜치 삭제\n", OK, base(r.repo))
			} else {
				fmt.Fprintf(w, "  %s %s  로컬 브랜치  %s%s%s\n", FAIL, base(r.repo), RED, errMsg(stderr), RESET)
				failed++
			}
		}
		if mode == "delete" {
			_, stderr, code := gitNet(r.repo, "ls-remote", "--exit-code", "--heads", "origin", cs.branch)
			switch {
			case code == 2:
				fmt.Fprintf(w, "  %s %s  %s원격 브랜치 없음%s\n", SKIP, base(r.repo), MUTED, RESET)
			case code != 0:
				fmt.Fprintf(w, "  %s %s  원격 확인 실패  %s%s%s\n", FAIL, base(r.repo), RED, errMsg(stderr), RESET)
				failed++
			default:
				if _, stderr, code := gitNet(r.repo, "push", "--quiet", "origin", "--delete", cs.branch); code == 0 {
					fmt.Fprintf(w, "  %s %s  원격 브랜치 삭제\n", OK, base(r.repo))
				} else {
					fmt.Fprintf(w, "  %s %s  원격 브랜치  %s%s%s\n", FAIL, base(r.repo), RED, errMsg(stderr), RESET)
					failed++
				}
			}
		}
	}
	return failed
}

// cleanOpts 의 herdr 는 `issue-tree herdr clean` 이다. 그때만 워크스페이스를 찾고, 정리한 뒤 닫는다.
type cleanOpts struct {
	tag, remote                        string
	dryRun, yes, keepWS, asJSON, herdr bool
}

const cleanLong = `Remove each repository's worktree and local branch, keeping the branch when the main
checkout is on it; --remote delete also deletes the remote branch. Claude background
sessions started inside the issue folder are stopped and removed from claude agents, then
the issue folder is deleted. If any worktree cannot be removed, the issue folder stays.
%s
Deleting the remote branch always asks for y. Keeping it asks only when cleanup would lose
uncommitted changes, commits found nowhere else, or other files in the issue folder.
Without a terminal, --yes answers; without --yes it exits with 3 and removes nothing.`

const cleanHerdrNote = `
The workspace closes last, after every result is printed. A tagged workspace always
closes; a workspace found by pane folders closes only when every pane is in the issue
folder or a main checkout of its repositories. If the calling pane is in that workspace,
closing it ends the caller too.
`

const cleanCoreNote = `
Nothing that shows the tree closes: issue-tree herdr clean also closes its herdr
workspace, and Rex's Clean Issue Tree also closes its Rex session.
`

// cleanCmd 는 clean 이다. herdr 면 `issue-tree herdr clean` 으로, 정리한 뒤 워크스페이스를 닫는다.
func cleanCmd(herdr bool) *cobra.Command {
	o := cleanOpts{herdr: herdr}
	prefix := "issue-tree"
	cmd := &cobra.Command{
		Use:               "clean <tree> --remote delete|keep",
		Short:             "Remove a tree's worktrees, branches, folder, and sessions",
		Long:              fmt.Sprintf(cleanLong, cleanCoreNote),
		Args:              cobra.ExactArgs(1),
		ValidArgsFunction: completeTree,
		RunE: func(_ *cobra.Command, args []string) error {
			return runCleanCLI(args[0], o)
		},
	}
	if herdr {
		prefix = "issue-tree herdr"
		cmd.Short = "Remove a tree's worktrees, branches, folder, and sessions, then close its workspace"
		cmd.Long = fmt.Sprintf(cleanLong, cleanHerdrNote)
	}
	cmd.Example = fmt.Sprintf(`  %[1]s clean 42-auth --dry-run
  %[1]s clean 42-auth --remote keep
  %[1]s clean 42 --tag auth --remote delete --yes`, prefix)
	addTreeFlags(cmd, &o.tag)
	f := cmd.Flags()
	f.StringVar(&o.remote, "remote", "", "remote branch: delete | keep (keep by default with --dry-run)")
	f.BoolVar(&o.dryRun, "dry-run", false, "print the plan without removing anything")
	f.BoolVar(&o.yes, "yes", false, "answer y to the confirmation")
	if herdr {
		f.BoolVar(&o.keepWS, "keep-workspace", false, "leave the workspace open")
	}
	f.BoolVar(&o.asJSON, "json", false, "print the plan as JSON (with --dry-run)")
	cmd.RegisterFlagCompletionFunc("remote", completeRemote)
	return cmd
}

func runCleanCLI(input string, o cleanOpts) error {
	if err := needEnv(); err != nil {
		return err
	}
	mode := o.remote
	switch {
	case mode == "" && o.dryRun:
		mode = "keep"
	case mode == "":
		return fail(exitUsage, "--remote delete 또는 --remote keep 필요")
	case mode != "delete" && mode != "keep":
		return fail(exitUsage, "--remote 는 delete 나 keep · '%s'", mode)
	}
	if o.asJSON && !o.dryRun {
		return fail(exitUsage, "--json 은 --dry-run 과만 씀")
	}
	dir, err := treeArg(input, o.tag)
	if err != nil {
		return err
	}
	cs, errText := cleanScan(dir)
	if cs == nil {
		return &exitError{exitFail, errText}
	}
	if o.herdr {
		cs.scanWorkspace()
	}
	if o.dryRun {
		if o.asJSON {
			return writeJSON(cs.toJSON(mode, o.keepWS))
		}
		printCleanPlan(os.Stdout, cs, mode, o.keepWS)
		return nil
	}

	if cs.needsConfirm(mode) && !o.yes {
		if !isTTY(os.Stdin) {
			printCleanPlan(os.Stderr, cs, mode, o.keepWS)
			fmt.Fprintln(os.Stderr)
			fmt.Fprintln(os.Stderr, strings.Join(cs.confirmLines(mode), "\n"))
			return fail(exitConfirm, "확인 필요 · --yes 로 진행")
		}
		printCleanPlan(os.Stdout, cs, mode, o.keepWS)
		fmt.Println()
		fmt.Println(strings.Join(cs.confirmLines(mode), "\n"))
		fmt.Print("삭제할까요? [y/N] ")
		answer, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		if a := strings.TrimSpace(answer); a != "y" && a != "Y" {
			return fail(exitConfirm, "취소함")
		}
		fmt.Println()
	}

	fmt.Printf("%s정리%s  %s%s/%s\n", BOLD, RESET, MUTED, tilde(cs.dir), RESET)
	failed := runClean(os.Stdout, cs, mode)
	if o.herdr {
		failed += finishHerdrClean(cs, o.keepWS, failed)
	}
	if failed > 0 {
		return fail(exitFail, "실패 %d개", failed)
	}
	return nil
}

// finishHerdrClean 은 herdr clean 의 끝이다. 태그를 정리하고 워크스페이스를 닫거나 남긴다. 늘어난 실패 수를
// 돌려준다. failed 는 지금까지의 실패 수다.
func finishHerdrClean(cs *cleanPlan, keepWS bool, failed int) int {
	more := 0
	saveTags()
	closeWS, reason := cs.wsDecision(keepWS)
	label := cs.wsLabel
	if label == "" {
		label = cs.ws
	}
	switch {
	case closeWS:
		// 호출한 패널이 그 워크스페이스에 있으면 닫는 순간 이 프로세스도 끝나므로 결과를 먼저 다 쓴다.
		fmt.Printf("  %s 워크스페이스 %s 닫기  %s%s%s\n", OK, label, MUTED, reason, RESET)
		if failed > 0 && cs.callerIn {
			fmt.Fprintf(os.Stderr, "실패 %d개\n", failed)
		}
		os.Stdout.Sync()
		if err := closeWorkspace(cs); err != nil {
			fmt.Printf("  %s %s\n", FAIL, err)
			more++
		}
	case cs.ws != "":
		fmt.Printf("  %s 워크스페이스 %s 유지  %s%s%s\n", SKIP, label, MUTED, reason, RESET)
	}
	return more
}

type cleanJSON struct {
	Tree      string              `json:"tree"`
	Branch    string              `json:"branch"`
	Mode      string              `json:"mode"`
	Confirm   bool                `json:"confirm"`
	Warnings  []string            `json:"warnings"`
	Worktrees []cleanWorktreeJS   `json:"worktrees"`
	Extras    []cleanExtraJS      `json:"extras"`
	Branches  []cleanBranchJS     `json:"branches"`
	Files     []string            `json:"files"`
	Links     []string            `json:"links"`
	Sessions  []bgSession         `json:"sessions"`
	Workspace *cleanWorkspaceJSON `json:"workspace,omitempty"`
}

type cleanWorktreeJS struct {
	Repo     string `json:"repo"`
	Worktree string `json:"worktree"`
	Exists   bool   `json:"exists"`
	Dirty    int    `json:"dirty"`
	Ignored  int    `json:"ignored"`
}

type cleanExtraJS struct {
	Path  string `json:"path"`
	Repo  string `json:"repo"`
	Dirty int    `json:"dirty"`
	Lost  int    `json:"lost"`
}

// cleanBranchJS 의 delete 는 로컬 브랜치를 지우는지다. main 체크아웃이 그 브랜치면 false 다.
type cleanBranchJS struct {
	Repo   string `json:"repo"`
	Delete bool   `json:"delete"`
	Lost   int    `json:"lost"`
}

type cleanWorkspaceJSON struct {
	ID             string   `json:"id"`
	Label          string   `json:"label"`
	How            string   `json:"how"`
	Close          bool     `json:"close"`
	Reason         string   `json:"reason"`
	Agents         []string `json:"agents"`
	IncludesCaller bool     `json:"includes_caller"`
}

func (cs *cleanPlan) toJSON(mode string, keepWS bool) cleanJSON {
	out := cleanJSON{
		Tree: cs.dir, Branch: cs.branch, Mode: mode, Confirm: cs.needsConfirm(mode), Warnings: cs.warnings(mode),
		Worktrees: []cleanWorktreeJS{}, Extras: []cleanExtraJS{}, Branches: []cleanBranchJS{},
		Files: cs.files, Links: cs.links, Sessions: cs.sessions,
	}
	for _, r := range cs.rows {
		out.Worktrees = append(out.Worktrees, cleanWorktreeJS{r.repo, r.wt, r.exists, r.dirty, r.ignored})
		lost := r.lostKeep
		if mode == "delete" {
			lost = r.lostDelete
		}
		if r.onMain {
			lost = 0
		}
		out.Branches = append(out.Branches, cleanBranchJS{r.repo, !r.onMain, lost})
	}
	for _, e := range cs.extras {
		out.Extras = append(out.Extras, cleanExtraJS{e.sub, e.repo, e.dirty, e.lost})
	}
	for _, p := range []*[]string{&out.Warnings, &out.Files, &out.Links} {
		if *p == nil {
			*p = []string{}
		}
	}
	if out.Sessions == nil {
		out.Sessions = []bgSession{}
	}
	if cs.ws != "" {
		closeWS, reason := cs.wsDecision(keepWS)
		agents := cs.agents
		if agents == nil {
			agents = []string{}
		}
		out.Workspace = &cleanWorkspaceJSON{cs.ws, cs.wsLabel, cs.wsHow, closeWS, reason, agents, cs.callerIn}
	}
	return out
}
