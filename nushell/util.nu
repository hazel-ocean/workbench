# Helpers for the workspace commands. A plain `use` keeps them out of the
# public `workspace` overlay.

const REPO_ROOT = path self | path dirname | path dirname

# A leaf lists the `describe` types it accepts. A record is a TOML table.
# An empty TOML array describes as list<any>.
const CONFIG_TYPES = {
  workspaces-root: [string]
  secrets-root: [string]
  default-github-org: [string]
  extra-workspace-dirs: [list<string> list<any>]
  new: {
    clone: [list<string> list<any>]
    template: [string]
  }
  non-interactive: {
    secrets: [string]
    template: [string]
    clone: [string]
    submodules: [string]
  }
}

# Without a terminal, each category answers its prompts with this.
const NON_INTERACTIVE_DEFAULTS = {
  secrets: "deny"
  template: "deny"
  clone: "deny"
  submodules: "accept"
}

export def workbench-config-file []: nothing -> path {
  if ($env.WORKBENCH_CONFIG? | is-not-empty) {
    return ($env.WORKBENCH_CONFIG | path expand --no-symlink)
  }
  let base = ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join ".config"))
  $base | path join "workbench" "config.toml"
}

# Read on every call, so an edit applies without reloading the overlay.
# A missing file or key reads as the default. Paths come back absolute.
export def workbench-config []: nothing -> record {
  let file = (workbench-config-file)
  let raw = if ($file | path exists) {
    read-config $file
  } else if ($env.WORKBENCH_CONFIG? | is-not-empty) {
    error make --unspanned {
      msg: $"Config file '($file)' does not exist."
      code: "workspace::missing_config"
      help: "Fix or unset WORKBENCH_CONFIG."
    }
  } else {
    {}
  }
  {
    workspaces-root: (
      resolve-config-path ($raw.workspaces-root? | default "workspaces")
    )
    secrets-root: (resolve-config-path ($raw.secrets-root? | default "secrets"))
    default-github-org: $raw.default-github-org?
    extra-workspace-dirs: (
      $raw.extra-workspace-dirs?
      | default []
      | each {|dir| resolve-config-path $dir }
    )
    new: {
      clone: ($raw.new?.clone? | default [])
      template: (
        $raw.new?.template?
        | if $in == null { null } else { resolve-config-path $in }
      )
    }
    non-interactive: (
      non-interactive-answers ($raw.non-interactive? | default {}) $file
    )
  }
}

# `accept` reads as true.
def non-interactive-answers [raw: record, file: path]: nothing -> record {
  let answers = ($NON_INTERACTIVE_DEFAULTS | merge $raw)
  let bad = ($answers
    | transpose key value
    | where value not-in [accept deny])
  if ($bad | is-not-empty) {
    let first = ($bad | first)
    error make --unspanned {
      msg: $"Key 'non-interactive.($first.key)' in '($file)' is '($first.value)'."
      code: "workspace::invalid_config_value"
      help: "Use \"accept\" or \"deny\"."
    }
  }
  $answers | update cells {|value| $value == "accept" }
}

def read-config [file: path]: nothing -> record {
  let config = try {
    open --raw $file | from toml
  } catch {|err|
    error make --unspanned {
      msg: $"Cannot parse '($file)' as TOML."
      code: "workspace::malformed_config"
      help: ($err.details.help? | default $err.msg | str trim)
    }
  }
  check-config-keys $config $CONFIG_TYPES "" $file
  $config
}

def check-config-keys [
  config: record
  types: record
  prefix: string   # Dotted path of the enclosing table, "" at the top
  file: path
]: nothing -> nothing {
  for key in ($config | columns) {
    let name = $"($prefix)($key)"
    let accepted = ($types | get --optional $key)
    if $accepted == null {
      let known = ($types | columns | each {|k| $"($prefix)($k)" })
      error make --unspanned {
        msg: $"Unknown key '($name)' in '($file)'."
        code: "workspace::unknown_config_key"
        help: $"Known keys: ($known | str join ', ')."
      }
    }
    let value = ($config | get $key)
    let actual = ($value | describe)
    let is_table = ($accepted | describe | str starts-with "record")
    let expected = if $is_table { "table" } else { $accepted | first }
    let fits = if $is_table {
      $actual | str starts-with "record"
    } else {
      $actual in $accepted
    }
    if not $fits {
      error make --unspanned {
        msg: $"Key '($name)' in '($file)' is a ($actual)."
        code: "workspace::invalid_config_value"
        help: $"Use a ($expected)."
      }
    }
    if $is_table {
      check-config-keys $value $accepted $"($name)." $file
    }
  }
}

def resolve-config-path [value: string]: nothing -> path {
  let path = if ($value | str starts-with "~") {
    $value
  } else {
    $REPO_ROOT | path join $value
  }
  $path | path expand --no-symlink
}

# The ref starts at the first `@` or `#`, so a branch name may contain slashes.
export def parse-repo-spec [spec: string]: nothing -> record {
  let split = (split-dest $spec)
  let rest = $split.rest
  let sigils = ([($rest | str index-of "@") ($rest | str index-of "#")]
    | where {|i| $i >= 0 })
  let cut = if ($sigils | is-empty) { null } else { $sigils | math min }
  let name = if $cut == null { $rest } else { $rest | str substring 0..<$cut }
  let ref = if $cut == null { null } else { $rest | str substring $cut.. }
  let slug = if ($name | str contains "/") {
    $name
  } else {
    let org = (workbench-config).default-github-org
    if ($org | is-empty) {
      error make --unspanned {
        msg: $"No default org for bare repo '($name)'."
        code: "workspace::no_default_org"
        help: $"Set default-github-org in ((workbench-config-file)), or qualify the repo as <org>/($name)."
      }
    }
    $"($org)/($name)"
  }
  { slug: $slug, ref: $ref, dir: $split.dir }
}

