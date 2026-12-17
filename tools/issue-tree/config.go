package main

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// 실행 환경과 설정. main 에서 loadConfig 로 한 번 채운다.
var (
	claudeBin    string
	rightCmd     string
	rightCwd     string
	ratio        string
	worktreeDir  string
	workspaceDir string
	homeDir      string
	configFile   string

	RESET, BOLD, MUTED, RED, GREEN, YELLOW, BLUE string
	OK, FAIL, SKIP                               string
)

func envOr(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

// loadConfig 는 환경 변수를 읽고 configFile($ISSUE_TREE_CONFIG, 없으면
// "${XDG_CONFIG_HOME:-~/.config}/issue-tree/config.sh")의 KEY=VALUE 줄로 덮어쓴다.
// ISSUE_TREE_RIGHT_CMD 는 빈 값(셸만 연다)과 지정하지 않음(기본 "claude agents")을 구분한다.
func loadConfig() {
	homeDir, _ = os.UserHomeDir()
	claudeBin = envOr("ISSUE_TREE_CLAUDE_BIN", "claude")

	if v, ok := os.LookupEnv("ISSUE_TREE_RIGHT_CMD"); ok {
		rightCmd = v
	} else {
		rightCmd = "claude agents"
	}
	rightCwd = envOr("ISSUE_TREE_RIGHT_CWD", "main")
	ratio = envOr("ISSUE_TREE_RATIO", "0.65")
	worktreeDir = os.Getenv("WORKTREE")
	workspaceDir = os.Getenv("WORKSPACE")
	configFile = os.Getenv("ISSUE_TREE_CONFIG")
	if configFile == "" {
		base := os.Getenv("XDG_CONFIG_HOME")
		if base == "" {
			base = filepath.Join(homeDir, ".config")
		}
		configFile = filepath.Join(base, "issue-tree", "config.sh")
	}
	applyConfigFile(configFile)

	// Rex 처럼 터미널 없이 부르는 쪽에서 git 이 인증을 물으며 멈추지 않게, 묻지 않고 실패하게 한다.
	os.Setenv("GIT_TERMINAL_PROMPT", "0")
	if os.Getenv("GIT_SSH_COMMAND") == "" {
		os.Setenv("GIT_SSH_COMMAND", "ssh -o BatchMode=yes")
	}

	loadColors()
}

var configLine = regexp.MustCompile(`^\s*(?:export\s+)?([A-Z_][A-Z0-9_]*)=(.*)$`)

// applyConfigFile 은 config.sh 의 KEY=VALUE 줄만 읽는다. 따옴표를 벗기고, 작은따옴표가 아니면 $HOME 같은
// 변수와 맨 앞 ~ 를 펼친다. 셸 문법은 실행하지 않는다.
func applyConfigFile(path string) {
	f, err := os.Open(path)
	if err != nil {
		return
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		if strings.HasPrefix(strings.TrimSpace(line), "#") {
			continue
		}
		m := configLine.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		key, raw := m[1], strings.TrimSpace(m[2])
		val := raw
		switch {
		case len(raw) >= 2 && raw[0] == '\'' && raw[len(raw)-1] == '\'':
			val = raw[1 : len(raw)-1]
		case len(raw) >= 2 && raw[0] == '"' && raw[len(raw)-1] == '"':
			val = expandValue(raw[1 : len(raw)-1])
		default:
			if i := strings.Index(raw, " #"); i >= 0 {
				raw = strings.TrimSpace(raw[:i])
			}
			val = expandValue(raw)
		}
		switch key {
		case "ISSUE_TREE_RIGHT_CMD":
			rightCmd = val
		case "ISSUE_TREE_RIGHT_CWD":
			rightCwd = val
		case "ISSUE_TREE_RATIO":
			ratio = val
		case "WORKTREE":
			worktreeDir = val
		case "WORKSPACE":
			workspaceDir = val
		}
	}
}

func expandValue(v string) string {
	if v == "~" || strings.HasPrefix(v, "~/") {
		v = homeDir + v[1:]
	}
	return os.ExpandEnv(v)
}

var themeLine = regexp.MustCompile(`^MODE="*([a-z]*)"*$`)

// 강조색은 ANSI 16색으로 터미널 테마를 따른다. 흐린 글씨(dim)는 라이트 테마에서 배경과 거의 같아져서
// 쓰지 않고, 보조 글씨는 toggle-theme 가 ~/.theme_mode 에 쓰는 MODE 에 맞춘 색을 쓴다
// (라이트 Catppuccin Latte, 다크 Catppuccin Frappe 의 subtext0).
func loadColors() {
	mode := ""
	if data, err := os.ReadFile(filepath.Join(homeDir, ".theme_mode")); err == nil {
		for _, line := range strings.Split(string(data), "\n") {
			if m := themeLine.FindStringSubmatch(line); m != nil {
				mode = m[1]
			}
		}
	}
	mutedHex := "6c6f85"
	if mode == "dark" {
		mutedHex = "a5adce"
	}
	if isTTY(os.Stdout) {
		RESET, BOLD = "\x1b[0m", "\x1b[1m"
		var r, g, b int
		fmt.Sscanf(mutedHex, "%02x%02x%02x", &r, &g, &b)
		MUTED = fmt.Sprintf("\x1b[38;2;%d;%d;%dm", r, g, b)
		RED, GREEN, YELLOW, BLUE = "\x1b[31m", "\x1b[32m", "\x1b[33m", "\x1b[34m"
	} else {
		RESET, BOLD, MUTED, RED, GREEN, YELLOW, BLUE = "", "", "", "", "", "", ""
	}
	OK = GREEN + "✓" + RESET
	FAIL = RED + "✗" + RESET
	SKIP = MUTED + "·" + RESET
}

func isTTY(f *os.File) bool {
	fi, err := f.Stat()
	return err == nil && fi.Mode()&os.ModeCharDevice != 0
}

// envProblem 은 WORKTREE 나 WORKSPACE 가 폴더가 아닐 때의 안내 두 줄이다. 둘 다 폴더면 빈 값.
func envProblem() string {
	for _, kv := range [][2]string{{"WORKTREE", worktreeDir}, {"WORKSPACE", workspaceDir}} {
		if fi, err := os.Stat(kv[1]); kv[1] != "" && err == nil && fi.IsDir() {
			continue
		}
		return fmt.Sprintf("%s 가 폴더 아님 · '%s'\n설정 · 환경 변수나 %s", kv[0], kv[1], tilde(configFile))
	}
	return ""
}
