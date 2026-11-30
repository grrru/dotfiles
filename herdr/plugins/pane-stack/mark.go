package main

import (
	"errors"
	"fmt"
	"sort"
)

// The mark names one pane for the next join, swap or adopt, as tmux's marked pane does.
// It is a token on the pane itself, so it follows the pane when it moves and goes when the
// pane closes. Join and swap work across tabs and workspaces; a pane that enters another
// workspace gets a new id.
const (
	markToken   = "mark"
	markTitle   = "◆ marked"
	markPrefix  = "◆ "
	peerToken   = "swap-peer"
	helperToken = "swap_helper"
	// Clearing a mark also clears the same token under herdr-mark's source.
	legacyMarkSource = "user.herdr-mark"
)

func markedPanes() []Pane {
	var out []Pane
	for _, p := range paneList("") {
		if p.marked() {
			out = append(out, p)
		}
	}
	return out
}

func report(pane string, args ...string) error {
	_, err := herdr(append([]string{"pane", "report-metadata", pane, "--source", source}, args...)...)
	return err
}

// showMark puts the mark's title on a pane: its own title, or ahead of its stack's.
func showMark(p Pane) {
	if p.stack() != "" {
		retitle(p.WorkspaceID, p.stack())
	} else {
		setTitle(p.PaneID, markTitle)
	}
}

func setMark(p Pane) error {
	if err := report(p.PaneID, "--token", markToken+"=1"); err != nil {
		return err
	}
	showMark(p)
	return nil
}

func clearMark(pane string) {
	herdr("pane", "report-metadata", pane, "--source", legacyMarkSource, "--clear-title", "--clear-token", markToken)
	report(pane, "--clear-token", markToken)
	p, err := paneGet(pane)
	if err != nil {
		return
	}
	if p.stack() != "" {
		retitle(p.WorkspaceID, p.stack())
	} else {
		report(pane, "--clear-title")
	}
}

func clearMarks() {
	for _, p := range markedPanes() {
		clearMark(p.PaneID)
	}
}

func cmdMarkToggle() {
	id := currentPane()
	p, err := paneGet(id)
	if err != nil {
		fail("pane "+id+" 을 찾지 못했습니다", "")
	}
	was := p.marked()
	clearMarks()
	if was {
		notify("표시를 지웠습니다", id)
		return
	}
	if err := setMark(p); err != nil {
		fail("pane 을 표시하지 못했습니다", err.Error())
	}
	notify("pane "+id+" 을 표시했습니다", "다른 pane 에서 붙이기, 바꾸기, 스택에 넣기를 누르세요")
}

func cmdMarkGet() int {
	ms := markedPanes()
	if len(ms) == 0 {
		return 1
	}
	fmt.Println(ms[0].PaneID)
	return 0
}

// cmdMarkClear also drops the tokens an interrupted swap leaves behind.
func cmdMarkClear() {
	clearMarks()
	for _, p := range paneList("") {
		if p.Tokens[peerToken] == "1" {
			clearPeer(p.PaneID)
		}
	}
}

func zoomed(pane string) bool {
	l, err := layoutOf(pane)
	return err == nil && l.Zoomed
}

// pair is the marked pane and the current pane, each with its tab.
type pair struct{ M, MTab, T, TTab string }

// markPair refuses up front what herdr would ignore: no mark, the marked pane being the
// current one, or a zoomed tab.
func markPair() pair {
	t := currentPane()
	tp, err := paneGet(t)
	if err != nil {
		fail("지금 pane 을 찾지 못했습니다", t)
	}
	ms := markedPanes()
	if len(ms) == 0 {
		fail("표시한 pane 이 없습니다", "C-a m 으로 먼저 표시하세요")
	}
	m := ms[0]
	if m.PaneID == t {
		fail("표시한 pane 이 지금 pane 입니다", "다른 pane 에서 누르세요")
	}
	if zoomed(t) {
		fail("zoom 상태에서는 동작하지 않습니다", "zoom 을 풀고 다시 누르세요")
	}
	if zoomed(m.PaneID) {
		fail("표시한 pane 의 탭이 zoom 상태입니다", "zoom 을 풀고 다시 누르세요")
	}
	return pair{M: m.PaneID, MTab: m.TabID, T: t, TTab: tp.TabID}
}