# Cut at the last `=`, so a branch name may contain one. The destination must
# be one level down, where `workspace-repos` looks.
def split-dest [spec: string]: nothing -> record {
  let cut = ($spec | str index-of --end "=")
  if $cut < 0 { return { rest: $spec, dir: null } }
  let rest = ($spec | str substring 0..<$cut)
  let dir = ($spec | str substring ($cut + 1)..)
  if ($rest | is-empty) {
    error make --unspanned {
      msg: $"No repo before '=' in '($spec)'."
      code: "workspace::malformed_repo_spec"
      help: "Usage: [<org>/]<repo>[@<tag|branch> | #<pr>][=<dir>]"
    }
  }
  if ($dir | is-empty) {
    error make --unspanned {
      msg: $"Empty destination in '($spec)'."
      code: "workspace::empty_destination"
      help: $"Name the directory, as in '($rest)=my-dir', or drop the '='."
    }
  }
  if ($dir | str contains "/") or ($dir in [".", ".."]) {
    error make --unspanned {
      msg: $"Destination '($dir)' is not a plain directory name."
      code: "workspace::nested_destination"
      help: "A clone lands one level under the workspace root, so the destination cannot be a path."
    }
  }
  { rest: $rest, dir: $dir }
}

# The meta workspace's name: the workbench repo root's basename.
export def workspace-home []: nothing -> string {
  (workbench-config).workspaces-root | path dirname | path basename
}

# Only a directory directly under the workspaces root may be removed. The
# workbench home and extra workspaces lose just their Zellij session.
export def removable-workspace [name: string]: nothing -> bool {
  let root = ((workbench-config).workspaces-root | path expand)
  (workspace-dir $name | path expand | path dirname) == $root
}

# home: the workbench repo. extra: a directory from extra-workspace-dirs.
export def workspace-kind [name: string]: nothing -> string {
  if $name == (workspace-home) {
    "home"
  } else if $name in (extra-workspaces) {
    "extra"
  } else {
    "workspace"
  }
}

export def workspace-dir [name: string]: nothing -> path {
  let root = (workbench-config).workspaces-root
  let extras = (extra-workspaces)
  if $name == (workspace-home) {
    $root | path dirname
  } else if $name in $extras {
    $extras | get $name
  } else {
    $root | path join $name
  }
}

# Git can't track an empty directory, so a fresh clone has no workspaces root.
def root-workspace-names []: nothing -> list<string> {
  let root = (workbench-config).workspaces-root
  if ($root | path exists) {
    ls $root
    | where type == dir
    | get name
    | each { $in | path basename }
    | where {|n| not ($n | str starts-with "_") }
  } else {
    []
  }
}

# A missing directory is skipped, so one config can serve several machines.
export def extra-workspaces []: nothing -> record {
  let dirs = (
    (workbench-config).extra-workspace-dirs
    | each {|e| $e | path expand }
    | where {|d| ($d | path type) == "dir" }
    | uniq
  )
  let taken = ([(workspace-home)] ++ (root-workspace-names))
  let clashes = (
    $dirs
    | where {|d| ($d | path basename) in $taken }
  )
  let dupes = (
    $dirs
    | group-by { path basename }
    | transpose name dirs
    | where {|g| ($g.dirs | length) > 1 }
    | get dirs
    | flatten
  )
  let bad = ($clashes ++ $dupes | uniq)
  if ($bad | is-not-empty) {
    error make --unspanned {
      msg: $"Extra workspace names clash: ($bad | str join ', ')"
      code: "workspace::extra_name_clash"
      help: "A workspace name is its directory's basename. Remove or rename the clashing entries in extra-workspace-dirs, in ((workbench-config-file))."
    }
  }
  $dirs
  | reduce --fold {} {|d, acc| $acc | insert ($d | path basename) $d }
}

export def workspace-names []: nothing -> list<string> {
  (
    [(workspace-home)]
    ++ (root-workspace-names)
    ++ (extra-workspaces | columns)
  )
  | sort --ignore-case
}

# `complete` traps a non-zero exit but not a missing binary, so check this
# before shelling out.
export def tool-installed [tool: string]: nothing -> bool {
  which $tool | is-not-empty
}

export def assert-tool [tool: string, purpose: string]: nothing -> nothing {
  if not (tool-installed $tool) {
    error make --unspanned {
      msg: $"'($tool)' is not installed."
      code: "workspace::missing_tool"
      help: $"Install ($tool) to ($purpose)."
    }
  }
}

# Only sizes the visual guide. Zellij enforces its own name rules.
const ZELLIJ_RULER_WIDTH = 24

const ZELLIJ_SESSION_FILE = ".zellij_session"

# Without --default, empty input returns "", which callers treat as cancel.
export def prompt-session-name [
  message: string
  --default (-d): string   # Prefill; Enter accepts it. Omitted → empty input = cancel.
]: nothing -> string {
  let bar = (0..<($ZELLIJ_RULER_WIDTH - 1) | each {|| "-" } | str join)
  print ([
    ""
    $"(ansi light_blue)($message)(ansi reset)"
    ""
    (if $default != null { $"(ansi green)Enter to keep: ($default)(ansi reset)" })
    $"(ansi light_blue)($bar)|(ansi reset) <- Limit"
  ] | compact | str join (char newline))
  let entered = if $default != null {
    input --default $default $"(ansi light_blue)" | str trim
  } else {
    input $"(ansi light_blue)" | str trim
  }
  print (ansi reset)  # clear color, and separate this attempt from the next
  $entered
}

# Without a terminal, a run never blocks: it answers no unless the caller
# passes --accept-non-interactive.
export def confirm-prompt [
  message: string
  --default-yes              # Enter answers yes
  --accept-non-interactive   # Without a terminal, answer yes
]: nothing -> bool {
  let hint = if $default_yes { "(Y/n)" } else { "(y/N)" }
  print --no-newline $"($message) ($hint) > "
  if not (is-terminal --stdin) {
    let key = if $accept_non_interactive { "y" } else { "n" }
    print $"($key) \(no terminal to ask\)"
    return $accept_non_interactive
  }
  let key = ((input listen --types [key]).code? | default "" | str lowercase)
  print $key  # `input listen` does not echo
  if $default_yes { $key in [enter y] } else { $key == "y" }
}

export def read-session-name [dir: path]: nothing -> oneof<string, nothing> {
  let file = ($dir | path join $ZELLIJ_SESSION_FILE)
  if not ($file | path exists) { return null }
  let name = (open $file | str trim)
  if ($name | is-empty) { null } else { $name }
}

export def save-session-name [dir: path, name: string]: nothing -> nothing {
  $name | save --force ($dir | path join $ZELLIJ_SESSION_FILE)
}

