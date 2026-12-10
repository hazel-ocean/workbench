# Workspace removal, shared by `workspace delete` and `workspace trash`.

const UTIL = path self | path dirname | path dirname | path join "util.nu"
use $UTIL *

export def --env remove-workspaces [
  force: bool           # Skip the confirmation prompt
  trash: bool           # Move to the system trash instead of deleting permanently
  query?: string        # Workspace name or partial; omit to pick interactively
]: nothing -> nothing {
  let verb = if $trash { "trash" } else { "delete" }
  let targets = if $force {
    select-workspaces $query --multi --color-state --show-size --prompt $"Workspaces to ($verb):"
  } else {
    select-workspaces $query --multi --color-state --confirm --list-contents --show-size --prompt $"Workspaces to ($verb):"
  }

  if ($targets | is-empty) {
    print "Nothing selected."
    return
  }

  # Step out of a doomed directory.
  let removed = ($targets | where {|t| removable-workspace $t })
  let current = (try-infer-workspace)
  if $current != null and ($current in $removed) {
    cd (workspace-dir (workspace-home))
  }

  let sessions = (zellij-sessions)
  for name in $targets {
    let dir = (workspace-dir $name)
    # Read before removal: the session file lives inside the directory.
    let session = (workspace-entry $name --sessions $sessions).session
    if not (removable-workspace $name) {
      remove-session-name $dir
      let note = if $session != null {
        if $trash { zellij-kill-session $session } else { zellij-delete-session $session }
        let did = if $trash { "killed" } else { "deleted" }
        $"Zellij session '($session)' ($did)"
      } else {
        "no Zellij session"
      }
      print $"(ansi yellow)($name): directory preserved; ($note)(ansi reset)"
      continue
    }
    if $trash {
      rm --recursive --trash $dir
      print $"(ansi yellow)trashed ($name)(ansi reset)"
    } else {
      rm --recursive --force $dir
      print $"(ansi red)deleted ($name)(ansi reset)"
    }
    # Trash keeps the session resurrectable, to match the recoverable directory.
    if $session != null {
      if $trash { zellij-kill-session $session } else { zellij-delete-session $session }
    }
  }
}
