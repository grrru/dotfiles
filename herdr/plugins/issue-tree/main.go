// issue-tree 는 이슈 tree(이슈 폴더와 그 안의 레포별 worktree)를 만들고, 열고, 정리한다.
//
// 모든 동작은 CLI 명령(issue-tree --help)이고, herdr popup(목록·폼)은 같은 동작 함수에 입력을 넘기는 화면이다.
// popup 미리보기는 공개 명령(show, clean --dry-run)을 실행한다. 숨긴 명령은 popup 본체, herdr hook, fzf 콜백이다.
package main

import (
	"fmt"
	"os"
	"runtime/debug"
)

func main() {
	loadConfig()
	os.Exit(execute(os.Args[1:]))
}

// popup 은 popup 본체를 실행한다. 예상 못 한 오류로 끝나면 화면이 말없이 닫히지 않게 멈춰서 보여 준다.
func popup(body func() int) (rc int) {
	defer func() {
		if r := recover(); r != nil {
			fmt.Printf("\n%s issue-tree 오류 · %v\n%s", FAIL, r, debug.Stack())
			pause("")
			rc = 1
		}
	}()
	rc = body()
	if rc != 0 {
		fmt.Printf("\n%s issue-tree 오류 (exit %d)\n", FAIL, rc)
		pause("")
	}
	return rc
}
