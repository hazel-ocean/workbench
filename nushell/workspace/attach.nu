const UTIL = path self | path dirname | path dirname | path join "util.nu"
use $UTIL *

# cd into a workspace and attach to its Zellij session
#
# The picker also offers orphan Zellij sessions, which attach without a cd.
#
#   workspace attach ABC-123   # exact
#   workspace attach api       # substring; picks if more than one matches
#   workspace attach           # pick interactively
export def --env main [
  name?: string   # Workspace name or partial; omit to choose interactively
]: nothing -> nothing {
  let sel = (select-sessions $name --prompt "Attach to:")
  if ($sel | is-empty) {
    print "Nothing selected."
    return
  }
  let target = ($sel | first)
  # See `restore-cwd`.
  let root = (workspace-dir (workspace-home))
  let origin = $env.PWD
  if $target.workspace == null {
    zellij-attach-existing $target.session
    cd $root
    restore-cwd $origin
    return
  }
  cd $target.dir
  if $target.session != null {
    zellij-attach $target.dir $target.session
    cd $root
    restore-cwd $target.dir
  }
}