func tabOf(pane string) string {
	p, _ := paneGet(pane)
	return p.TabID
}

// cmdJoin moves the marked pane beside the current one, on the side dir names. A stack's
// terminal leaves its stack; one shown in the stack's slot first hands the slot over.
func cmdJoin(dir string) {
	split := "down"
	if dir == "left" || dir == "right" {
		split = "right"
	}
	pr := markPair()
	m := pr.M
	mp, err := paneGet(m)
	if err != nil {
		fail("표시한 pane 을 찾지 못했습니다", m)
	}
	if _, err := handOver(mp); err != nil {
		fail("표시한 pane 의 스택 자리를 넘기지 못했습니다", err.Error())
	}
	// Herdr refuses a move within one tab (same_tab), so the pane waits in a tab of its own
	// first. That tab closes once the pane leaves it.
	parked := false
	if pr.MTab == pr.TTab {
		p, err := movePane(m, "--new-tab", "--no-focus")
		if err != nil {
			fail("표시한 pane 을 옮기지 못했습니다", err.Error())
		}
		m, parked = p.PaneID, true
	}
	p, err := movePane(m, "--tab", pr.TTab, "--target-pane", pr.T, "--split", split, "--focus")
	if err != nil {
		if !parked {
			fail("표시한 pane 을 붙이지 못했습니다", err.Error())
		}
		// Its old place is gone, so it goes back to its tab beside the rest.
		if _, e := movePane(m, "--tab", pr.MTab, "--split", "right", "--no-focus"); e == nil {
			fail("표시한 pane 을 붙이지 못했습니다 ("+err.Error()+")", "원래 탭으로 돌려놓았고 표시는 남아 있습니다")
		}
		fail("표시한 pane 을 붙이지 못했습니다 ("+err.Error()+")", "표시는 남아 있고 탭 "+tabOf(m)+" 에 있습니다")
	}
	m = p.PaneID
	if mp.stack() != "" {
		report(m, "--clear-token", "ps_stack", "--clear-token", "ps_order")
		retitle(mp.WorkspaceID, mp.stack())
	}
	// Herdr splits only to the right of or below the target.
	if dir == "left" || dir == "up" {
		if err := trySwap(m, pr.T); err != nil {
			fail("표시한 pane 을 "+split+" 쪽에 붙였습니다", "자리 바꾸기에 실패했고 표시는 남아 있습니다 ("+err.Error()+")")
		}
	}
	clearMark(m)
	relayoutTabs(pr.TTab, pr.MTab)
}

// handOver moves the next terminal of a stack in beside the stack's shown terminal, so the
// slot keeps showing the stack once that terminal leaves. It reports whether one came in.
func handOver(m Pane) (bool, error) {
	if m.stack() == "" {
		return false, nil
	}
	if park := parkTab(m.WorkspaceID); park != "" && m.TabID == park {
		return false, nil
	}
	others := stackPanes(m.WorkspaceID, m.stack())
	if len(others) <= 1 {
		return false, nil
	}
	me := 0
	for i, o := range others {
		if o.PaneID == m.PaneID {
			me = i
		}
	}
	next := others[(me+1)%len(others)].PaneID
	if _, err := tryMove(next, "--tab", m.TabID, "--split", "down", "--target-pane", m.PaneID, "--no-focus"); err != nil {
		return false, err
	}
	return true, nil
}