export def remove-session-name [dir: path]: nothing -> nothing {
  let file = ($dir | path join $ZELLIJ_SESSION_FILE)
  if ($file | path exists) { rm --force $file }
}

const METADATA_PREFIX = ".workspace.meta."

# Matched case-insensitively, because `open` lowercases the extension before
# picking a parser.
export def metadata-file [dir: path]: nothing -> oneof<path, nothing> {
  if not ($dir | path exists) { return null }
  let found = (ls --all $dir
    | where type == file
    | get name
    | where {|f| $f | path basename | str starts-with --ignore-case $METADATA_PREFIX }
    | sort --ignore-case)
  if ($found | is-empty) { return null }
  if ($found | length) > 1 {
    let ignored = ($found | skip 1 | each {|f| $f | path basename } | str join ", ")
    print $"(ansi yellow)multiple ($METADATA_PREFIX)* files; ignoring ($ignored)(ansi reset)"
  }
  $found | first
}

# Parsed by extension, falling back to text. A broken file is a warning, not an
# error, so callers still answer.
export def workspace-metadata [dir: path]: nothing -> any {
  let file = (metadata-file $dir)
  if $file == null { return null }
  let name = ($file | path basename)
  let ext = ($file | path parse | get extension | str lowercase)
  # Without a `from <ext>` command, `open` returns bytes.
  if (which $"from ($ext)" | is-empty) {
    return (read-text $file $name)
  }
  try {
    open $file
  } catch {|e|
    print $"(ansi yellow)could not parse ($name) as ($ext): ($e.msg)(ansi reset)"
    read-text $file $name
  }
}

# YAML needs the least quoting: a bare URI is a valid scalar.
export def metadata-new-file [dir: path]: nothing -> path {
  $dir | path join $"($METADATA_PREFIX)yaml"
}

# Comments only, so an untouched file parses as no metadata.
export def metadata-template [name: string]: nothing -> string {
  ([
    $"# Metadata for the ($name) workspace, reported by `workspace info`."
    "#"
    "# The keys are yours. One ending in -link, -url or -uri, or a plural of"
    "# those, is rendered as a clickable link, written either bare or as"
    "# markdown: [label](uri)"
    ""
    "# ticket-url: https://example.com/issue/ABC-123"
    '# notes-link: "[Design notes](obsidian://open?vault=Notes&file=Projects/x)"'
    "# task-link: things:///show?id=ABC123"
    ""
  ] | str join (char newline))
}

# Split on whitespace so a value with flags, such as `code -w`, works.
export def open-in-editor [file: path]: nothing -> nothing {
  let editor = ([($env.EDITOR? | default ""), ($env.VISUAL? | default "")]
    | each {|candidate| $candidate | str trim }
    | where {|candidate| $candidate | is-not-empty }
    | get 0?)
  if $editor == null {
    error make --unspanned {
      msg: "No editor configured."
      code: "workspace::no_editor"
      help: "Set $env.EDITOR (or $env.VISUAL) to the editor to open files with."
    }
  }
  let parts = ($editor | split row --regex '\s+')
  let command = ($parts | first)
  assert-tool $command "open a file in your editor"
  ^$command ...($parts | skip 1) $file
}

const LINK_SUFFIXES = ["link", "links", "url", "urls", "uri", "uris"]

def link-key [key: string]: nothing -> bool {
  let lowered = ($key | str lowercase)
  $LINK_SUFFIXES | any {|suffix|
    ($lowered == $suffix) or ($lowered | str ends-with $"-($suffix)")
  }
}

# A label hides its URI, so it is painted blue to read as a link.
def link-value [value: string]: nothing -> string {
  let md = ($value
    | str trim
    | parse --regex '^\[(?<label>[^\]]*)\]\((?<uri>[^\s)]+)\)$')
  if ($md | is-empty) { return ($value | ansi link) }
  let link = ($md | first)
  if ($link.label | str trim | is-empty) {
    return ($link.uri | ansi link)
  }
  $link.uri | ansi link --text $"(ansi blue)($link.label)(ansi reset)"
}

# Terminals auto-detect only allowlisted schemes, so `things:///` and
# `obsidian://` need an explicit OSC 8 hyperlink to be clickable.
export def linkify [value: any, key?: string]: nothing -> any {
  match ($value | describe --detailed | get type) {
    "record" => (
      $value
      | transpose k v
      # `insert` would read a dotted key as a nested path.
      | reduce --fold {} {|pair, acc| $acc | merge { ($pair.k): (linkify $pair.v $pair.k) } }
    )
    "list" => ($value | each {|item| linkify $item $key })
    "string" => (if ($key != null) and (link-key $key) { link-value $value } else { $value })
    _ => $value
  }
}

def read-text [file: path, name: string]: nothing -> oneof<string, nothing> {
  try {
    open --raw $file | decode utf-8 | str trim
  } catch {|e|
    print $"(ansi yellow)could not read ($name): ($e.msg)(ansi reset)"
    null
  }
}

# Keeps clawd-back's notify/click resolving the right pane after a rename.
# `zellij_session_id` is clawd-back's legacy schema.
export def sync-clawd-session-id [old: string, new: string]: nothing -> nothing {
  let dir = ($env.HOME | path join ".cache" "clawd-back")
  if not ($dir | path exists) { return }
  for file in (glob ($dir | path join "*.json")) {
    let state = (try { open $file } catch { null })
    if $state == null { continue }
    mut next = $state
    if (($next | get multiplexer?.session? | default "") == $old) {
      $next = ($next | update multiplexer.session $new)
    }
    if (($next | get zellij_session_id? | default "") == $old) {
      $next = ($next | update zellij_session_id $new)
    }
    if $next != $state {
      $next | to json | save --force $file
    }
  }
}

# Leaves the session resurrectable.
export def zellij-kill-session [name: string]: nothing -> nothing {
  if not (tool-installed "zellij") { return }
  let result = (^zellij kill-session -- $name | complete)
  if $result.exit_code != 0 {
    print $"(ansi yellow)could not kill Zellij session '($name)': ($result.stderr | str trim)(ansi reset)"
  }
}

export def zellij-delete-session [name: string]: nothing -> nothing {
  if not (tool-installed "zellij") { return }
  let result = (^zellij delete-session --force -- $name | complete)
  if $result.exit_code != 0 {
    print $"(ansi yellow)could not delete Zellij session '($name)': ($result.stderr | str trim)(ansi reset)"
  }
}

