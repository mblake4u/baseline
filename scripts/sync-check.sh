#!/usr/bin/env bash
# sync-check.sh: SessionStart hook reporting drift between the template and
# its instances (see "Template and Instances" in CLAUDE.md).
#
# Instance (has an `upstream` remote): upstream commits not yet merged, shared
# template files that differ from upstream, and template candidates in
# wiki/log.md with no matching `upstreamed:` entry.
# Template (no `upstream` remote): candidates waiting in the instances listed,
# one absolute path per line, in the untracked .claude/instances.local.
#
# Prints nothing when all is clean. Never blocks: always exits 0.

set -u
root="${CLAUDE_PROJECT_DIR:-$(pwd)}"
cd "$root" 2>/dev/null || exit 0
git rev-parse --git-dir >/dev/null 2>&1 || exit 0

msgs=()
note=""

# Count `template: <what>` log entries with no `upstreamed: <what>` entry.
pending_candidates() {
  local log="$1/wiki/log.md"
  [ -f "$log" ] || { echo 0; return; }
  awk '
    /^## \[[^]]*\] [a-z-]+ \| template: / {
      t = $0; sub(/^## \[[^]]*\] [a-z-]+ \| template: /, "", t); want[t] = 1; next }
    /^## \[[^]]*\] [a-z-]+ \| upstreamed: / {
      t = $0; sub(/^## \[[^]]*\] [a-z-]+ \| upstreamed: /, "", t)
      sub(/ \(template [^)]*\)$/, "", t); done[t] = 1 }
    END { n = 0; for (k in want) if (!(k in done)) n++; print n }' "$log"
}

if git remote get-url upstream >/dev/null 2>&1; then
  GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=5" \
    timeout 8 git fetch -q upstream >/dev/null 2>&1 \
    || note=" (upstream not reachable; using the last fetched state)"

  if git rev-parse -q --verify upstream/main >/dev/null 2>&1; then
    behind=$(git rev-list --count HEAD..upstream/main 2>/dev/null || echo 0)
    [ "$behind" -gt 0 ] && msgs+=("the template is $behind commit(s) ahead; run: git fetch upstream && git merge upstream/main")

    mb=$(git merge-base HEAD upstream/main 2>/dev/null || true)
    if [ -n "$mb" ]; then
      # Instance-only paths, plus every path the instance marks merge=ours.
      excl=(':(exclude)wiki' ':(exclude)raw' ':(exclude).claude' ':(exclude).gitattributes')
      if [ -f .gitattributes ]; then
        while read -r pat _; do
          [ -n "$pat" ] && excl+=(":(exclude)$pat")
        done < <(grep -E '^[^#].*merge=ours' .gitattributes)
      fi
      # Modified or deleted relative to the last merged template state;
      # files the instance added on its own are not drift.
      changed=$(git diff --name-only --diff-filter=MD "$mb" -- . "${excl[@]}" 2>/dev/null | paste -sd ' ' -)
      [ -n "$changed" ] && msgs+=("shared template file(s) differ from the template: $changed; upstream the change or restore with: git checkout upstream/main -- <file>")
    fi
  fi

  n=$(pending_candidates "$root")
  [ "$n" -gt 0 ] && msgs+=("$n template candidate(s) in wiki/log.md not yet upstreamed")
elif [ -f .claude/instances.local ]; then
  while read -r inst; do
    case "$inst" in ''|'#'*) continue ;; esac
    n=$(pending_candidates "$inst")
    [ "$n" -gt 0 ] && msgs+=("$n template candidate(s) waiting in $inst/wiki/log.md")
  done < .claude/instances.local
fi

[ ${#msgs[@]} -eq 0 ] && exit 0

text="Template sync check: $(printf '%s; ' "${msgs[@]}")"
text="${text%; }${note}"

if command -v python3 >/dev/null 2>&1; then
  TEXT="$text" python3 -I -c '
import json, os
t = os.environ["TEXT"]
print(json.dumps({"systemMessage": t, "hookSpecificOutput": {"hookEventName": "SessionStart",
  "additionalContext": t + " Raise this with the user before other work (CLAUDE.md, Template and Instances)."}}))'
else
  echo "$text"
fi
exit 0
