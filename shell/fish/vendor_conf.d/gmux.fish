# From gmux, for its own sessions: `ssh` that brings Ghostty's terminfo along.
# Found through XDG_DATA_DIRS, which is as it was from here on.
if set -q _GMUX_XDG
    if set -q _GMUX_XDG_WAS
        set -gx XDG_DATA_DIRS $_GMUX_XDG_WAS
    else
        set -e XDG_DATA_DIRS
    end
    set -e _GMUX_XDG _GMUX_XDG_WAS
end

if status is-interactive
    # With the first prompt, when config.fish and plugins are through: an `ssh`
    # of the person's own stays.
    function __gmux_setup --on-event fish_prompt
        functions -e __gmux_setup
        functions -q ssh; and return
        test -x "$GMUX_BIN"; or return
        function ssh --wraps=ssh --description "ssh, and Ghostty's terminfo with it"
            if test -x "$GMUX_BIN"
                "$GMUX_BIN" ssh $argv
            else
                command ssh $argv
            end
        end
    end
end