# Fails on an exited session, which has no server to act on. Do not persist the
# new name on false.
export def zellij-rename-session [from: string, to: string]: nothing -> bool {
  if not (tool-installed "zellij") { return false }
  let result = (^zellij --session $from action rename-session -- $to | complete)
  if $result.exit_code != 0 {
    print $"(ansi yellow)could not rename Zellij session '($from)' -> '($to)': ($result.stderr | str trim)(ansi reset)"
    return false
  }
  true
}

export def zellij-session-exists [name: string]: nothing -> bool {
  if not (tool-installed "zellij") { return false }
  ^zellij list-sessions --no-formatting --short
  | complete
  | get stdout
  | lines
  | any {|s| ($s | str trim) == $name }
}

# `--short` drops the EXITED marker. Filtering on "[Created" also drops the "No
# active zellij sessions" notice.
export def zellij-sessions []: nothing -> table {
  if not (tool-installed "zellij") { return [] }
  let result = (^zellij list-sessions --no-formatting | complete)
  if $result.exit_code != 0 { return [] }
  $result.stdout
  | lines
  | each {|line| $line | str trim }
  | where {|line| $line | str contains "[Created" }
  | each {|line|
      {
        # Session names can contain spaces.
        name: ($line | split row " [Created" | first | str trim)
        state: (if ($line | str contains "EXITED") { "exited" } else { "active" })
      }
    }
  | sort-by --ignore-case name
}

# One entry per name, unifying a workspace, its saved session file and its live
# Zellij session:
#
#   workspace, dir   null for a session that no workspace claims (an orphan)
#   saved            the `.zellij_session` name; null when there is no file
#   live             the Zellij session row; null when Zellij has none
#   session          the name to act on: `saved`, else `live.name`
#   state            "active", "exited", "offline" (saved but not in Zellij),
#                    or null (no session at all)
#
# A workspace claims its saved session. With no saved file, it claims a live
# session of its own name.
export def session-entries [
  --sessions: table   # Precomputed `zellij-sessions`; omit to fetch fresh
]: nothing -> table {
  let sessions = ($sessions | default (zellij-sessions))
  let owned = (workspace-names | each {|n|
    let dir = (workspace-dir $n)
    let saved = (read-session-name $dir)
    let live = ($sessions | where name == ($saved | default $n) | get 0?)
    {
      name: $n
      workspace: $n
      dir: $dir
      saved: $saved
      live: $live
      session: ($saved | default ($live | get --optional name))
      state: (if $live != null { $live.state } else if $saved != null { "offline" })
    }
  })
  let claimed = ($owned | each {|e| $e.live | get --optional name } | compact)
  let orphans = ($sessions | where name not-in $claimed | each {|s|
    {
      name: $s.name
      workspace: null
      dir: null
      saved: null
      live: $s
      session: $s.name
      state: $s.state
    }
  })
  $owned ++ $orphans | sort-by --ignore-case name
}

# A workspace that claims its live session by name alone has no session file.
export def paint-entry [
  entry: record   # A `session-entries` row
  text: string    # The string to color
  home: string    # `workspace-home`
]: nothing -> string {
  if $entry.workspace != null and $entry.saved == null and $entry.live != null {
    $"(ansi yellow)($text)(ansi reset) \(session file missing\)"
  } else {
    paint-state $text $entry.state ($entry.name == $home)
  }
}

export def workspace-entry [
  name: string        # Workspace name
  --sessions: table   # Precomputed `zellij-sessions`; omit to fetch fresh
]: nothing -> record {
  session-entries --sessions $sessions | where workspace == $name | first
}

def session-line [entry: record]: nothing -> oneof<string, nothing> {
  if $entry.session == null { return null }
  let note = (if $entry.saved == null { " (session file missing)" } else { "" })
  $"    (ansi magenta)Zellij session: ($entry.session)(ansi reset)($note)"
}

export def entry-label [
  entry: record   # A `session-entries` row
  home: string    # `workspace-home`
]: nothing -> string {
  let text = (paint-entry $entry $entry.name $home)
  if $entry.workspace == null {
    $"($text) (ansi dark_gray)\(orphan\)(ansi reset)"
  } else {
    $text
  }
}

# $env.ZELLIJ_SESSION_NAME goes stale after a rename in the Zellij UI. The
# "(current)" marker does not.
export def zellij-current-session []: nothing -> oneof<string, nothing> {
  if not (tool-installed "zellij") { return null }
  let result = (^zellij list-sessions --no-formatting | complete)
  if $result.exit_code != 0 { return null }
  let line = ($result.stdout | lines | where {|l| $l | str contains "(current)" } | get 0?)
  if $line == null { return null }
  let name = ($line | str trim | split row " [Created" | first | str trim)
  if ($name | is-empty) { null } else { $name }
}

# Reading `name` works, although setting it does not.
export def ghostty-title []: nothing -> oneof<string, nothing> {
  let result = (^osascript -e 'tell application "Ghostty" to get name of front window' | complete)
  if $result.exit_code != 0 { return null }
  let title = ($result.stdout | str trim)
  if ($title | is-empty) { null } else { $title }
}

# Needs Accessibility permission and the target tab focused. See the AppleScript
# for why it drives the UI.
export def ghostty-set-title [title: string]: nothing -> nothing {
  const script = (path self | path dirname | path dirname
    | path join "applescript" "ghostty-set-title.applescript")
  let result = (^osascript $script $title | complete)
  if $result.exit_code != 0 {
    print $"(ansi yellow)could not set Ghostty title to '($title)': ($result.stderr | str trim)(ansi reset)"
  }
}

export def paint-state [
  text: string                       # The string to color
  state: oneof<string, nothing>      # A `session-entries` state
  is_home: bool                      # Whether this is the meta workbench workspace
]: nothing -> string {
  let color = match $state {
    "active" => (if $is_home { (ansi purple) } else { (ansi blue) })
    "exited" | "offline" => (ansi red)
    _ => null
  }
  if $color == null { $text } else { $"($color)($text)(ansi reset)" }
}

