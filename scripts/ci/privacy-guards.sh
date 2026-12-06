#!/usr/bin/env bash
# Enforces CLAUDE.md rule 4 (no network code, no analytics) and the skills policy.
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0

echo "== No networking APIs or URLs in the app target =="
# The only allowed URL is the Apple plist DTD in property-list headers (never fetched at runtime).
hits=$(grep -rnE 'URLSession|NWConnection|NWPathMonitor|NWListener|CFNetwork|WKWebView|SFSafariViewController|URLRequest|https?://' \
  App --include='*.swift' --include='*.plist' --include='*.xcprivacy' --include='*.json' | grep -v 'apple.com/DTDs/PropertyList-1.0.dtd' || true)
if [ -n "$hits" ]; then
  echo "$hits"
  echo "::error::Network-capable API or URL found in App/ (JARVIS must stay offline). Allow-list changes need a decision recorded in docs/PRIVACY.md."
  fail=1
else
  echo "ok"
fi

echo "== No networking APIs in JarvisCore =="
if grep -rnE 'URLSession|NWConnection|URLRequest|https?://' Packages/JarvisCore/Sources ; then
  echo "::error::Network-capable API or URL found in JarvisCore"
  fail=1
else
  echo "ok"
fi

echo "== No third-party dependencies in the app =="
if grep -nE 'url:|from:|exactVersion|branch:' project.yml ; then
  echo "::error::project.yml references a remote package; third-party dependencies need a recorded decision"
  fail=1
else
  echo "ok"
fi

echo "== Vendored skills carry no allowed-tools/hooks frontmatter =="
if grep -rnE '^(allowed-tools|hooks):' .claude/skills --include=SKILL.md ; then
  echo "::error::Vendored skill grants tools or hooks"
  fail=1
else
  echo "ok"
fi

echo "== No secrets committed =="
if git ls-files | grep -E '\.(p8|p12|mobileprovision|cer)$|(^|/)\.env' ; then
  echo "::error::Secret-looking file is tracked"
  fail=1
else
  echo "ok"
fi
exit $fail
