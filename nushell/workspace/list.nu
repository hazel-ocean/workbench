const UTIL = path self | path dirname | path dirname | path join "util.nu"
use $UTIL *

const KIND_ORDER = {home: 0, extra: 1, workspace: 2, orphan: 3}

# List all workspaces with their kind and Zellij session
#
# Rows sort by kind, then name. Only the workspace kind has a directory that
# `workspace delete` and `workspace trash` remove. Zellij sessions owned by
# no workspace appear as orphan rows. See `workspace info` for metadata.
export def main []: nothing -> table {
  let home = (workspace-home)
  session-entries
  | par-each {|e|
    {
      kind: (if $e.workspace == null { "orphan" } else { workspace-kind $e.name })
      state: $e.state
      key: $e.name
      workspace: $e.workspace
      zellij: (if $e.session != null { paint-entry $e $e.session $home })
    }
  }
  | insert rank {|r| $KIND_ORDER | get $r.kind }
  | sort-by --ignore-case rank key
  | reject rank key
}