# Creation and entry are one step. A session made with `--create-background`
# never starts its first pane, so the client lands on the status bar plugin
# (zellij 0.45).
export def zellij-attach [
  dir: path        # Workspace directory to launch from
  session: string  # Session name (a saved name, or the workspace name on a first run)
  --prompt         # Prompt for a name before the first attempt, prefilled with `session`
]: nothing -> nothing {
  assert-tool "zellij" "attach to a session"
  cd $dir
  mut session = $session
  if $prompt {
    let named = (prompt-session-name "Name the Zellij session:" --default $session)
    $session = (if ($named | is-empty) { $session } else { $named })
  }
  # Entry blocks until detach, so the name is saved first and put back on a
  # rejection.
  let previous = (read-session-name $dir)
  loop {
    if $session == ($env.ZELLIJ_SESSION_NAME? | default "") {
      print $"Already in Zellij session '($session)'."
      save-session-name $dir $session
      return
    }
    save-session-name $dir $session
    try {
      zellij-enter $dir $session
      return
    }
    if $previous == null { remove-session-name $dir } else { save-session-name $dir $previous }
    let next = (prompt-session-name "Zellij couldn't create that session. Enter a different name:")
    if ($next | is-empty) { print "Cancelled."; return }
    $session = $next
  }
}

# Nested `attach` stalls, so switch when already in a session.
#
# `attach` takes no `--`: zellij reads what follows it as a command.
def zellij-enter [
  dir: path        # Working directory for a session being created
  session: string  # Session name
]: nothing -> nothing {
  if ($env.ZELLIJ_SESSION_NAME? | default "" | is-not-empty) {
    ^zellij action switch-session --cwd $dir -- $session
  } else {
    ^zellij attach --create $session
  }
}

export def zellij-attach-existing [session: string]: nothing -> nothing {
  assert-tool "zellij" "attach to a session"
  if $session == ($env.ZELLIJ_SESSION_NAME? | default "") {
    print $"Already in Zellij session '($session)'."
    return
  }
  if ($env.ZELLIJ_SESSION_NAME? | default "" | is-not-empty) {
    ^zellij action switch-session -- $session
  } else {
    ^zellij attach $session
  }
}

export def try-infer-workspace []: nothing -> oneof<string, nothing> {
  let ws_root = ((workbench-config).workspaces-root | path expand)
  let home_dir = ($ws_root | path dirname)
  let pwd = ($env.PWD | path expand)
  if ($pwd != $ws_root) and ($pwd | str starts-with ($ws_root | path join "")) {
    return ($pwd | path relative-to $ws_root | path split | first)
  }
  # Longest match first, since an extra dir may sit inside another, or
  # inside the workbench root.
  let extra = (
    extra-workspaces
    | transpose name dir
    | where {|e| ($pwd == $e.dir) or ($pwd | str starts-with ($e.dir | path join "")) }
    | sort-by --reverse { $in.dir | str length }
    | get 0?.name
  )
  if $extra != null {
    return $extra
  }
  if ($pwd == $home_dir) or ($pwd | str starts-with ($home_dir | path join "")) {
    return (workspace-home)
  }
  null
}

# A blocking `zellij` attach can return into a directory deleted in the
# meantime. Nushell then runs nothing but `cd` until PWD exists, so callers
# recover in this exact order:
#
#   let root = (workspace-dir (workspace-home))   # before blocking; a call now still works
#   let origin = $env.PWD
#   zellij-attach $dir $session                   # blocks; $origin may vanish
#   cd $root                                      # bare cd with a captured path: the only
#   restore-cwd $origin                           # thing that runs when cwd is gone
#
# The workbench root is never a delete target, so `cd $root` always lands.
export def --env restore-cwd [dir: path]: nothing -> nothing {
  if ($dir | path exists) {
    cd $dir
  }
}

export def workspace-repos [name: string]: nothing -> list<path> {
  let dir = (workspace-dir $name)
  if not ($dir | path exists) {
    error make --unspanned {
      msg: $"Workspace '($name)' does not exist."
      code: "workspace::unknown_workspace"
      help: "Create it with `workspace new <name>`, or list them with `workspace list`."
    }
  }
  let is_repo = ($dir | path join ".git" | path exists)
  if $name == (workspace-home) {
    if $is_repo { [$dir] } else { [] }
  } else if $is_repo {
    # An extra workspace can be a repo itself.
    [$dir]
  } else {
    ls $dir
    | where type == dir
    | get name
    | where {|p| ($p | path join ".git" | path exists) }
    | sort
  }
}

# Kept under `branch.<name>`, so git carries them on rename and drops them on
# delete. Git stores keys lowercased, so `--get-regexp` must match that form.
const BASE_KEY = "workbenchBase"
const BASE_SHA_KEY = "workbenchBaseSha"

const CHAIN_DEPTH_LIMIT = 10

export def current-branch [repo: path]: nothing -> oneof<string, nothing> {
  let name = (^git -C $repo branch --show-current | str trim)
  if ($name | is-empty) { null } else { $name }
}

export def local-branch-exists [repo: path, branch: string]: nothing -> bool {
  let out = (^git -C $repo rev-parse --verify --quiet $"refs/heads/($branch)" | complete)
  $out.exit_code == 0
}

def config-value [rows: table, key: string]: nothing -> oneof<string, nothing> {
  let hits = ($rows | where key == $key | get value)
  if ($hits | is-empty) { null } else { $hits | first }
}

# A branch name can contain dots, so it is not split on them.
export def branch-records [repo: path]: nothing -> table {
  let key = ($BASE_KEY | str lowercase)
  let sha_key = ($BASE_SHA_KEY | str lowercase)
  let out = (^git -C $repo config --get-regexp $"^branch\\..+\\.($key)\(sha\)?$" | complete)
  if $out.exit_code != 0 { return [] }
  let parsed = ($out.stdout
    | lines
    | parse --regex $"^branch\\.\(?<branch>.+\)\\.\(?<key>($sha_key)|($key)\) \(?<value>\\S+\)$")
  $parsed | get branch | uniq | each {|b|
    let rows = ($parsed | where branch == $b)
    {
      branch: $b
      base: (config-value $rows $key)
      sha: (config-value $rows $sha_key)
    }
  }
}

export def set-branch-base [
  repo: path
  branch: string
  base: string
  sha: string
]: nothing -> nothing {
  ^git -C $repo config set $"branch.($branch).($BASE_KEY)" $base
  ^git -C $repo config set $"branch.($branch).($BASE_SHA_KEY)" $sha
}

