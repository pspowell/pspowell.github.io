#!/bin/bash
# Removes everything setup-jekyll-cpanel.sh (or the by-hand steps) added.
set -euo pipefail
[ "$(id -u)" -ne 0 ] || [ -n "${ALLOW_ROOT_FOR_TEST:-}" ] || { echo "Don't run this as root."; exit 1; }
S="$HOME/.jekyll-setup"; ROOT="$(readlink -f "$HOME")"
DOMAIN=""; SLUG=""; WEB="$HOME/public_html"; KEEP=""
if [ -s "$S/site.conf" ]; then . "$S/site.conf"; fi
if [ -s "$S/pid" ] && kill -0 "$(cat "$S/pid")" 2>/dev/null; then echo "Setup is still running. Wait for it to finish."; exit 1; fi
if [ -z "$SLUG" ]; then   # set up by hand: find the repo by its publishing script
  for h in "$HOME"/repos/*.git/hooks/post-receive; do
    if grep -q site-build "$h" 2>/dev/null; then SLUG="$(basename "${h%/hooks/post-receive}" .git)"; fi
  done
fi
[ -n "$SLUG" ] || { echo "No Jekyll setup found on this account. Nothing deleted."; exit 1; }
WEB="$(readlink -f "$WEB")"
case "$WEB" in "$ROOT"/?*) ;; *) echo "Unexpected web folder: $WEB. Nothing deleted."; exit 1 ;; esac

# Never touch folders that belong to other domains on this account.
if command -v uapi >/dev/null; then
  while read -r p; do
    p="$(readlink -f "$p" || true)"
    case "$p" in "$WEB"/?*) p="${p#$WEB/}"; KEEP="$KEEP ${p%%/*}" ;; esac
  done < <(uapi DomainInfo domains_data 2>/dev/null | sed -n "s/^[[:space:]-]*documentroot:[[:space:]]*//p")
fi
skip=(! -name .well-known ! -name cgi-bin)
for k in $KEEP; do skip+=(! -name "$k"); done

things=("$S" "$HOME/.jekyll-env" "$HOME/repos/$SLUG.git" "$HOME/repos/$SLUG.live"
  "$HOME/repos/$SLUG.lock" "$HOME/sites/$SLUG" "$HOME/.htpasswds/$SLUG-preview"
  "$HOME/jekyll-install.log" "$HOME/jekyll-test" "$HOME/setup-jekyll-cpanel.sh")
for g in "$HOME"/.gems[0-9]*; do things+=("$g"); done
if grep -q 'everyday commands for the website' "$HOME/bin/site" 2>/dev/null; then things+=("$HOME/bin/site"); fi

echo "Account: $(id -un)     Site: ${DOMAIN:-$SLUG}"
echo; echo "These will be deleted for good:"
for t in "${things[@]}"; do if [ -e "$t" ]; then echo "  $t"; fi; done
echo; echo "And these, from the live site in $WEB:"
find "$WEB" -mindepth 1 -maxdepth 1 "${skip[@]}" -printf '  %f\n' | sort
if [ -n "${KEEP// /}" ]; then echo; echo "Other domains' folders, left alone:$KEEP"; fi
if [ -d "$HOME/site-backups" ]; then echo; echo "Backups in ~/site-backups are kept."; fi
echo; read -r -p "Type DELETE to go ahead: " a
[ "$a" = DELETE ] || { echo "Nothing was deleted."; exit 0; }

find "$WEB" -mindepth 1 -maxdepth 1 "${skip[@]}" -exec rm -rf {} +
for t in "${things[@]}"; do rm -rf "$t"; done
rmdir "$HOME/repos" "$HOME/sites" 2>/dev/null || true
echo; echo "Done. Left in the web folder:"; ls -A "$WEB"
rm -f "$HOME/remove-jekyll.sh" "$HOME/remove-jekyll-cpanel.sh"
