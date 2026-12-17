package main

import (
	"fmt"
	"os"
	"strings"
)

// badges 는 목록의 레포 상태 "✎4 ↑2" 다. 둘 다 0 이면 "✓".
func badges(dirty, ahead int) string {
	var parts []string
	if dirty > 0 {
		parts = append(parts, fmt.Sprintf("%s✎%d%s", YELLOW, dirty, RESET))
	}
	if ahead > 0 {
		parts = append(parts, fmt.Sprintf("%s↑%d%s", GREEN, ahead, RESET))
	}
	if len(parts) == 0 {
		parts = []string{GREEN + "✓" + RESET}
	}
	return strings.Join(parts, " ")
}

// stateWords 는 show 의 레포 상태 "변경 4 · push 전 2" 다. 둘 다 0 이면 "✓ clean".
func stateWords(dirty, ahead int) string {
	out := ""
	if dirty > 0 {
		out = fmt.Sprintf("%s변경 %d%s", YELLOW, dirty, RESET)
	}
	if ahead > 0 {
		if out != "" {
			out += " · "
		}
		out += fmt.Sprintf("%spush 전 %d%s", GREEN, ahead, RESET)
	}
	if out == "" {
		return GREEN + "✓ clean" + RESET
	}
	return out
}

func issueRepoNote(issueRepo string) string {
	if issueRepo == "" {
		return ""
	}
	return "  " + MUTED + issueRepo + RESET
}

// otherEntries 는 이슈 폴더에서 tracker 와 tracker 의 worktree 를 뺀 항목이다. 폴더는 끝에 / 를 붙이고
// 링크는 붙이지 않는다. 숨김 항목은 뒤에 온다.
func otherEntries(dir string, tracked map[string]bool) []string {
	entries, _ := os.ReadDir(dir)
	var plain, dot []string
	for _, e := range entries {
		name := e.Name()
		if name == trackerName || tracked[name] || strings.HasPrefix(name, "..") {
			continue
		}
		if e.Type()&os.ModeSymlink == 0 && e.IsDir() {
			name += "/"
		}
		if strings.HasPrefix(name, ".") {
			dot = append(dot, name)
		} else {
			plain = append(plain, name)
		}
	}
	return append(plain, dot...)
}

// printShow 는 번호·태그·브랜치 → 레포별 상태 한 줄 → 마지막 커밋 → 바뀐 파일 → 이슈 폴더의 다른 항목 →
// 경로 순이다. 위에 둘수록 tree 를 고를 때 먼저 보는 정보다.
func printShow(dir string) {
	tag := treeTag(dir)
	branch := trackerGet(dir, "BRANCH")
	tagText := tag
	if tagText == "" {
		tagText = MUTED + "태그 없음"
	}
	fmt.Printf("%s#%s%s  %s%s%s%s\n", BLUE+BOLD, treeNum(dir), RESET, BOLD, tagText, RESET, issueRepoNote(trackerGet(dir, "ISSUE_REPO")))
	fmt.Printf("%s%s%s\n", MUTED, branch, RESET)
	rows := repoRows(dir)
	fmt.Printf("%s세션 %s%s\n", MUTED, sessionText(dir, rows, trackerGet(dir, "SESSION_CWD")), RESET)

	w := 0
	tracked := map[string]bool{}
	for _, r := range rows {
		w = max(w, len(base(r.Repo)))
	}
	for _, r := range rows {
		tracked[base(r.Worktree)] = true
		fmt.Println()
		st, ok := repoInfo(r.Worktree)
		if !ok {
			fmt.Printf("%s%s%s  %sworktree 없음%s\n", BOLD, pad(base(r.Repo), w), RESET, RED, RESET)
			continue
		}
		cur := currentBranch(r.Worktree)
		fmt.Printf("%s%s%s  %s %s· %s%s", BOLD, pad(base(r.Repo), w), RESET, stateWords(st.Dirty, st.Ahead), MUTED, ago(st.Last), RESET)
		if cur != branch {
			if cur == "" {
				cur = "detached"
			}
			fmt.Printf("  %s%s%s", YELLOW, cur, RESET)
		}
		fmt.Println()
		if subject, _ := git(r.Worktree, "log", "-1", "--format=%s"); subject != "" {
			fmt.Printf("  %s\n", subject)
		}
		if st.Dirty > 0 {
			fmt.Printf("  %s✎%s %s%s%s\n", YELLOW, RESET, MUTED, joinSome(3, changedNames(r.Worktree)), RESET)
		}
	}

	if others := otherEntries(dir, tracked); len(others) > 0 {
		fmt.Println()
		fmt.Printf("%s이슈 폴더%s  %s\n", MUTED, RESET, joinSome(4, others))
	}
	fmt.Println()
	fmt.Printf("%s%s%s\n", MUTED, tilde(dir), RESET)
}