// tradeStacks gives each of two swapped panes the other's stack membership, since each
// took the other's place. Two terminals of one stack keep their own.
func tradeStacks(m, t string, mp, tp Pane) {
	if mp.stack() == tp.stack() && (mp.stack() == "" || mp.WorkspaceID == tp.WorkspaceID) {
		return
	}
	join := func(pane string, from Pane) {
		if from.stack() == "" {
			report(pane, "--clear-token", "ps_stack", "--clear-token", "ps_order", "--clear-title")
			return
		}
		report(pane, "--token", "ps_stack="+from.stack(), "--token", "ps_order="+from.Tokens["ps_order"])
	}
	join(m, tp)
	join(t, mp)
	if mp.stack() != "" {
		retitle(mp.WorkspaceID, mp.stack())
	}
	if tp.stack() != "" {
		retitle(tp.WorkspaceID, tp.stack())
	}
}

// relayoutTabs runs a layout pass in each tab that still has panes.
func relayoutTabs(tabs ...string) {
	ps := paneList("")
	for _, t := range tabs {
		for _, p := range ps {
			if p.TabID == t {
				relayout(p.PaneID)
				break
			}
		}
	}
}

// The view an action started from, which a cross-tab swap restores, since moving a pane
// with focus pulls the client along.
var restoreWS, restoreTab string

type snapshot struct {
	Result struct {
		Snapshot struct {
			FocusedWorkspaceID string `json:"focused_workspace_id"`
			FocusedTabID       string `json:"focused_tab_id"`
		} `json:"snapshot"`
	} `json:"result"`
}

func rememberView() {
	var s snapshot
	if herdrJSON(&s, "api", "snapshot") != nil || s.Result.Snapshot.FocusedWorkspaceID == "" {
		fail("지금 보고 있는 워크스페이스를 읽지 못했습니다", "")
	}
	restoreWS, restoreTab = s.Result.Snapshot.FocusedWorkspaceID, s.Result.Snapshot.FocusedTabID
}

func restoreView() {
	if restoreWS == "" {
		return
	}
	var s snapshot
	if herdrJSON(&s, "api", "snapshot") != nil {
		return
	}
	if s.Result.Snapshot.FocusedWorkspaceID != restoreWS {
		herdr("workspace", "focus", restoreWS)
	}
	if restoreTab != "" && s.Result.Snapshot.FocusedTabID != restoreTab {
		herdr("tab", "focus", restoreTab)
	}
}

// The peer token finds the current pane again if a move changes its id before an
// interrupted swap clears it.
func setPeer(pane string) error { return report(pane, "--token", peerToken+"=1") }

func clearPeer(pane string) {
	herdr("pane", "report-metadata", pane, "--source", legacyMarkSource, "--clear-token", peerToken)
	report(pane, "--clear-token", peerToken)
}

func closePane(pane string) bool {
	_, err := herdr("pane", "close", pane)
	return err == nil
}

// leaverPlan is how a pane's tab is rebuilt after the pane moves out and herdr collapses
// its parent split: a pane back beside anchor along dir at ratio, then a swap with fixup
// unless the pane was the second child. cost counts those swaps.
type leaverPlan struct {
	kind, anchor, dir, ratio, fixup string
	cost                            int
}