export def clear-branch-base [repo: path, branch: string]: nothing -> nothing {
  ^git -C $repo config unset $"branch.($branch).($BASE_KEY)" | complete | ignore
  ^git -C $repo config unset $"branch.($branch).($BASE_SHA_KEY)" | complete | ignore
}

# `gh repo clone` sets origin/HEAD. The `gh` call covers other clones.
export def default-branch [repo: path]: nothing -> oneof<string, nothing> {
  let head = (^git -C $repo symbolic-ref --short refs/remotes/origin/HEAD | complete)
  if $head.exit_code == 0 {
    return ($head.stdout | str trim | str replace --regex '^origin/' '')
  }
  if not (tool-installed "gh") { return null }
  let out = (do { cd $repo; ^gh repo view --json defaultBranchRef } | complete)
  if $out.exit_code != 0 { return null }
  $out.stdout | from json | get defaultBranchRef.name
}

export def remote-branch-exists [repo: path, branch: string]: nothing -> bool {
  let out = (^git -C $repo rev-parse --verify --quiet $"refs/remotes/origin/($branch)" | complete)
  $out.exit_code == 0
}

const PR_LIST_LIMIT = 100

# Scoped to `--author @me`: an unscoped list truncates in a busy repo and can
# drop the edge you need. `pr-for-branch` covers the rest.
export def repo-prs [repo: path]: nothing -> table {
  if not (tool-installed "gh") { return [] }
  let out = (do {
    cd $repo
    ^gh pr list --author @me --json number,headRefName,baseRefName,url --limit $PR_LIST_LIMIT
  } | complete)
  if $out.exit_code != 0 { return [] }
  $out.stdout | from json
}

export def pr-for-branch [repo: path, branch: string]: nothing -> oneof<record, nothing> {
  if not (tool-installed "gh") { return null }
  let out = (do {
    cd $repo
    ^gh pr list --head $branch --json number,headRefName,baseRefName,url --limit 1
  } | complete)
  if $out.exit_code != 0 { return null }
  let rows = ($out.stdout | from json)
  if ($rows | is-empty) { null } else { $rows | first }
}

# A recorded base whose branch is gone is a merged parent. It falls through to
# the PR, which GitHub retargets on merge.
export def resolve-base [
  repo: path
  branch: string
  records: table
  prs: table
  default: oneof<string, nothing>
]: nothing -> record {
  let recorded = ($records | where branch == $branch)
  if ($recorded | is-not-empty) {
    let r = ($recorded | first)
    if $r.base != null and (local-branch-exists $repo $r.base) {
      return { base: $r.base, sha: $r.sha, source: "recorded" }
    }
  }
  let bulk = ($prs | where headRefName == $branch)
  let pr = if ($bulk | is-not-empty) {
    $bulk | first
  } else if (remote-branch-exists $repo $branch) {
    pr-for-branch $repo $branch
  }
  if $pr != null {
    return { base: $pr.baseRefName, sha: null, source: "pr" }
  }
  if $default != null and $branch != $default {
    return { base: $default, sha: null, source: "default" }
  }
  { base: null, sha: null, source: null }
}

# Tip first. The last row's base is the root.
export def branch-chain [
  repo: path
  branch: string
  records: table
  prs: table
  default: oneof<string, nothing>
]: nothing -> table {
  mut chain = []
  mut seen = []
  mut current = $branch
  loop {
    if ($current in $seen) {
      error make --unspanned {
        msg: $"Base chain for '($branch)' cycles at '($current)'."
        code: "workspace::base_chain_cycle"
        help: "Point one branch at a different base with `workspace branch base <ref>`."
      }
    }
    if ($chain | length) >= $CHAIN_DEPTH_LIMIT {
      error make --unspanned {
        msg: $"Base chain for '($branch)' is deeper than ($CHAIN_DEPTH_LIMIT) links."
        code: "workspace::base_chain_too_deep"
        help: "Inspect the chain with `workspace branch base`, then shorten it with `workspace branch base <ref>`."
      }
    }
    $seen = ($seen | append $current)
    let resolved = (resolve-base $repo $current $records $prs $default)
    if $resolved.base == null { break }
    $chain = ($chain | append {
      branch: $current
      base: $resolved.base
      sha: $resolved.sha
      source: $resolved.source
    })
    if $resolved.base == $default { break }
    if not (local-branch-exists $repo $resolved.base) { break }
    $current = $resolved.base
  }
  $chain
}

def upstream-divergence [repo: path]: nothing -> record {
  let counts = (^git -C $repo rev-list --count --left-right "@{upstream}...HEAD" | complete)
  if $counts.exit_code != 0 {
    return { ahead: null, behind: null }
  }
  let pair = ($counts.stdout | str trim | split row --regex '\s+')
  { ahead: ($pair | get 1 | into int), behind: ($pair | get 0 | into int) }
}

const PR_FIELDS = "number,url,state,isDraft,reviewDecision,mergeable,statusCheckRollup"

def branch-pr [repo: path, upstream: bool]: nothing -> oneof<record, nothing> {
  if (not $upstream) or (not (tool-installed "gh")) {
    return null
  }
  let out = (do { cd $repo; ^gh pr view --json $PR_FIELDS } | complete)
  if $out.exit_code != 0 {
    return null
  }
  $out.stdout | from json
}

# A check run carries `conclusion` once finished. A commit status carries
# `state`.
def check-verdict [entry: record]: nothing -> string {
  let conclusion = ($entry.conclusion? | default "")
  if ($conclusion | is-not-empty) {
    return (match $conclusion {
      "SUCCESS" | "NEUTRAL" | "SKIPPED" => "passing"
      "FAILURE" | "TIMED_OUT" | "CANCELLED" | "ACTION_REQUIRED" | "STARTUP_FAILURE" => "failing"
      _ => "pending"
    })
  }
  match ($entry.state? | default "") {
    "SUCCESS" => "passing"
    "FAILURE" | "ERROR" => "failing"
    _ => "pending"
  }
}

def checks-state [rollup: list]: nothing -> oneof<string, nothing> {
  if ($rollup | is-empty) { return null }
  let verdicts = ($rollup | each {|entry| check-verdict $entry })
  match $verdicts {
    _ if "failing" in $verdicts => "failing"
    _ if "pending" in $verdicts => "pending"
    _ => "passing"
  }
}

