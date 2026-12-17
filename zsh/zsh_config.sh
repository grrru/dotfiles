## oh-my-zsh
export ZSH="$HOME/.oh-my-zsh"

plugins=(
  git
  docker
  docker-compose
  zsh-autosuggestions
)

## powerlevel10k
# Theme selection must happen before oh-my-zsh is sourced.
ZSH_THEME="powerlevel10k/powerlevel10k"
ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=246'

[[ -s "$ZSH/oh-my-zsh.sh" ]] && source "$ZSH/oh-my-zsh.sh"
[[ -r "$HOME/.p10k.zsh" ]] && source "$HOME/.p10k.zsh"

## Shared shell layer
_zsh_config_file="${funcsourcetrace[1]%:*}"
if [ -z "$_zsh_config_file" ] || [ "$_zsh_config_file" = "zsh" ]; then
  _zsh_config_file="$0"
fi
_zsh_config_dir="$(cd -- "$(dirname -- "$_zsh_config_file")" && pwd)"
_dotfiles_dir="$(cd -- "$_zsh_config_dir/.." && pwd)"
source "$_dotfiles_dir/common.sh"
unset _zsh_config_file _zsh_config_dir _dotfiles_dir

## Tools (installed by install.sh; guarded so a missing tool is a no-op)
if command -v fzf >/dev/null 2>&1; then
  fzf_init="$(fzf --zsh 2>/dev/null)" && eval "$fzf_init"
  unset fzf_init
fi
# issue-tree (tools/issue-tree, linked by ./install.sh tools)
if (( $+commands[issue-tree] )); then
  source <(issue-tree completion zsh 2>/dev/null)
fi

## Terminal input modes
# A program that exits without restoring the terminal (an SSH session dropped while the
# Mac sleeps, say) leaves mouse reporting and Kitty keyboard flags on, so clicks and keys
# reach the prompt as escape codes such as `9;5u` for Ctrl-C. After each command, turn
# off mouse tracking, focus reports, the Kitty keyboard stack (popping more entries than
# it holds clears it), and modifyOtherKeys. Skipping shells that have not run a command
# keeps startup output-free for Powerlevel10k's instant prompt.
autoload -Uz add-zsh-hook
_input_modes_dirty=0
_input_modes_mark_dirty() { _input_modes_dirty=1; }
_input_modes_reset() {
  (( _input_modes_dirty )) || return 0
  _input_modes_dirty=0
  print -rn -- $'\e[?1000l\e[?1002l\e[?1003l\e[?1006l\e[?1004l\e[<99u\e[>4m'
}
add-zsh-hook preexec _input_modes_mark_dirty
add-zsh-hook precmd _input_modes_reset

## Deduplicate PATH (zsh built-in unique array)
typeset -U path

# Rex pane stacks (rex/lib/pane_stack.lua): when the shell of a stack's shown terminal exits,
# hand its slot to the stack's next terminal before the pane closes.
if [[ ${TERM_PROGRAM:-} == rex && -n ${REX_BLOCK:-} ]]; then
  _rex_pane_stack_exit() { command rex "do" stack_exiting -b "$REX_BLOCK" >/dev/null 2>&1; }
  add-zsh-hook zshexit _rex_pane_stack_exit
fi

# clp: in every Rex pane on this server where Claude sits idle or done, end Claude and
# start it again on the same conversation with the command Rex recorded for it. Only a
# Claude started from a shell is restarted, so the pane stays. Text left in its prompt is lost.
clp() {
  emulate -L zsh
  local sid label bid st proc rec pid cwd cmd i n=0
  for sid label in "${(@f)$(command rex ls --json | jq -r '.sessions[] | .session_id, .label')}"; do
    for bid in ${(f)"$(command rex api call session.list_blocks "{\"session_id\":\"$sid\"}" |
      jq -r '.blocks[]?.block_id // empty')"}; do
      st=$(command rex block call -s $sid -b $bid program_status 2>/dev/null) || continue
      pid=$(jq -r 'first(.records[] | select(.effective_app == "claude-code" and
        (.state == "idle" or .state == "done")) | .owner.pid) // empty' <<<$st)
      [[ -n $pid ]] || continue
      proc=$(command rex block call -s $sid -b $bid process) || continue
      jq -e --argjson pid $pid '.foreground.pid == $pid and
        (.ancestors[0].name // "" | test("^(zsh|bash|fish|sh)$"))' <<<$proc >/dev/null || continue
      rec=$(command rex block call -s $sid -b $bid program_resume_records |
        jq -c --argjson pid $pid 'first(.records[] | select(.chosen and .owner.pid == $pid))') || continue
      [[ -n $rec ]] || continue
      cmd=$(jq -r '.command | @sh' <<<$rec)
      cwd=$(jq -r '.cwd // empty' <<<$rec)
      [[ -n $cwd && $cwd != $(jq -r '.ancestors[0].cwd // empty' <<<$proc) ]] && cmd="cd -- ${(q)cwd} && $cmd"
      # The pid comes from this server, so a server on another machine is skipped here.
      [[ $(ps -o args= -p $pid 2>/dev/null) == *claude* ]] || continue
      kill -TERM $pid || continue
      for i in {1..50}; do kill -0 $pid 2>/dev/null || break; sleep 0.1; done
      if kill -0 $pid 2>/dev/null; then
        print -u2 "clp: $label: Claude ($pid) did not exit"
        continue
      fi
      # Rex 1.0.1 has no send --submit; a newline runs the line in a shell all the same.
      if command rex send -s $sid -b $bid -- "$cmd"$'\n'; then
        print "$label  $cmd"
        (( n++ ))
      else
        print -u2 "clp: $label: Claude ended but did not restart; run there: $cmd"
      fi
    done
  done
  print "clp: restarted $n"
}
