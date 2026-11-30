#!/bin/bash
# PreToolUse hook for Bash. Complements the permissions in
# agents/claude/settings.json, whose Read() denies do not cover shell reads and
# whose Bash() rules only match command prefixes, not pipes or arguments.
#
# Outcomes
#   block: exit 2, the command never runs.
#   ask:   forces a permission prompt, even in auto mode.
#   pass:  exit 0 with no output; settings.json allow/ask/deny rules decide.
#
# Rules, in file order (edit the matching section below to change one)
#   block  recursive force delete, recursive delete at / or ~
#   block  sudo/doas/su, mkfs/diskutil erase/dd to /dev, chmod 777
#   block  curl|wget piped into sh/bash/zsh/python/node/perl/ruby
#   ask    commands naming secret files (.env*, .ssh, keys, cloud creds,
#          .netrc, .npmrc, tfstate, ...) because Read() denies miss cat/grep;
#          .env.example/.sample/.template are exempt
#   ask    keychain dumps, bare env/printenv
#   ask    curl/wget uploading local files; scp/rsync/sftp/nc
#   ask    git push --force / -f / +refspec
#   ask    git push to main/master. Target is resolved against the repo the
#          push runs in: `git -C <dir>`, a leading `cd <dir>`, else cwd
#          (linked worktrees work). Covers explicit refspecs (main,
#          HEAD:master, feat:main, +main, :main, refs/heads/main,
#          --delete origin master), HEAD/@ and bare `git push` (current
#          branch and @{push} upstream), --all/--mirror, and wrappers
#          (/usr/bin/git, command git, git -c k=v, sh -c "git push ...").
#          Unresolvable targets ($VAR, globs, subshells) ask too.
#   ask    git send-pack/http-push, git alias definitions, gh alias set,
#          gh api writes (-X POST/PUT/PATCH/DELETE, -f/-F/--field/--input)
#   block  merging PRs/MRs: gh/glab/hub pr|mr merge, REST .../pulls/N/merge,
#          .../merges, GraphQL mergePullRequest/enablePullRequestAutoMerge/
#          mergeBranch (also mirrored as deny rules in settings.json)
#   ask    git reset --hard, clean -f, checkout/restore ., stash drop/clear,
#          branch -D, filter-branch/filter-repo
#
# Limits: this only sees the command string. Pushes hidden in scripts,
# aliases, Makefiles or variables are invisible, and the regexes are
# heuristics. Real protection for main/master is server-side branch
# protection; this hook is the early warning. Pushes to other branches are
# allowed via `Bash(git push:*)` in settings.json `allow`.
#
# Testing: pipe {"tool_name":"Bash","tool_input":{"command":"..."}} into the
# script; exit 2 = block, JSON with permissionDecision "ask" = ask, else pass.
# Commands that mention a blocked phrase (even inside sed/echo) trip the hook.

if ! input=$(jq -e . 2>&1); then
  echo "Error: Invalid JSON input: $input" >&2
  exit 1
fi

# Only validate Bash commands
[ "$(jq -r '.tool_name // ""' <<<"$input")" = "Bash" ] || exit 0

command=$(jq -r '.tool_input.command // ""' <<<"$input")
[ -n "$command" ] || exit 0

# word boundary before a command name: start, whitespace or ; & | ( `
start='(^|[[:space:];&|(`])'

block() {
  echo "SECURITY BLOCK: $1" >&2
  exit 2
}

ask() {
  jq -n --arg reason "$1" '{hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "ask",
    permissionDecisionReason: $reason
  }}'
  exit 0
}

matches() {
  grep -Eq -- "$1" <<<"$command"
}

# destructive deletes
if matches "${start}rm[[:space:]]+(-[a-zA-Z]*r[a-zA-Z]*f|-[a-zA-Z]*f[a-zA-Z]*r)([^[:alnum:]_]|$)"; then
  block "rm -rf is blocked. Use explicit rm commands with specific file paths."
fi
if matches "${start}rm[[:space:]]+-[a-zA-Z]*r[a-zA-Z]*[[:space:]]+[/~]"; then
  block "Recursive deletion at root/home level is blocked."
fi

# privilege escalation and disk/permission wrecking
if matches "${start}(sudo|doas|su)[[:space:]]"; then
  block "Privilege escalation is blocked. Ask the user to run it."
fi
if matches "${start}(mkfs[.[:alnum:]]*|diskutil[[:space:]]+(erase|partition|zero))|${start}dd[[:space:]].*of=/dev/"; then
  block "Disk formatting or raw device writes are blocked."
fi
if matches "${start}chmod[[:space:]]+(-[a-zA-Z]*R[a-zA-Z]*[[:space:]]+)?0?777"; then
  block "chmod 777 is blocked."
fi

# remote code execution: download piped into an interpreter
if matches "${start}(curl|wget)[[:space:]].*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|fi)?sh([[:space:]]|$)|${start}(curl|wget)[[:space:]].*\|[[:space:]]*(python3?|node|perl|ruby)([[:space:]]|$)"; then
  block "Piping a download into an interpreter is blocked. Download, read, then run."
fi

# secrets: the Read() denies in settings.json do not stop cat/grep/sed/...
# .env.example/.sample/.template are not secrets; .envrc (direnv) often is
secrets='((^|[[:space:]"'"'"'/=<>:])\.env(rc|[.][a-zA-Z0-9_.-]+)?|\.ssh|id_(rsa|ed25519|ecdsa|dsa)|\.pem|\.p12|\.pfx|\.ppk|\.gpg|\.aws/credentials|\.azure/|gcloud/|\.kube/config|\.netrc|\.npmrc|\.pypirc|\.pgpass|\.my\.cnf|\.git-credentials|\.docker/config\.json|\.(bash|zsh)_history|vault_pass|secrets\.(ya?ml|json)|credentials\.json|\.tfstate|\.jks|\.keystore)([[:space:]"'"'"'/;|&)]|$)'
if grep -Eo -- "$secrets" <<<"$command" | grep -Evq '^.?\.env\.(example|sample|template)([^.[:alnum:]_-]|$)'; then
  ask "Command references a secret file."
