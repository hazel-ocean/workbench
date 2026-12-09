const UTIL = path self | path dirname | path dirname | path join "util.nu"
use $UTIL *

const KIND_ORDER = {home: 0, extra: 1, workspace: 2, orphan: 3}

# List all workspaces with their kind and Zellij session
#
# Rows sort by kind, then name. Only the workspace kind has a directory that
# `workspace delete` and `workspace trash` remove. Zellij sessions owned by
# no workspace appear as orphan rows. See `workspace info` for metadata.
export def main []: nothing -> table {
  let sessions = (zellij-sessions)
  let home = (workspace-home)
  let rows = (workspace-names | par-each {|name|
    let dir = (workspace-dir $name)
    let saved = (read-session-name $dir)
    let state = (if ($saved | is-not-empty) { session-state $saved $sessions })
    {
      kind: (workspace-kind $name)
      state: $state
      key: $name
      workspace: $name
      zellij: (if ($saved | is-not-empty) { paint-state $saved $state ($name == $home) })
    }
  })
  let orphans = (orphan-sessions --sessions $sessions | each {|s|
    {
      kind: "orphan"
      state: $s.state
      key: $s.name
      workspace: null
      zellij: (paint-state $s.name $s.state false)
    }
  })
  $rows ++ $orphans
  | insert rank {|r| $KIND_ORDER | get $r.kind }
  | sort-by --ignore-case rank key
  | reject rank key
}