// planLeaver plans a pane's way out of a tab of two or more panes. A pane with a single
// sibling leaf comes back beside it. Otherwise the first split holding exactly two panes
// (a cherry) is rebuilt by one move: its first pane is swapped into the leaver's place,
// and the leaver's partner takes the cherry's place.
func planLeaver(l Layout, id string) (leaverPlan, error) {
	var me *LayoutPane
	for i := range l.Panes {
		if l.Panes[i].PaneID == id {
			me = &l.Panes[i]
		}
	}
	if me == nil || len(l.Splits) != len(l.Panes)-1 {
		return leaverPlan{}, errors.New("invalid pane layout")
	}
	for _, p := range l.Panes {
		if p.Rect.Width <= 0 || p.Rect.Height <= 0 {
			return leaverPlan{}, errors.New("invalid pane layout")
		}
	}
	var parent *Split
	for i := range l.Splits {
		s := &l.Splits[i]
		if inside(me.Rect, s.Rect) && (parent == nil || area(s.Rect) < area(parent.Rect)) {
			parent = s
		}
	}
	if parent == nil {
		return leaverPlan{}, errors.New("pane has no parent split")
	}
	var sib []LayoutPane
	for _, p := range l.Panes {
		if p.PaneID != id && inside(p.Rect, parent.Rect) {
			sib = append(sib, p)
		}
	}
	ratio := ratioArg(parent.Ratio)
	if len(sib) == 1 {
		first := me.Rect.Y == parent.Rect.Y
		if parent.Direction == "right" {
			first = me.Rect.X == parent.Rect.X
		}
		if first {
			return leaverPlan{"leaf-first", sib[0].PaneID, parent.Direction, ratio, sib[0].PaneID, 1}, nil
		}
		return leaverPlan{"leaf-second", sib[0].PaneID, parent.Direction, ratio, sib[0].PaneID, 0}, nil
	}
	for _, s := range l.Splits {
		var in []LayoutPane
		for _, p := range l.Panes {
			if inside(p.Rect, s.Rect) {
				in = append(in, p)
			}
		}
		if len(in) != 2 {
			continue
		}
		sort.SliceStable(in, func(i, j int) bool {
			if s.Direction == "right" {
				return in[i].Rect.X < in[j].Rect.X
			}
			return in[i].Rect.Y < in[j].Rect.Y
		})
		return leaverPlan{"cherry", in[0].PaneID, s.Direction, ratioArg(s.Ratio), in[1].PaneID, 2}, nil
	}
	return leaverPlan{}, errors.New("no cherry in pane layout")
}

