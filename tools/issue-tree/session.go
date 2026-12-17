package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// 세션 폴더는 tree 를 열 때 오른쪽 패널(기본 claude agents)이 뜨는 폴더다. 그 패널에서 만든 Claude
// 세션이 이 폴더에서 시작한다. clean 은 이슈 폴더 안에서 도는 세션만 끄므로, main 체크아웃에서 시작한
// 세션은 정리 대상이 아니다. tree 마다 tracker 의 SESSION_CWD 에 절대 경로로 두고, 없으면
// ISSUE_TREE_RIGHT_CWD 를 따른다.

// defaultSessionCwd 는 ISSUE_TREE_RIGHT_CWD 가 가리키는 폴더다. rows 는 tree 의 레포 줄이다.
func defaultSessionCwd(dir string, rows []repoRow) string {
	switch rightCwd {
	case "main":
		if len(rows) > 0 {
			return rows[0].Repo
		}
	case "worktree":
		if len(rows) > 0 {
			return rows[0].Worktree
		}
	}
	return dir
}

// rightCwdFor 는 오른쪽 패널의 폴더다. 정한 폴더가 없어졌으면 기본값을 쓴다.
func rightCwdFor(dir string) string {
	rows := repoRows(dir)
	for _, p := range []string{trackerGet(dir, "SESSION_CWD"), defaultSessionCwd(dir, rows)} {
		if p != "" && isDir(p) {
			return p
		}
	}
	return dir
}

type sessionChoice struct{ path, label string }

// sessionChoices 는 이름으로 부르는 폴더다. 레포마다 main 체크아웃과 이슈 폴더 순이다.
func sessionChoices(dir string, rows []repoRow) []sessionChoice {
	var out []sessionChoice
	for _, r := range rows {
		out = append(out, sessionChoice{r.Repo, base(r.Repo)})
	}
	return append(out, sessionChoice{dir, "이슈 폴더"})
}

// sessionText 는 세션 폴더를 사람이 읽는 말로 쓴다. path 가 비면 기본값이 가리키는 곳에 (기본)을 붙인다.
func sessionText(dir string, rows []repoRow, path string) string {
	note := ""
	if path == "" {
		path, note = defaultSessionCwd(dir, rows), " (기본)"
	}
	for _, c := range sessionChoices(dir, rows) {
		if c.path == path {
			return c.label + note
		}
	}
	for _, r := range rows {
		if r.Worktree == path {
			return "worktree · " + base(path) + note
		}
	}
	return tilde(path) + note
}

// sessionArg 는 setup --session 값을 폴더로 바꾼다. issue | worktree[:<레포>] | main[:<레포>] | 폴더 경로.
// 레포를 빼면 tracker 의 첫 레포다.
func sessionArg(arg, dir string, rows []repoRow) (string, error) {
	kind, name, _ := strings.Cut(arg, ":")
	switch kind {
	case "issue":
		if name == "" {
			return dir, nil
		}
	case "worktree", "main":
		for _, r := range rows {
			if name == "" || name == base(r.Repo) {
				if kind == "main" {
					return r.Repo, nil
				}
				return r.Worktree, nil
			}
		}
		return "", fmt.Errorf("--session %s · 레포 없음 (있는 레포: %s)", arg, repoNames(dir))
	}
	if abs, err := filepath.Abs(arg); err == nil {
		if fi, err := os.Stat(abs); err == nil && fi.IsDir() {
			return abs, nil
		}
	}
	return "", fmt.Errorf("--session %s · issue | worktree[:<레포>] | main[:<레포>] | 경로", arg)
}

// cellWidth 는 터미널 칸 수다. 한글과 한자, 전각 문자는 두 칸으로 센다.
func cellWidth(s string) int {
	n := 0
	for _, r := range s {
		switch {
		case r >= 0x1100 && r <= 0x115F, r >= 0x2E80 && r <= 0xA4CF, r >= 0xAC00 && r <= 0xD7A3,
			r >= 0xF900 && r <= 0xFAFF, r >= 0xFF00 && r <= 0xFF60, r >= 0xFFE0 && r <= 0xFFE6:
			n += 2
		default:
			n++
		}
	}
	return n
}
