enum SessionCommand {
    /// The same session-local mouse and wheel configuration as Android.
    static var tmux: [UInt8] {
        let wheel = wheelScript.split(separator: "\n").map {
            $0.drop(while: { $0 == " " })
        }.joined(separator: " ")
        return Array(#"tmux new -A -s mobile \; set-option -q mouse on \; run-shell -b 'exec sh -c '\''\#(wheel)'\'''"#.utf8)
    }

    // Serialize the copy of root and only activate it when tmux can read it back.
    private static let wheelScript = #"""
    exec >/dev/null 2>&1;
    tmux wait-for -L tailterm;
    trap "tmux wait-for -U tailterm" EXIT;
    [ "$(tmux show-options -gv key-table)" = root ] || exit 0;
    tmux set-option -u -t =mobile: key-table;
    tmux unbind-key -a -T tailterm;
    mark=$(printf "\001");
    copy=$(tmux list-keys -T root | sed "s/-T root/-T tailterm/");
    printf "%s\n" "$copy" | sed "/ [\];[\]; /{ s/ [\]; / ; /g; s/ [\];[\]; /$mark/g; s/^\(bind-key  *\(-r  *\)\{0,1\}-T tailterm  *[^ ][^ ]*  *\)\(.*\)/\1{ \3 }/; }; s/ ;; /$mark/g" | tr "\001" "\n" | tmux source-file -;
    [ "$(tmux list-keys -T tailterm)" = "$copy" ] || { tmux unbind-key -a -T tailterm; exit 0; };
    for wheel in "WheelUpPane Up" "WheelDownPane Down"; do
      set -- $wheel;
      own=$(printf "%s\n" "$copy" | sed -n "s/^bind-key  *\(-r  *\)\{0,1\}-T tailterm  *$1  *//p" | sed "s/ [\]; / ; /g; s/ [\];[\]; /$mark/g; s/ ;; /$mark/g");
      idle="##{&&:##{alternate_on},##{==:##{mouse_any_flag}##{pane_in_mode},00}}";
      printf "%s\n" "bind-key -T tailterm $1 if-shell -F -t = \"$idle\" { send-keys -t = -N 3 $2 } { ${own:-send-keys -M} }" | tr "\001" "\n" | tmux source-file -;
    done;
    tmux set-option -t =mobile: key-table tailterm;
    exit 0
    """#
}