// cmdSwap exchanges the marked pane and the current one, stack membership included.
// Across tabs both tabs keep their split shapes and ratios, and the view stays where it was.
func cmdSwap() {
	pr := markPair()
	M, T := pr.M, pr.T
	mp, err := paneGet(M)
	if err != nil {
		fail("표시한 pane 을 찾지 못했습니다", M)
	}
	tp, err := paneGet(T)
	if err != nil {
		fail("지금 pane 을 찾지 못했습니다", T)
	}
	if pr.MTab == pr.TTab {
		if err := trySwap(M, T); err != nil {
			fail("pane 을 바꾸지 못했습니다", err.Error())
		}
		tradeStacks(M, T, mp, tp)
		clearMark(M)
		relayoutTabs(pr.TTab)
		return
	}
	rememberView()
	ml, err := layoutOf(M)
	if err != nil {
		fail("표시한 pane 의 배치를 읽지 못했습니다", err.Error())
	}
	tl, err := layoutOf(T)
	if err != nil {
		fail("지금 pane 의 배치를 읽지 못했습니다", err.Error())
	}
	mc, tc := len(ml.Panes), len(tl.Panes)
	if mc < 1 || tc < 1 {
		fail("두 pane 의 배치를 읽지 못했습니다", "")
	}
	all, err := listPanes("")
	if err != nil {
		fail("pane 목록을 읽지 못했습니다", err.Error())
	}
	for _, p := range all {
		if p.Tokens[helperToken] == "1" || p.Tokens[peerToken] == "1" {
			fail("끝나지 않은 swap 이 있습니다", "pane 을 정리한 뒤 표시 지우기를 실행하세요")
		}
	}
	if err := setPeer(T); err != nil {
		fail("swap 상대 pane 을 표시하지 못했습니다", T)
	}

	if mc == 1 && tc == 1 {
		// Two lone panes: a temporary pane keeps the marked pane's tab, and maybe its
		// workspace, alive while the marked pane is away.
		var r struct {
			Result struct {
				Pane Pane `json:"pane"`
			} `json:"result"`
		}
		if err := herdrJSON(&r, "pane", "split", M, "--direction", "down", "--no-focus"); err != nil || r.Result.Pane.PaneID == "" {
			clearPeer(T)
			fail("임시 pane 을 만들지 못했습니다", fmt.Sprint(err))
		}
		x := r.Result.Pane.PaneID
		if err := report(x, "--token", helperToken+"=1"); err != nil {
			closePane(x)
			clearPeer(T)
			fail("임시 pane 을 표시하지 못했습니다", x)
		}
		p, err := movePane(M, "--tab", pr.TTab, "--target-pane", T, "--split", "right", "--focus")
		if err != nil {
			closePane(x)
			clearPeer(T)
			fail("표시한 pane 을 옮기지 못했습니다", err.Error())
		}
		M = p.PaneID
		q, err := movePane(T, "--tab", pr.MTab, "--target-pane", x, "--split", "right", "--no-focus")
		if err != nil {
			rb, e := movePane(M, "--tab", pr.MTab, "--target-pane", x, "--split", "right", "--no-focus")
			if e != nil {
				fail("지금 pane 을 옮기지 못했습니다 ("+err.Error()+")", "되돌리지 못했습니다 ("+e.Error()+"). "+M+" 는 표시된 채이고 임시 pane "+x+" 가 남아 있습니다")
			}
			M = rb.PaneID
			if closePane(x) {
				clearPeer(T)
				fail("지금 pane 을 옮기지 못했습니다 ("+err.Error()+")", "원래 배치로 돌려놓았고 "+M+" 는 표시된 채입니다")
			}
			fail("지금 pane 을 옮기지 못했습니다 ("+err.Error()+")", "되돌렸지만 임시 pane "+x+" 를 닫지 못했습니다")
		}
		T = q.PaneID
		// One retry, as for the final swap below.
		if !closePane(x) {
			if !closePane(x) {
				fail("pane 은 바꿨지만 임시 pane 을 닫지 못했습니다", x+". "+M+" 는 표시된 채입니다")
			}
		}
	} else {
		// The pane whose tab is cheaper to rebuild leaves first, into the other's tab; the
		// other then takes its place.
		var mp, tp leaverPlan
		if mc > 1 {
			if mp, err = planLeaver(ml, M); err != nil {
				clearPeer(T)
				fail("표시한 pane 을 옮길 방법을 찾지 못했습니다", err.Error())
			}
		}
		if tc > 1 {
			if tp, err = planLeaver(tl, T); err != nil {
				clearPeer(T)
				fail("지금 pane 을 옮길 방법을 찾지 못했습니다", err.Error())
			}
		}
		leaverMarked := mc > 1 && (tc == 1 || mp.cost <= tp.cost)
		pl, P, Q, pTab, qTab := tp, T, M, pr.TTab, pr.MTab
		pFocus, qFocus := "--no-focus", "--focus"
		if leaverMarked {
			pl, P, Q, pTab, qTab = mp, M, T, pr.MTab, pr.TTab
			pFocus, qFocus = "--focus", "--no-focus"
		}
		setBack := func(p string) {
			if leaverMarked {
				M = p
			} else {
				T = p
			}
		}
		if pl.kind == "cherry" {
			if err := trySwap(P, pl.fixup); err != nil {
				clearPeer(T)
				fail("swap 을 준비하지 못했습니다", err.Error())
			}
		}
		pp, err := movePane(P, "--tab", qTab, "--target-pane", Q, "--split", "right", pFocus)
		if err != nil {
			if pl.kind == "cherry" {
				if e := trySwap(P, pl.fixup); e != nil {
					fail("pane 을 옮기지 못했습니다 ("+err.Error()+")", "준비 swap 을 되돌리지 못했습니다 ("+e.Error()+"). "+M+" 는 표시된 채입니다")
				}
			}
			clearPeer(T)
			fail("pane 을 옮기지 못했습니다", err.Error())
		}
		P = pp.PaneID
		qq, err := movePane(Q, "--tab", pTab, "--target-pane", pl.anchor, "--split", pl.dir, "--ratio", pl.ratio, qFocus)
		if err != nil {
			why := ""
			rb, e := movePane(P, "--tab", pTab, "--target-pane", pl.anchor, "--split", pl.dir, "--ratio", pl.ratio, "--no-focus")
			if e == nil {
				P = rb.PaneID
				back := pl.kind == "leaf-second"
				if !back {
					if e2 := trySwap(P, pl.fixup); e2 == nil {
						back = true
					} else {
						why = e2.Error()
					}
				}
				if back {
					setBack(P)
					clearPeer(T)
					fail("두 번째 pane 을 옮기지 못했습니다 ("+err.Error()+")", "원래 배치로 돌려놓았고 "+M+" 는 표시된 채입니다")
				}
			} else {
				why = e.Error()
			}
			setBack(P)
			fail("두 번째 pane 을 옮기지 못했습니다 ("+err.Error()+")", "되돌리지 못했습니다 ("+why+"). "+M+" 는 표시된 채입니다")
		}
		Q = qq.PaneID
		if leaverMarked {
			M, T = P, Q
		} else {
			M, T = Q, P
		}
		if pl.kind != "leaf-second" {
			if e := trySwap(Q, pl.fixup); e != nil {
				if e = trySwap(Q, pl.fixup); e != nil {
					fail("pane 은 옮겼지만 자리를 한 번 더 바꿔야 합니다", Q+" 와 "+pl.fixup+" (탭 "+pTab+"). "+M+" 는 표시된 채입니다 ("+e.Error()+")")
				}
			}
		}
	}
	// Moving with focus pulls the client along; the view goes back to where it was.
	restoreView()
	tradeStacks(M, T, mp, tp)
	clearMark(M)
	clearPeer(T)
	relayoutTabs(pr.TTab, pr.MTab)
}

