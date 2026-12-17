// issue-tree 는 이슈 tree(이슈 폴더와 그 안의 레포별 worktree)를 만들고 정리한다. tree 를 화면에 여는
// 일은 부르는 쪽(Rex 의 rex/lib/issue_tree.lua)이 list --json 을 읽어서 한다.
package main

import "os"

func main() {
	loadConfig()
	os.Exit(execute(os.Args[1:]))
}
