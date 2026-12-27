# From gmux, for its own sessions: `ssh` that brings Ghostty's terminfo along.
# Found through ZDOTDIR, which is as it was from here on.
if [[ -n "${_GMUX_ZDOTDIR+x}" ]]; then
    export ZDOTDIR="$_GMUX_ZDOTDIR"
    unset _GMUX_ZDOTDIR
else
    unset ZDOTDIR
fi
if [[ -o interactive ]]; then
    # With the first prompt, when .zshrc and plugins are through: an `ssh` of the
    # person's own stays.
    _gmux_setup() {
        precmd_functions=(${precmd_functions:#_gmux_setup})
        unfunction _gmux_setup
        (( $+functions[ssh] || $+aliases[ssh] )) && return
        [[ -x "$GMUX_BIN" ]] || return
        functions[ssh]='if [[ -x "$GMUX_BIN" ]]; then "$GMUX_BIN" ssh "$@"; else command ssh "$@"; fi'
        (( $+functions[compdef] )) && compdef ssh=ssh 2>/dev/null
        return 0
    }
    typeset -ga precmd_functions
    precmd_functions+=(_gmux_setup)
fi
[[ -r "${ZDOTDIR:-$HOME}/.zshenv" ]] && source "${ZDOTDIR:-$HOME}/.zshenv"