// cmdAdopt puts the marked pane into this pane's stack, parked. A pane shown in another
// stack's slot hands the slot to that stack's next terminal first; a pane parked for
// another stack leaves that stack.
func (c *ctx) cmdAdopt() {
	ms := markedPanes()
	if len(ms) == 0 {
		fail("표시한 pane 이 없습니다", "C-a m 으로 먼저 표시하세요")
	}
	m := ms[0]
	if m.PaneID == c.F {
		fail("표시한 pane 이 지금 pane 입니다", "다른 pane 에서 누르세요")
	}
	old, oldWs := m.stack(), m.WorkspaceID
	if old != "" && old == c.Stack && oldWs == c.W {
		fail("표시한 pane 은 이미 이 스택에 있습니다", "")
	}
	if zoomed(m.PaneID) {
		fail("표시한 pane 의 탭이 zoom 상태입니다", "zoom 을 풀고 다시 누르세요")
	}
	mPark := parkTab(oldWs)
	parked := mPark != "" && m.TabID == mPark
	handed, err := handOver(m)
	if err != nil {
		fail("표시한 pane 의 스택 자리를 넘기지 못했습니다", err.Error())
	}
	id := m.PaneID
	if !(parked && oldWs == c.W) {
		p, err := parkPane(c.W, m.PaneID)
		if err != nil {
			why := err.Error()
			if handed {
				why += " (원래 스택의 다음 터미널과 나란히 보입니다)"
			}
			fail("표시한 pane 을 보관 탭으로 옮기지 못했습니다", why)
		}
		id = p.PaneID
	}
	last := 0
	if c.Stack == "" {
		c.Stack = c.TermID
		if err := tag(c.F, c.Stack, 1); err != nil {
			fail("스택을 만들지 못했습니다", err.Error())
		}
		last = 1
	}
	for _, o := range c.members() {
		if o.PaneID != id {
			last = max(last, o.order())
		}
	}
	if err := tag(id, c.Stack, last+1); err != nil {
		fail("스택에 넣지 못했습니다", err.Error())
	}
	herdr("pane", "report-metadata", id, "--source", legacyMarkSource, "--clear-title", "--clear-token", markToken)
	report(id, "--clear-token", markToken)
	retitle(c.W, c.Stack)
	if old != "" {
		retitle(oldWs, old)
	}
	if p := firstPaneIn(oldWs, m.TabID); p != "" {
		relayout(p)
	}
}
