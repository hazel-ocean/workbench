const UTIL = path self | path dirname | path dirname | path dirname | path join "util.nu"
use $UTIL *

# Kill workspaces' running Zellij sessions, leaving them resurrectable
#
# The picker offers only active sessions, orphans included.
#
#   workspace zellij kill ABC-123   # exact
#   workspace zellij kill api       # substring; multi-select if ambiguous
#   workspace zellij kill           # pick from all
export def main [
  query?: string   # Workspace or session name or partial; omit to choose interactively
]: nothing -> nothing {
  let targets = (select-sessions $query --multi --active-only --prompt "Sessions to kill:")
  if ($targets | is-empty) {
    print "Nothing selected."
    return
  }
  for t in $targets {
    zellij-kill-session $t.live.name
    print $"(ansi yellow)killed Zellij session '($t.live.name)' \(resurrectable\)(ansi reset)"
  }
}
