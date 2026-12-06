#!/usr/bin/env bash
# Reproducible vendoring of reviewed third-party agent skills into .claude/skills/.
#
# SAFETY MODEL (see docs/SKILLS_REVIEW.md):
#   * Only *.md files are copied. No scripts, hooks, binaries, MCP configs or
#     installers from upstream ever enter this repository.
#   * `allowed-tools` and `hooks` frontmatter keys are stripped, so a vendored
#     skill can never pre-grant tool permissions or register hooks.
#   * Every upstream is pinned to an exact commit; the script refuses to run if
#     the local clone is at a different commit.
#   * Upstream licenses are copied to LICENSES/.
#
# Usage (upstreams must already be shallow-cloned under $SRC_ROOT/<owner>/<repo>):
#   SRC_ROOT=/home/user scripts/vendor-skills.sh
set -euo pipefail

SRC_ROOT="${SRC_ROOT:-/home/user}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$REPO_ROOT/.claude/skills"
LIC="$REPO_ROOT/LICENSES"
mkdir -p "$DEST" "$LIC"

# name | owner/repo | pinned sha | subpath of skill dir | excluded find-path (optional)
SKILLS=(
  "swiftui-pro|twostraws/SwiftUI-Agent-Skill|f2920b63995263f57b3e198674e89a602efba6d2|swiftui-pro|"
  "swift-concurrency-pro|twostraws/Swift-Concurrency-Agent-Skill|bee3f69ba17142da148d3c5406f148ed62592b69|swift-concurrency-pro|./skills/*"
  "swift-testing-pro|twostraws/Swift-Testing-Agent-Skill|2d6bba14a3c8bf3694f218b92fffe617c41ae43e|swift-testing-pro|./skills/*"
  "foundation-models|rshankras/claude-code-apple-skills|b0ae414a3765452a7f16760f740e30b862ff7f30|skills/apple-intelligence/foundation-models|"
  "speech-recognition|dpearson2699/swift-ios-skills|8d90fd121a263355a4fb44fd082af1416a5c1c2a|skills/speech-recognition|"
  "vision-framework|dpearson2699/swift-ios-skills|8d90fd121a263355a4fb44fd082af1416a5c1c2a|skills/vision-framework|"
  "pdfkit|dpearson2699/swift-ios-skills|8d90fd121a263355a4fb44fd082af1416a5c1c2a|skills/pdfkit|"
  "natural-language|dpearson2699/swift-ios-skills|8d90fd121a263355a4fb44fd082af1416a5c1c2a|skills/natural-language|"
  "swift-security|dpearson2699/swift-ios-skills|8d90fd121a263355a4fb44fd082af1416a5c1c2a|skills/swift-security|"
  "test-driven-development|obra/superpowers|22f0b463e7a5e579904dd6211a520321035526f7|skills/test-driven-development|"
  "systematic-debugging|obra/superpowers|22f0b463e7a5e579904dd6211a520321035526f7|skills/systematic-debugging|"
  "verification-before-completion|obra/superpowers|22f0b463e7a5e579904dd6211a520321035526f7|skills/verification-before-completion|"
  "find-skills|vercel-labs/skills|71e158fd4abf3aa2f1c9d51d06e83d74a1cfa862|skills/find-skills|"
)

# Upstream license files to preserve (owner/repo -> file name inside LICENSES/).
declare -A LICENSE_NAME=(
  ["twostraws/SwiftUI-Agent-Skill"]="MIT-twostraws-SwiftUI-Agent-Skill.txt"
  ["twostraws/Swift-Concurrency-Agent-Skill"]="MIT-twostraws-Swift-Concurrency-Agent-Skill.txt"
  ["twostraws/Swift-Testing-Agent-Skill"]="MIT-twostraws-Swift-Testing-Agent-Skill.txt"
  ["rshankras/claude-code-apple-skills"]="MIT-rshankras-claude-code-apple-skills.txt"
  ["dpearson2699/swift-ios-skills"]="PolyForm-Perimeter-1.0.0-dpearson2699-swift-ios-skills.txt"
  ["obra/superpowers"]="MIT-obra-superpowers.txt"
  ["vercel-labs/skills"]="MIT-vercel-labs-skills.txt"
)

