const UTIL = path self | path dirname | path dirname | path dirname | path join "util.nu"
use $UTIL *

# Forget workspaces' saved Zellij sessions, optionally deleting the sessions too
#
# The picker also offers orphan Zellij sessions.
#
#   workspace zellij delete ABC-123   # exact
#   workspace zellij delete api       # substring; multi-select if ambiguous
#   workspace zellij delete           # pick from all
export def main [
  query?: string   # Workspace or session name or partial; omit to choose interactively
]: nothing -> nothing {
  let targets = (select-sessions $query --multi --prompt "Sessions to delete:")
  if ($targets | is-empty) {
    print "Nothing selected."
    return
  }
  for t in $targets {
    if $t.saved != null {
      remove-session-name $t.dir
      print $"(ansi yellow)forgot saved session '($t.saved)'(ansi reset)"
    }
    if $t.live == null {
      print $"No Zellij session '($t.session | default $t.name)' to delete."
      continue
    }
    if (confirm-prompt $"Delete Zellij session '($t.live.name)' entirely?") {
      zellij-delete-session $t.live.name
      print $"(ansi red)deleted Zellij session '($t.live.name)'(ansi reset)"
    }
  }
}