# Only the first gate reports: it is what has to change before the PR merges.
def pr-tag [pr: record]: nothing -> record {
  let checks = (checks-state ($pr.statusCheckRollup? | default []))
  let review = ($pr.reviewDecision? | default "")
  match $pr {
    _ if $pr.state == "MERGED" => { label: "merged", paint: (ansi purple) }
    _ if $pr.state == "CLOSED" => { label: "closed", paint: (ansi red) }
    _ if $pr.isDraft => { label: "draft", paint: (ansi dark_gray) }
    _ if $review == "CHANGES_REQUESTED" => { label: "changes requested", paint: (ansi red) }
    _ if $checks == "failing" => { label: "checks failing", paint: (ansi red) }
    _ if $pr.mergeable? == "CONFLICTING" => { label: "conflicts", paint: (ansi red) }
    _ if $checks == "pending" => { label: "checks running", paint: (ansi yellow) }
    _ if $review == "APPROVED" => { label: "approved", paint: (ansi green) }
    _ => { label: "in review", paint: (ansi blue) }
  }
}

def pr-link [pr: oneof<record, nothing>]: nothing -> any {
  if $pr == null { return null }
  let tag = (pr-tag $pr)
  $pr.url | ansi link --text $"($tag.paint)#($pr.number) ($tag.label)(ansi reset)"
}

# A detached HEAD reports synced. Its branch name already says detached.
def upstream-state [repo: path, branch: string, divergence: record]: nothing -> string {
  if $divergence.ahead != null {
    return (if ($divergence.ahead > 0) or ($divergence.behind > 0) {
      "out-of-sync"
    } else {
      "synced"
    })
  }
  if ($branch | is-empty) { return "synced" }
  # A configured remote with no tracking branch means it was deleted.
  let configured = (^git -C $repo config --get $"branch.($branch).remote" | complete)
  if $configured.exit_code == 0 { "gone" } else { "unpushed" }
}

def mark-branch [branch: string, state: string]: nothing -> string {
  match $state {
    "out-of-sync" => $"(ansi yellow)($branch)(ansi reset)"
    "unpushed" => $"(ansi dark_gray)($branch)(ansi reset)"
    "gone" => $"(ansi attr_strike)(ansi red)($branch)(ansi reset)"
    _ => $branch
  }
}

export def repo-summary [repo: path]: nothing -> record {
  let current = (^git -C $repo branch --show-current | str trim)
  let branch = if ($current | is-empty) {
    let sha = (^git -C $repo rev-parse --short HEAD | str trim)
    $"detached@($sha)"
  } else {
    $current
  }
  let porcelain = (^git -C $repo status --porcelain)
  let divergence = (upstream-divergence $repo)
  let pr = (branch-pr $repo ($divergence.ahead != null))
  {
    name: ($repo | path basename)
    branch: (mark-branch $branch (upstream-state $repo $current $divergence))
    status: (if ($porcelain | str trim | is-empty) { "clean" } else { "dirty" })
    ...$divergence
    pr: (pr-link $pr)
  }
}

export def repo-summaries [name: string]: nothing -> table {
  workspace-repos $name | par-each --keep-order {|r| repo-summary $r }
}

export def workspace-entry-sizes [name: string]: nothing -> table {
  let dir = (workspace-dir $name)
  let home = ($name == (workspace-home))
  # The home workspace is itself the repo, and it contains the workspaces root.
  let inputs = if $home { [$dir] } else { ls --all $dir | get name }
  let ignore = if $home {
    [--ignore-dirs (workbench-config).workspaces-root]
  } else {
    []
  }
  let rows = match ($inputs | length) {
    # `dua` with no inputs measures the cwd.
    0 => []
    _ => (dua-rows ...$ignore ...$inputs)
  }
  match ($inputs | length) {
    # `dua` lists the children of a lone directory input, not the input.
    1 => [{ path: $inputs.0 size: (sum-sizes $rows) }]
    _ => $rows
  }
}

# `math sum` rejects an empty list, as from an empty workspace.
export def sum-sizes [rows: table]: nothing -> filesize {
  match $rows {
    [] => 0b
    _ => ($rows | get size | math sum)
  }
}

def dua-rows [...args: string]: nothing -> table {
  ^dua aggregate --format bytes --no-total --no-sort ...$args
  | complete
  | get stdout
  | lines
  | parse --regex '^\s*(?<bytes>\d+) b (?<path>.+)$'
  | each {|row| { path: $row.path size: ($row.bytes | into filesize) } }
}

def workspace-usage [names: list<string>]: nothing -> record {
  $names
  | par-each {|n| { $n: (workspace-entry-sizes $n) } }
  | reduce --fold {} {|it, acc| $acc | merge $it }
}

def usage-total [entries?: table]: nothing -> oneof<filesize, nothing> {
  match $entries {
    null => null
    _ => (sum-sizes $entries)
  }
}

def size-suffix [size?: filesize]: nothing -> string {
  match $size {
    null => ""
    _ => $" (ansi dark_gray)\(($size)\)(ansi reset)"
  }
}

def match-workspaces [query: string, pool: list<string>]: nothing -> list<string> {
  if $query in $pool {
    [$query]
  } else {
    $pool | where {|n| $n | str contains --ignore-case $query }
  }
}

def print-workspace-contents [
  name: string
  usage?: table
]: nothing -> nothing {
  let dir = (workspace-dir $name)
  let session = (session-line (workspace-entry $name))
  if not (removable-workspace $name) {
    print $"  (ansi cyan)($name)(ansi reset)(size-suffix (usage-total $usage)) (ansi yellow)[Only the Zellij session will be removed](ansi reset)"
    if $session != null { print $session }
    return
  }
  let repos = (repo-summaries $name)
  let dirty = ($repos | where status == "dirty" | length)
  let unpushed = ($repos | where ($it.ahead | default 0) > 0 | length)
  let note = ([
    (if $dirty > 0 { $"($dirty) dirty repo\(s\)" })
    (if $unpushed > 0 { $"($unpushed) repo\(s\) with unpushed commits" })
  ] | compact | if ($in | is-empty) {
    ""
  } else {
    $" (ansi red)[($in | str join '; ')](ansi reset)"
  })
  print $"  (ansi cyan)($name)(ansi reset)(size-suffix (usage-total $usage))($note)"
  if $session != null { print $session }
  let entries = (ls --all $dir | sort-by name)
  if ($entries | is-empty) {
    print $"    (ansi dark_gray)\(empty\)(ansi reset)"
    return
  }
  for entry in $entries {
    let base = ($entry.name | path basename)
    let repo = ($repos | where name == $base | get 0?)
    let detail = if $repo != null {
      let ahead = (if ($repo.ahead | default 0) > 0 { $", ahead ($repo.ahead)" } else { "" })
      $" (ansi dark_gray)[($repo.branch)(ansi dark_gray), ($repo.status)($ahead)](ansi reset)"
    } else {
      ""
    }
    let size = ($usage | default [] | where path == $entry.name | get 0?.size)
    print $"    ($base)(size-suffix $size)($detail)"
  }
}