fi
if matches "${start}security[[:space:]]+(find|dump)-|${start}(printenv|env)([[:space:]]*$|[[:space:]]*\|)"; then
  ask "Command reads the keychain or the full environment."
fi

# exfiltration: uploading local files
if matches "${start}(curl|wget)([[:space:]].*)?([[:space:]](-d|--data[a-z-]*|-F|--form)[[:space:]]*['\"]?[^[:space:]]*@|[[:space:]](-T|--upload-file|--post-file)[[:space:]=])"; then
  ask "Command uploads a local file."
fi
if matches "${start}(scp|rsync|sftp|nc|ncat|netcat)[[:space:]]"; then
  ask "Command transfers data over the network."
fi

# git history loss
if matches "${start}git[[:space:]]+push([[:space:]].*)?([[:space:]]--force([[:space:]]|$)|[[:space:]]-[a-zA-Z]*f([[:space:]]|$)|[[:space:]]\+[^[:space:]]+)"; then
  ask "Force push rewrites remote history."
fi
# pushes are allowed anywhere except main/master. Resolved against the repo the
# push runs in (git -C <dir>, a leading cd <dir>, else cwd; worktree-safe). Also
# matches /usr/bin/git, git -c k=v, quoted or sh -c wrapped pushes. Anything
# unresolvable (globs, $vars, subshells) asks. Not airtight: scripts and
# aliases hide pushes from the command string, so protect branches server-side too.
git_push_re='(^|[^[:alnum:]_.-])git([[:space:]]+(-[Cc][[:space:]]+[^[:space:]]+|--?[a-zA-Z-]+(=[^[:space:]]+)?))*[[:space:]]+push([[:space:]][^;&|]*)?'
cd_re='(^|[;&|[:space:]])cd[[:space:]]+([^[:space:];&|]+)'
while IFS= read -r segment; do
  [ -n "$segment" ] || continue
  before=${segment%%[[:space:]]push*}
  args=${segment#*[[:space:]]push}
  dir=.
  if [[ $before =~ [[:space:]]-C[[:space:]]+([^[:space:]]+) ]]; then
    dir=${BASH_REMATCH[1]}
  elif [[ $command =~ $cd_re ]]; then
    dir=${BASH_REMATCH[2]}
  fi
  dir=${dir//[\"\']/}
  dir=${dir/#\~/$HOME}
  positional=()
  skip=0
  args=${args//[\"\']/}
  for arg in $args; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$arg" in
      --all|--mirror) ask "Push of all refs includes main/master." ;;
      -o|--push-option|--repo|--receive-pack|--exec) skip=1 ;;
      -*) ;;
      *) positional+=("$arg") ;;
    esac
  done
  current=$(git -C "$dir" branch --show-current 2>/dev/null)
  targets=("${positional[@]:1}")
  if [ "${#targets[@]}" -eq 0 ]; then
    upstream=$(git -C "$dir" rev-parse --abbrev-ref '@{push}' 2>/dev/null)
    targets=("${upstream#*/}" "$current")
  fi
  for target in "${targets[@]}"; do
    case "$target" in
      *[*?\$\`\(]*) ask "Push target cannot be resolved statically." ;;
    esac
    dst=${target##*:}
    dst=${dst#+}
    dst=${dst#refs/heads/}
    case "$dst" in
      ''|HEAD|@) dst=$current ;;
    esac
    case "$dst" in
      main|master) ask "Push to main/master needs confirmation." ;;
    esac
  done
done < <(grep -Eo -- "$git_push_re" <<<"$command")

# merging PRs/MRs: blocked outright, by CLI, REST path or GraphQL mutation
if matches "${start}(gh|glab|hub)([[:space:]]+[^;&|]*)?[[:space:]](pr|mr|pull-request)[[:space:]]+merge"; then
  block "Merging PRs is blocked. Ask the user to merge."
fi
if matches "(pulls|merge_requests)/[^[:space:]]*/merge|/merges([[:space:]\"'?]|$)|mergePullRequest|enablePullRequestAutoMerge|mergeBranch"; then
  block "Merging via the API is blocked. Ask the user to merge."
fi
if matches "${start}gh[[:space:]]+alias[[:space:]]+(set|import)"; then
  ask "gh aliases can hide a merge."
fi

# other ways to move remote refs
if matches "${start}git[[:space:]]+(send-pack|http-push)|${start}git[[:space:]]+config[[:space:]].*alias\\.|git[[:space:]]+-c[[:space:]]+alias\\."; then
  ask "Command can update or merge main/master, or defines a git alias."
fi
if matches "${start}gh[[:space:]]+api[[:space:]].*([[:space:]](-X|--method)[[:space:]=]*(POST|PUT|PATCH|DELETE)|[[:space:]](-f|-F|--field|--raw-field|--input)[[:space:]])"; then
  ask "gh api write can change refs or merge into main/master."
fi

if matches "${start}git[[:space:]]+(reset[[:space:]]+--hard|clean[[:space:]]+-[a-zA-Z]*f|checkout[[:space:]]+(--[[:space:]]+)?\.([[:space:]]|$)|restore[[:space:]]+(--[a-z]+[[:space:]]+)*\.([[:space:]]|$)|stash[[:space:]]+(drop|clear)|branch[[:space:]]+-D|filter-branch|filter-repo)"; then
  ask "Command discards uncommitted work or rewrites history."
fi

exit 0