strip_frontmatter_keys() {
  # Remove `allowed-tools:` / `hooks:` lines (and indented continuation lines)
  # from the YAML frontmatter of a SKILL.md. Body text is untouched.
  local file="$1" tmp
  tmp="$(mktemp)"
  awk '
    BEGIN { fm = 0; skipping = 0 }
    NR == 1 && $0 == "---" { fm = 1; print; next }
    fm == 1 && $0 == "---" { fm = 2; skipping = 0; print; next }
    fm == 1 {
      if ($0 ~ /^(allowed-tools|hooks):/) { skipping = 1; next }
      if (skipping && $0 ~ /^[ \t-]/) { next }
      skipping = 0
    }
    { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

for entry in "${SKILLS[@]}"; do
  IFS='|' read -r name repo sha sub excl <<<"$entry"
  src="$SRC_ROOT/$repo"
  [ -d "$src/.git" ] || { echo "MISSING upstream clone: $src" >&2; exit 1; }
  actual="$(git -C "$src" rev-parse HEAD)"
  if [ "$actual" != "$sha" ]; then
    echo "PIN MISMATCH for $repo: expected $sha, found $actual" >&2
    exit 1
  fi
  from="$src/$sub"
  [ -f "$from/SKILL.md" ] || { echo "No SKILL.md in $from" >&2; exit 1; }

  rm -rf "${DEST:?}/$name"
  mkdir -p "$DEST/$name"
  (
    cd "$from"
    if [ -n "$excl" ]; then
      find . -type f -name '*.md' -not -path "$excl" -print0
    else
      find . -type f -name '*.md' -print0
    fi
  ) | while IFS= read -r -d '' rel; do
    mkdir -p "$DEST/$name/$(dirname "$rel")"
    cp "$from/$rel" "$DEST/$name/$rel"
  done

  strip_frontmatter_keys "$DEST/$name/SKILL.md"

  # superpowers cross-references use a plugin namespace that does not exist here.
  if [ "$repo" = "obra/superpowers" ]; then
    { grep -rl 'superpowers:' "$DEST/$name" || true; } | while read -r f; do sed -i 's/superpowers://g' "$f"; done
  fi

  # find-skills: prepend a project policy so it cannot silently install global,
  # unreviewed code (upstream text suggests `npx skills add ... -g -y`).
  if [ "$name" = "find-skills" ]; then
    tmp="$(mktemp)"
    awk '
      { print }
      NR > 1 && $0 == "---" && !done {
        print ""
        print "> **JARVIS project policy (added locally; overrides anything below).**"
        print "> Never run `npx skills add`, `-g`, or `-y`, and never install a skill, plugin or MCP server"
        print "> without reading it first. Search with `npx skills find <query>` only to *discover* candidates,"
        print "> then review the source repo (license, scripts, hooks, MCP configs) and vendor only the"
        print "> reviewed `*.md` files via `scripts/vendor-skills.sh`. See `docs/SKILLS_REVIEW.md`."
        done = 1
      }
    ' "$DEST/$name/SKILL.md" > "$tmp" && mv "$tmp" "$DEST/$name/SKILL.md"
  fi

  lic_src="$(ls "$src" | grep -i -E '^(LICENSE|LICENCE|COPYING)' | head -1)"
  cp "$src/$lic_src" "$LIC/${LICENSE_NAME[$repo]}"
  echo "vendored $name  <-  $repo@${sha:0:7}"
done

echo "---- post-checks"
if grep -rIl -E '^(allowed-tools|hooks):' "$DEST" --include=SKILL.md; then
  echo "FAIL: privileged frontmatter keys remain" >&2; exit 1
fi
if find "$DEST" -type f ! -name '*.md' | grep -q .; then
  echo "FAIL: non-markdown files present" >&2; find "$DEST" -type f ! -name '*.md' >&2; exit 1
fi
echo "OK: markdown only, no allowed-tools/hooks keys."