# An exact name or a unique substring resolves without a picker. A query that
# matches nothing opens the picker over everything.
export def select-workspaces [
  query?: string                        # Name or partial; omit to pick from all
  --multi (-m)                          # Allow selecting several; off → single
  --confirm                             # Require a yes/no gate after selection
  --list-contents                       # Print each selection's contents first
  --color-state                         # Color picker entries by their Zellij session state
  --show-size                           # Show each workspace's size after its name
  --prompt (-p): string = "Workspace:"  # Picker title + confirm/contents header
]: nothing -> list<string> {
  let all = (workspace-names | sort --ignore-case)
  if ($all | is-empty) {
    error make --unspanned {
      msg: "No workspaces found."
      code: "workspace::no_workspaces"
      help: "Create one with `workspace new <name> [<repo>...]`."
    }
  }

  let matches = if $query == null { $all } else { match-workspaces $query $all }
  let candidates = if ($matches | is-empty) { $all } else { $matches }
  let direct = ($query != null) and (($matches | length) == 1)

  let usage = if $show_size and (tool-installed "dua") {
    workspace-usage $candidates
  } else {
    {}
  }

  let selection = if $direct {
    $matches
  } else {
    let home = (workspace-home)
    let entries = (if $color_state { session-entries | where workspace != null } else { [] })
    let items = ($candidates | each {|n|
      let label = if $color_state {
        entry-label ($entries | where name == $n | first) $home
      } else {
        $n
      }
      { name: $n, label: $"($label)(size-suffix (usage-total ($usage | get --optional $n)))" }
    })
    let disp = {|it| $it.label }
    if $multi {
      $items | input list --multi --fuzzy --display $disp $prompt | default [] | each {|it| $it.name }
    } else {
      let one = ($items | input list --fuzzy --display $disp $prompt)
      if $one == null { [] } else { [$one.name] }
    }
  }

  if ($selection | is-empty) {
    return []
  }

  if $list_contents {
    print $prompt
    for name in $selection {
      print-workspace-contents $name ($usage | get --optional $name)
    }
  } else if $confirm {
    print $prompt
    for name in $selection {
      print $"  ($name)(size-suffix (usage-total ($usage | get --optional $name)))"
    }
  }

  if $confirm {
    if not (confirm-prompt "Confirm?") {
      print "Aborted."
      return []
    }
  }

  $selection
}

export def select-workspace [choose: bool]: nothing -> string {
  if $choose {
    let sel = (select-workspaces --prompt "Workspace:")
    if ($sel | is-empty) {
      error make --unspanned {
        msg: "Nothing selected."
        code: "workspace::nothing_selected"
      }
    }
    $sel | first
  } else {
    let inferred = (try-infer-workspace)
    if $inferred == null {
      error make --unspanned {
        msg: "Not inside a workspace."
        code: "workspace::not_in_workspace"
        help: "cd into one with `workspace enter`, or pass --choose to pick one."
      }
    }
    $inferred
  }
}

# Picks `session-entries` rows, so a workspace and an orphan session of the same
# name stay distinct. Matching follows `select-workspaces`.
export def select-sessions [
  query?: string                      # Name or partial; omit to pick from all
  --multi (-m)                        # Allow selecting several; off → single
  --active-only                       # Offer only entries with an active Zellij session
  --prompt (-p): string = "Session:"  # Picker title
]: nothing -> table {
  let every = (session-entries)
  let pool = if $active_only { $every | where state == "active" } else { $every }
  if ($pool | is-empty) {
    if $active_only {
      error make --unspanned {
        msg: "No active Zellij sessions."
        code: "workspace::no_active_sessions"
      }
    }
    error make --unspanned {
      msg: "No workspaces or Zellij sessions found."
      code: "workspace::no_workspaces"
    }
  }

  let matches = if $query == null {
    []
  } else if $query in ($pool | get name) {
    $pool | where name == $query
  } else {
    $pool | where {|e| $e.name | str contains --ignore-case $query }
  }
  if ($matches | length) == 1 {
    return $matches
  }

  let home = (workspace-home)
  let items = (if ($matches | is-empty) { $pool } else { $matches }
    | insert label {|e| entry-label $e $home })
  let disp = {|it| $it.label }
  let picked = if $multi {
    $items | input list --multi --fuzzy --display $disp $prompt | default []
  } else {
    let one = ($items | input list --fuzzy --display $disp $prompt)
    if $one == null { [] } else { [$one] }
  }
  $picked | reject --optional label
}

# A `session-entries` row: the current workspace's, or a picked one.
export def select-zellij-target [choose: bool]: nothing -> record {
  if not $choose {
    let name = (select-workspace false)
    return (workspace-entry $name)
  }
  let picked = (select-sessions)
  if ($picked | is-empty) {
    error make --unspanned {
      msg: "Nothing selected."
      code: "workspace::nothing_selected"
    }
  }
  $picked | first
}

export def target-repos [
  choose: bool
  only: oneof<string, nothing>
]: nothing -> list<path> {
  let all = (workspace-repos (select-workspace $choose))
  if ($all | is-empty) {
    error make --unspanned {
      msg: "No git repos found in this workspace."
      code: "workspace::no_repos"
      help: "Clone one with `workspace clone <repo>`."
    }
  }
  if $only == null { return $all }
  let hit = ($all | where {|r| ($r | path basename) == $only })
  if ($hit | is-empty) {
    let names = ($all | each {|r| $r | path basename } | str join ", ")
    error make --unspanned {
      msg: $"No repo '($only)' in this workspace."
      code: "workspace::unknown_repo"
      help: $"Available: ($names)."
    }
  }
  $hit
}
