#!/usr/bin/env bash
# Checks rex/lib/pane_stack.lua against a live Rex server, in a session of its own
# that it destroys at the end. It runs the stack actions with `rex do` from a copy of
# rex/lib, keeps the stack state in a temporary directory, and never touches other
# sessions. The session gets a window, so it shows in the app's session list while
# the test runs (about 20 seconds).
#   rex/tests/pane_stack_test.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
export REX_PANE_STACK_DIR="$work/state"
mkdir -p "$work/lib" "$REX_PANE_STACK_DIR"
cp "$here"/lib/*.lua "$work/lib/"
printf 'PS = require("lib.pane_stack")\n' >"$work/entry.lua"

fails=0
ok() { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want $3, got $2)"; fi; }

json() { python3 -c "import sys,json; d=json.load(sys.stdin); print($1)"; }
act() { rex do "$work/entry.lua" --action "$1" -s "$sid" -b "$2" >/dev/null 2>"$work/err" || { bad "$1 failed: $(head -c 300 "$work/err")"; }; }
placement() { rex api call session.list_blocks "{\"session_id\":\"$sid\"}" | json "next((b['placement'] for b in d['blocks'] if b['block_id']=='$1'), 'gone')"; }
shape() { rex api call session.view "{\"session_id\":\"$sid\"}" | python3 -c '
import sys, json
d = json.load(sys.stdin)
def s(n):
    if "split" in n:
        x = n["split"]
        return ("h" if x["direction"] == "horizontal" else "v") + "%.2f" % x["ratio"] + "(" + s(x["before"]) + "," + s(x["after"]) + ")"
    return n["block_id"][-4:]
print(s(d["windows"][0]["layers"][0]["layout"]))'; }
members() { python3 -c "
import json; d=json.load(open('$REX_PANE_STACK_DIR/pane-stack.json')).get('$sid', [])
print(';'.join(','.join(m['id'][-4:] for m in st['members']) + ('|slot' if st.get('slot') else '') for st in d))" 2>/dev/null || echo none; }
finished() { rex block call -s "$sid" -b "$1" process | json "'yes' if d.get('last_exit') is not None and d.get('child') is None else 'no'"; }
# A newline instead of --submit, which Rex 1.0.1 doesn't have.
send_exit() { rex send -s "$sid" -b "$1" -- $'exit\n' >/dev/null; sleep 1.5; }
short() { echo "${1: -4}"; }

cat_block='{"block":{"flavor":"com.superlogical.terminal.shell","options":{"shell":"none","login":false,"command":["/bin/cat"]}}}'
shell_block='{"block":{"flavor":"com.superlogical.terminal.shell"}}'
created=$(rex api call session.create "{\"label\":\"pane-stack-test\",\"initial_windows\":[{\"window_label\":\"t\",\"layout\":{\"split\":{\"direction\":\"horizontal\",\"ratio\":0.4,\"before\":$cat_block,\"after\":$shell_block}}}]}")
sid=$(echo "$created" | json "d['session_id']")
A=$(echo "$created" | json "d['initial_windows'][0]['block_ids'][0]")
B=$(echo "$created" | json "d['initial_windows'][0]['block_ids'][1]")
trap 'rex api call session.destroy "{\"session_id\":\"$sid\"}" >/dev/null; rm -rf "$work"' EXIT
sleep 1.5
echo "session $sid  A=$(short "$A") (neighbour)  B=$(short "$B") (plain shell)"

# 1. A new stack terminal stays in its slot after its shell exits.
act stack_new "$B"
N=$(rex api call session.list_blocks "{\"session_id\":\"$sid\"}" | json "[b['block_id'] for b in d['blocks'] if b['block_id'] not in ('$A','$B')][0]")
sleep 1.5
check "stack_new shows the new terminal" "$(placement "$N")" placed
check "stack_new detaches the old one" "$(placement "$B")" detached
check "stack_new records the slot" "$(members)" "$(short "$B"),$(short "$N")|slot"
send_exit "$N"
check "exited stack terminal stays placed" "$(placement "$N")" placed
check "process reports it finished" "$(finished "$N")" yes
check "a running shell isn't finished" "$(finished "$B")" no

# 2. Moving on closes the finished terminal; the stack of one dissolves.
act stack_next "$N"
check "stack_next shows the other terminal" "$(placement "$B")" placed
check "stack_next closes the finished one" "$(placement "$N")" gone
check "a stack of one dissolves" "$(members)" ""
check "slot keeps its place and ratio" "$(shape)" "h0.40($(short "$A"),$(short "$B"))"

# 3. cmd+w in a stack closes the shown terminal and shows the next one.
act stack_new "$B"
N2=$(rex api call session.list_blocks "{\"session_id\":\"$sid\"}" | json "[b['block_id'] for b in d['blocks'] if b['block_id'] not in ('$A','$B')][0]")
sleep 1
act stack_close_or_close "$N2"
check "cmd+w closes the shown stack terminal" "$(placement "$N2")" gone
check "cmd+w shows the next one" "$(placement "$B")" placed

# 4. A plain (auto-closing) member exits: its slot closes, the stack keeps the slot,
#    and the terminal goes back to it.
act stack_new "$B"
N3=$(rex api call session.list_blocks "{\"session_id\":\"$sid\"}" | json "[b['block_id'] for b in d['blocks'] if b['block_id'] not in ('$A','$B')][0]")
sleep 1
act stack_next "$N3"
send_exit "$B"
check "plain member closes with its slot" "$(placement "$B")" gone
check "the other member stays detached" "$(placement "$N3")" detached
act stack_next "$A"   # any stack action prunes; A isn't in a stack, so nothing moves
check "orphaned stack is kept with its slot" "$(members)" "$(short "$N3")|slot"
(rex do -s "$sid" -e "
package.path = '$work/?.lua'
local ps = require('lib.pane_stack')
local api = ps.stack_api('$sid')
local st = ps.stack_load()['$sid'][1]
return api.restore('$N3', st.slot, api.blocks())" --json) >"$work/restore" 2>&1
check "restored slot has its place and ratio" "$(shape)" "h0.40($(short "$A"),$(short "$N3"))"

# 5. Sibling is a split: v(A, C) | N3. Stack on N3, its plain partner exits after
#    being shown, and the slot is rebuilt beside the split.
C=$(rex api call session.new_split "{\"session_id\":\"$sid\",\"anchor_id\":\"$A\",\"direction\":\"vertical\",\"side\":\"after\",\"layout\":$cat_block}" | json "d['block_ids'][0]")
sleep 0.5
act stack_new "$N3"
N4=$(rex api call session.list_blocks "{\"session_id\":\"$sid\"}" | json "[b['block_id'] for b in d['blocks'] if b['block_id'] not in ('$A','$C','$N3')][0]")
sleep 1
act stack_next "$N4"   # N3 (a stack_new terminal, stays open) shown again
send_exit "$N3"
act stack_next "$N3"   # N3 finished: N4 shown, N3 closed
check "finished terminal closed on stack_next" "$(placement "$N3")" gone
want="h0.40(v0.50($(short "$A"),$(short "$C")),$(short "$N4"))"
check "layout with a split sibling" "$(shape)" "$want"
# Close N4's slot by force (as a plain terminal would on exit) and restore a new one.
act stack_new "$N4"
N5=$(rex api call session.list_blocks "{\"session_id\":\"$sid\"}" | json "[b['block_id'] for b in d['blocks'] if b['block_id'] not in ('$A','$C','$N4')][0]")
sleep 1
act stack_next "$N5"
rex api call block.close "{\"session_id\":\"$sid\",\"block_id\":\"$N4\"}" >/dev/null
sleep 0.5
(rex do -s "$sid" -e "
package.path = '$work/?.lua'
local ps = require('lib.pane_stack')
local api = ps.stack_api('$sid')
local st = ps.stack_load()['$sid'][1]
return api.restore('$N5', st.slot, api.blocks())" --json) >"$work/restore2" 2>&1
check "rebuilt slot has its place and ratio" "$(shape)" "h0.40(v0.50($(short "$A"),$(short "$C")),$(short "$N5"))"

# 6. From a pane without a stack, shift+cmd+l offers a detached terminal of no stack,
#    but not the hidden member of a stack shown in another pane.
act stack_new "$C"
D=$(rex api call session.new_block "{\"session_id\":\"$sid\",\"flavor\":\"com.superlogical.terminal.shell\"}" | json "d['block_id']")
sleep 1
offered=$(rex do -s "$sid" -e "
package.path = '$work/?.lua'
local ps = require('lib.pane_stack')
local ids = {}
for id in pairs(ps.returnable(ps.stack_load()['$sid'] or {}, ps.stack_api('$sid').blocks())) do
	ids[#ids + 1] = id:sub(-4)
end
table.sort(ids)
return table.concat(ids, ',')" 2>&1 | tr -d '"')
check "detached list skips a shown stack's hidden member" "$offered" "$(short "$D")"

# 7. shift+cmd+l with no stack and nothing to bring back shows a notice instead of a
#    list (rex.ui.pick answers nothing under rex do), and leaves the lock free.
rex api call block.close "{\"session_id\":\"$sid\",\"block_id\":\"$D\"}" >/dev/null
sleep 0.5
act stack_pick "$A"
lock=$([ -e "$REX_PANE_STACK_DIR/pane-stack.json.lock" ] && echo held || echo free)
check "stack_pick with nothing to show leaves the lock free" "$lock" free

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
exit "$fails"
