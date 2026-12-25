#!/bin/bash
# setup-jekyll-cpanel.sh: puts a Jekyll site, its Git repo and push-to-publish on
# a cPanel hosting account. No GitHub needed.
#
# Run it ON THE SERVER, in cPanel's Terminal or over SSH:
#   bash setup-jekyll-cpanel.sh            ask a few questions, then run unattended
#   bash setup-jekyll-cpanel.sh --status   show how a run is going, or how it ended
#
# Safe to run again: anything already done is skipped. The live site is changed
# only if you say yes to going live, and only after a test build has worked.
# Written for the old bash (4.2) that many hosting servers still have.
set -Eeuo pipefail
umask 022

STATE="$HOME/.jekyll-setup"
CONF="$STATE/site.conf"
LOG="$STATE/setup.log"
DETAIL="$STATE/detail.log"
ENVFILE="$HOME/.jekyll-env"
ALT_ROOT="${ALT_ROOT:-/opt/alt}"

# Versions known to work together on an old server (glibc 2.17, gcc 4.8).
V_JEKYLL=4.4.1 V_THEME=4.28.1 V_BIGDECIMAL=3.1.9 V_FFI=1.17.4
V_EVENTMACHINE=1.2.7 V_SASSCONV=2.2.0 V_SASSC=2.4.0

say()  { printf '\n== %s\n' "$*"; }
note() { printf '   %s\n' "$*"; }
die()  { printf '\nSTOPPED: %s\n' "$*"; exit 1; }

# ---------------------------------------------------------------- interview ---
ask() {   # ask VARNAME "question" "default"
  local reply
  if [ -n "$3" ]; then read -r -p "$2 [$3]: " reply; else read -r -p "$2: " reply; fi
  printf -v "$1" '%s' "${reply:-$3}"
}
choose() {   # choose VARNAME "question" default "key=label" ...
  local var="$1" question="$2" def="$3" i=0 opt reply defnum=1; shift 3
  echo; echo "$question"
  for opt in "$@"; do
    i=$((i+1)); if [ "${opt%%=*}" = "$def" ]; then defnum=$i; fi
    echo "  $i) ${opt#*=}"
  done
  while :; do
    read -r -p "Number [$defnum]: " reply; reply="${reply:-$defnum}"
    case "$reply" in *[!0-9]*|'') ;; *)
      if [ "$reply" -ge 1 ] && [ "$reply" -le $# ]; then
        opt="${!reply}"; printf -v "$var" '%s' "${opt%%=*}"; return
      fi ;; esac
    echo "Please type a number from 1 to $#."
  done
}
uapi_values() {   # uapi_values KEY MODULE FUNCTION [args]: matching values, one per line
  local key="$1"; shift
  command -v uapi >/dev/null 2>&1 || return 0
  uapi "$@" 2>/dev/null | sed -n "s/^[[:space:]-]*$key:[[:space:]]*//p" | tr -d "\"'" || true
}
web_contents() { find "$WEB" -mindepth 1 -maxdepth 1 ! -name .well-known ! -name cgi-bin -printf '%f\n' 2>/dev/null | sort; }

interview() {
  [ -t 0 ] || die "Run this in a terminal, so it can ask you a few questions."
  [ -f "$0" ] || die "Save the script to a file first, then run: bash setup-jekyll-cpanel.sh"
  echo "This sets up a Jekyll website on this hosting account ($(id -un))."
  echo "It asks a few questions first. Nothing changes until you say yes at the end."
  echo

  local guess root p rel hash p1 p2 go
  guess="$(uapi_values main_domain DomainInfo list_domains | head -1)"
  while :; do
    ask DOMAIN "1. Domain name, without www" "$guess"
    DOMAIN="$(printf '%s' "$DOMAIN" | tr 'A-Z' 'a-z' | sed 's#^https\{0,1\}://##; s#/.*##; s#^www\.##')"
    if grep -Eq '^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$' <<< "$DOMAIN"; then break; fi
    echo "   That doesn't look like a domain. Example: example.com"
  done
  SLUG="$(printf '%s' "${DOMAIN%.*}" | tr -c 'a-z0-9' '-')"

  WEB="$(uapi_values documentroot DomainInfo single_domain_data "domain=$DOMAIN" | head -1)"
  WEB="${WEB:-$HOME/public_html}"
  root="$(readlink -f "$HOME")"; WEB="$(readlink -f "$WEB" || true)"
  case "$WEB" in "$root"/?*) ;; *) die "Couldn't find a web folder for $DOMAIN in this account." ;; esac
  [ -d "$WEB" ] || die "The web folder $WEB doesn't exist."

  # Other domains' folders can sit inside this one. They must never be touched.
  KEEP=""
  while read -r p; do
    [ -n "$p" ] || continue
    p="$(readlink -f "$p" || true)"
    case "$p" in "$WEB"/?*) rel="${p#$WEB/}"; KEEP="$KEEP ${rel%%/*}" ;; esac
  done <<< "$(uapi_values documentroot DomainInfo domains_data)"
  KEEP="$(printf '%s\n' $KEEP | sort -u | tr '\n' ' ')"

  ask TITLE "2. Site title" "$DOMAIN"
  choose MAIN "3. Which should be the main address?" bare "bare=https://$DOMAIN" "www=https://www.$DOMAIN"
  if [ "$MAIN" = www ]; then MAIN="www.$DOMAIN"; OTHER="$DOMAIN"; else MAIN="$DOMAIN"; OTHER="www.$DOMAIN"; fi
  choose MODE "4. Where will you edit the site?" server \
    "server=Here on the server, in a browser" "pc=On a PC, with a preview there"

  PREVIEW_HASH=""
  if [ "$MODE" = server ]; then
    echo; echo "The private preview at https://$MAIN/preview/ needs its own password."
    echo "The user name will be: preview"
    while :; do
      read -r -s -p "Choose a password (8 or more characters): " p1; echo
      [ "${#p1}" -ge 8 ] || { echo "Too short."; continue; }
      read -r -s -p "Type it again: " p2; echo
      if [ "$p1" = "$p2" ]; then break; fi; echo "Those didn't match."
    done
    hash="$(printf '%s\n' "$p1" | openssl passwd -apr1 -stdin)"; PREVIEW_HASH="$hash"; p1=""; p2=""
  fi

  choose LIVE "5. When everything is ready, should the site go live?" yes \
    "yes=Yes, publish it" "no=No, stop at a dry run"
  OLD=none
  if [ "$LIVE" = yes ] && [ -n "$(web_contents)" ]; then
    echo; echo "The web folder already has these in it:"; web_contents | sed 's/^/   /'
    if [ -n "${KEEP// /}" ]; then echo "These belong to your other domains and will be left alone: $KEEP"; fi
    if [ -e "$WEB/wp-config.php" ]; then
      echo "This looks like a WordPress site. Its pages are in a database, which this"
      echo "script does NOT save. Export the database in cPanel first if you want it."
    fi
    choose OLD "6. Going live replaces them. What should happen to the old files?" copy \
      "copy=Save a copy first" "delete=Delete them, no copy" "stop=Stop now, change nothing"
    if [ "$OLD" = stop ]; then echo "Nothing was changed."; exit 0; fi
  fi

  echo; echo "----------------------------------------------"
  echo "Site:       $TITLE"
  echo "Address:    https://$MAIN"
  echo "Web folder: $WEB"
  echo "Editing:    $([ "$MODE" = server ] && echo 'on the server' || echo 'on a PC')"
  echo "Go live:    $LIVE$([ "$OLD" = copy ] && echo ' (old files copied first)'; [ "$OLD" = delete ] && echo ' (old files DELETED, no copy)' || true)"
  echo "----------------------------------------------"
  ask go "Type yes to start" ""
  [ "$go" = yes ] || { echo "Nothing was changed."; exit 0; }

  mkdir -p "$STATE"; chmod 700 "$STATE"
  ( umask 077
    for p in DOMAIN SLUG WEB KEEP TITLE MAIN OTHER MODE PREVIEW_HASH LIVE OLD; do
      printf '%s=%q\n' "$p" "${!p}"
    done > "$CONF" )
  cp "$0" "$STATE/setup.sh"
}

launch() {
  : > "$LOG"
  nohup setsid bash "$STATE/setup.sh" --run > "$LOG" 2>&1 < /dev/null &
  local pid=$!
  echo "$pid" > "$STATE/pid"
  echo; echo "Running. You can close this window; it keeps going."
  echo "To look in later:  bash ~/.jekyll-setup/setup.sh --status"
  tail -n +1 -f --pid="$pid" "$LOG"
}
running() { [ -s "$STATE/pid" ] && kill -0 "$(cat "$STATE/pid")" 2>/dev/null; }

# ----------------------------------------------------------- unattended part ---
LIVE_TOUCHED=no
on_error() {
  [ "$BASHPID" = "$$" ] || return 0   # report once, not from every subshell
  printf '\nSTOPPED at: %s\n' "${STEP:-start}"
  if [ -s "$DETAIL" ]; then echo "Last lines of the details:"; tail -20 "$DETAIL" | sed 's/^/   /'; fi
  if [ "$LIVE_TOUCHED" = no ]; then echo "The live site was not changed."; fi
  echo "Fix the problem, then run the script again. Finished steps are skipped."
}
step() { STEP="$1"; : > "$DETAIL"; say "$1"; }
quiet() { "$@" >> "$DETAIL" 2>&1 < /dev/null; }
have_gem() { [ -f "$GEM_HOME/specifications/$1-$2.gemspec" ]; }
add_gem() {   # add_gem NAME VERSION [install options]
  local name="$1" ver="$2"; shift 2
  if have_gem "$name" "$ver"; then note "$name $ver: already installed"; return; fi
  note "$name $ver"
  quiet gem install "$name" -v "$ver" --no-document --minimal-deps "$@"
}

pick_ruby() {
  local v dir
  for v in 33 32 34; do
    dir="$ALT_ROOT/ruby$v/bin"
    if [ -x "$dir/ruby" ] && "$dir/ruby" -e 'exit 0' 2>/dev/null; then RUBY_DIR="$dir"; RUBY_TAG="$v"; return; fi
  done
  if command -v ruby >/dev/null 2>&1 && ruby -e 'exit RUBY_VERSION.to_f >= 3.0' 2>/dev/null; then
    RUBY_DIR="$(dirname "$(command -v ruby)")"; RUBY_TAG="$(ruby -e 'print RUBY_VERSION.split(".")[0,2].join')"; return
  fi
  die "No Ruby 3 on this server. Ask your web host to turn on Ruby 3.3."
}

install_gems() {
  local glibc old=no f so want
  glibc="$(ldd --version 2>/dev/null | head -1 | grep -Eo '[0-9]+\.[0-9]+$' || echo 0)"
  if [ "$(printf '%s\n2.28\n' "$glibc" | sort -V | head -1)" != 2.28 ]; then old=yes; fi
  add_gem bigdecimal "$V_BIGDECIMAL"
  if [ "$old" = yes ]; then
    note "Older server (glibc $glibc): building some parts here. This is the slow bit."
    add_gem ffi "$V_FFI" --platform ruby
    if have_gem eventmachine "$V_EVENTMACHINE"; then note "eventmachine $V_EVENTMACHINE: already installed"; else
      note "eventmachine $V_EVENTMACHINE"
      quiet gem install eventmachine -v "$V_EVENTMACHINE" --no-document -- --with-cxxflags="-O2 -std=gnu++11 -fpermissive"
    fi
    add_gem sassc "$V_SASSC"
    add_gem jekyll-sass-converter "$V_SASSCONV"
    # sassc looks for its library in lib/sassc, but some servers file it elsewhere.
    want="$GEM_HOME/gems/sassc-$V_SASSC/lib/sassc/libsass.so"
    if [ ! -e "$want" ]; then
      so="$(find "$GEM_HOME/extensions" -path "*sassc-$V_SASSC*" -name libsass.so | head -1)"
      [ -n "$so" ] || die "The style compiler was installed, but its library is missing."
      ln -s "$so" "$want"
    fi
  fi
  add_gem jekyll "$V_JEKYLL"
  add_gem minimal-mistakes-jekyll "$V_THEME"
  if [ "$old" = yes ]; then   # a ready-made ffi can't run here; keep only ours
    for f in "$GEM_HOME/specifications/ffi-$V_FFI-"*.gemspec; do
      [ -e "$f" ] || continue
      f="${f##*/ffi-$V_FFI-}"; quiet gem uninstall ffi -v "$V_FFI" --platform "${f%.gemspec}" -x -I
    done
  fi
}

test_build() {
  local t; t="$(mktemp -d "$STATE/test.XXXXXX")"
  printf 'title: Test\ntheme: minimal-mistakes-jekyll\nplugins: [jekyll-include-cache]\n' > "$t/_config.yml"
  printf -- '---\nlayout: single\ntitle: Test page\n---\nIt works.\n' > "$t/index.md"
  ( cd "$t" && quiet jekyll build )
  if ! grep -q 'It works' "$t/_site/index.html" || [ ! -s "$t/_site/assets/css/main.css" ]; then
    die "Jekyll ran, but the test page came out wrong. Details: $DETAIL"
  fi
  rm -rf "$t"; note "Jekyll and the theme work."
}

write_hook() {
  cat > "$REPO/hooks/post-receive" <<'HOOK'
#!/bin/bash
# Builds the site after a push to main and publishes it.
# Dry run only, unless the file ~/.jekyll-setup/live exists.
set -euo pipefail
umask 022
. "$HOME/.jekyll-setup/site.conf"
REPO="$HOME/repos/$SLUG.git"

pushed=no
while read -r _ _ ref; do
  if [ "$ref" = refs/heads/main ]; then pushed=yes; fi
done
[ "$pushed" = yes ] || exit 0

unset GIT_DIR GIT_WORK_TREE GIT_QUARANTINE_PATH
. "$HOME/.jekyll-env"
export JEKYLL_ENV=production JEKYLL_NO_BUNDLER_REQUIRE=true
exec 9> "$HOME/.jekyll-setup/build.lock"; flock 9

mkdir -p "$HOME/tmp"
TMP=$(mktemp -d "$HOME/tmp/site-build.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/src"
git --git-dir="$REPO" archive main | tar -x -C "$TMP/src"
rm -f "$TMP/src/Gemfile" "$TMP/src/Gemfile.lock"

echo "Building..."
if ! (cd "$TMP/src" && jekyll build -d "$TMP/site") > "$TMP/build.log" 2>&1 \
   || [ ! -s "$TMP/site/index.html" ]; then
  tail -20 "$TMP/build.log"
  echo "BUILD FAILED. The live site was not changed."
  exit 1
fi

args=(-rlt --delete --omit-dir-times --chmod=D755,F644 --itemize-changes
      --exclude=/.well-known --exclude=/cgi-bin --exclude=/preview)
for k in $KEEP; do args+=("--exclude=/$k"); done
[ -f "$TMP/site/.htaccess" ] || args+=(--exclude=/.htaccess)
if [ -e "$HOME/.jekyll-setup/live" ]; then
  if ! rsync "${args[@]}" "$TMP/site/" "$WEB/" > "$TMP/sync.log"; then
    echo "PUBLISH FAILED partway. Fix the problem, then push again."; exit 1
  fi
  echo "Published: $(wc -l < "$TMP/sync.log") changes. The site is live."
else
  echo "DRY RUN. These changes would be made to $WEB:"
  rsync --dry-run "${args[@]}" "$TMP/site/" "$WEB/" > "$TMP/sync.log"
  grep '^\*deleting' "$TMP/sync.log" || echo "(nothing would be deleted)"
  echo "Files to add or update: $(grep -c '^>f' "$TMP/sync.log" || true)"
fi
HOOK
  chmod 755 "$REPO/hooks/post-receive"
}

write_site_command() {
  mkdir -p "$HOME/bin"
  cat > "$HOME/bin/site" <<'SITE'
#!/bin/bash
# site: everyday commands for the website on this account.
set -euo pipefail
umask 022
. "$HOME/.jekyll-setup/site.conf"
. "$HOME/.jekyll-env"
REPO="$HOME/repos/$SLUG.git"
WORK="$HOME/sites/$SLUG"
LIVEFILE="$HOME/.jekyll-setup/live"
usage() {
  cat <<TXT
site preview          show your changes at https://$MAIN/preview/ (password needed)
site publish "note"   save your changes and publish them
site backup           save the site's full history to one file
site https            send visitors to the secure address (needs a working certificate)
site live             start publishing for real, if setup stopped at a dry run
TXT
}
need_work() { [ -d "$WORK/.git" ] || { echo "This site is edited on a PC, so use jserve and jpub there."; exit 1; }; }
push_main() {   # push, and notice if the build failed (Git itself doesn't)
  local out; out="$(git -C "$1" push origin HEAD:main 2>&1)" || { echo "$out"; return 1; }
  echo "$out" | sed -n 's/^remote: //p'
  case "$out" in *"BUILD FAILED"*|*"PUBLISH FAILED"*) return 1 ;; esac
}
secure_ok() { curl -sS -m 20 -o /dev/null "https://$1/" 2>/dev/null; }

case "${1:-help}" in
  preview)
    need_work
    secure_ok "$MAIN" || { echo "The preview needs https://$MAIN to work first, so your password stays safe."; exit 1; }
    T="$(mktemp -d "$HOME/.jekyll-setup/preview.XXXXXX")"; trap 'rm -rf "$T"' EXIT
    (cd "$WORK" && JEKYLL_NO_BUNDLER_REQUIRE=true jekyll build -b /preview -d "$T/site") > "$T/log" 2>&1 \
      || { tail -20 "$T/log"; echo "The preview didn't build. Nothing changed."; exit 1; }
    # Lock the folder first, then prove it's locked, then fill it.
    P="$WEB/preview"; mkdir -p "$P"
    printf 'AuthType Basic\nAuthName "Site preview"\nAuthUserFile "%s"\nRequire valid-user\n' \
      "$HOME/.htpasswds/$SLUG-preview" > "$P/.htaccess"
    chmod 644 "$P/.htaccess"
    code="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' "https://$MAIN/preview/" || true)"
    if [ "$code" != 401 ]; then
      rm -rf "$P"; echo "The preview folder isn't asking for a password (status $code), so it was removed."; exit 1
    fi
    rsync -rlt --delete --omit-dir-times --chmod=D755,F644 --exclude=/.htaccess "$T/site/" "$P/"
    echo "Ready: https://$MAIN/preview/   (user name: preview)" ;;
  publish)
    need_work; cd "$WORK"
    git pull -q --rebase --autostash origin main
    git add -A
    if git diff --cached --quiet; then echo "No changes to publish."; exit 0; fi
    git status --short; git commit -q -m "${2:-Update site}"
    push_main "$WORK" ;;
  backup)
    mkdir -p "$HOME/site-backups"; F="$HOME/site-backups/$SLUG-$(date +%F).bundle"
    git --git-dir="$REPO" bundle create -q "$F" --all
    T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
    git clone -q -b main "$F" "$T/check"
    echo "Test restore: $(git -C "$T/check" log --oneline -1)"
    echo "Saved: $F"
    echo "Download it, so there's a copy somewhere other than this server." ;;
  https)
    secure_ok "$MAIN" || { echo "https://$MAIN doesn't have a working certificate yet. Try again later."; exit 1; }
    T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
    git clone -q -b main "$REPO" "$T/w"; cd "$T/w"
    if grep -q '# Send visitors to' .htaccess 2>/dev/null; then echo "Already done."; exit 0; fi
    D="${DOMAIN//./\\.}"
    cat >> .htaccess <<HT

# Send visitors to https://$MAIN
<IfModule mod_rewrite.c>
  RewriteEngine On
  RewriteCond %{HTTP_HOST} ^(www\\.)?$D\$ [NC]
  RewriteCond %{REQUEST_URI} !^/\\.well-known/
  RewriteCond %{HTTPS} off [OR]
  RewriteCond %{HTTP_HOST} ^${OTHER//./\\.}\$ [NC]
  RewriteRule ^ https://$MAIN%{REQUEST_URI} [L,R=301]
</IfModule>
HT
    git add .htaccess
    git -c user.name="Site setup" -c user.email="setup@$DOMAIN" commit -q -m "Send visitors to https://$MAIN"
    push_main "$T/w"
    if [ -d "$WORK/.git" ]; then git -C "$WORK" pull -q --rebase --autostash origin main; fi ;;
  live)
    if [ -e "$LIVEFILE" ]; then echo "Already live."; exit 0; fi
    echo "0 0 refs/heads/main" | "$REPO/hooks/post-receive"
    read -r -p "Type yes to make those changes (a copy of the old files is saved first): " a
    [ "$a" = yes ] || { echo "Nothing changed."; exit 0; }
    mkdir -p "$HOME/site-backups"
    tar -czf "$HOME/site-backups/old-site-$(date +%F-%H%M%S).tgz" -C "$WEB" .
    touch "$LIVEFILE"; echo "0 0 refs/heads/main" | "$REPO/hooks/post-receive" ;;
  *) usage ;;
esac
SITE
  chmod 755 "$HOME/bin/site"
}

starter_site() {
  local w="$1" t
  t="$(printf '%s' "$TITLE" | sed "s/'/''/g")"
  cat > "$w/_config.yml" <<EOF
title: '$t'
url: https://$MAIN
locale: en-US
theme: minimal-mistakes-jekyll
minimal_mistakes_skin: default
plugins:
  - jekyll-include-cache
  - jekyll-feed
  - jekyll-sitemap
include: [.htaccess]
exclude: [Gemfile, Gemfile.lock, README.md, vendor, .bundle]
defaults:
  - scope: {path: "", type: pages}
    values: {layout: single}
EOF
  cat > "$w/index.md" <<EOF
---
title: '$t'
permalink: /
---
Something new is on its way. Please check back soon.
EOF
  cat > "$w/404.md" <<'EOF'
---
title: "Page not found"
permalink: /404.html
sitemap: false
---
That page isn't here. [Go to the home page]({{ '/' | relative_url }}).
EOF
  printf "# Show the site's own \"page not found\" page\nErrorDocument 404 /404.html\n" > "$w/.htaccess"
  printf '_site/\n.jekyll-cache/\n.sass-cache/\nvendor/\n.bundle/\n' > "$w/.gitignore"
  { echo 'source "https://rubygems.org"'; echo
    echo '# Only used on a PC. Same versions as the server, so the preview matches.'
    echo "gem \"jekyll\", \"$V_JEKYLL\""
    if have_gem jekyll-sass-converter "$V_SASSCONV"; then echo "gem \"jekyll-sass-converter\", \"$V_SASSCONV\""; fi
    echo "gem \"minimal-mistakes-jekyll\", \"$V_THEME\""; echo 'gem "webrick"'; } > "$w/Gemfile"
}

run_setup() {
  trap on_error ERR
  . "$CONF"
  REPO="$HOME/repos/$SLUG.git"; WORK="$HOME/sites/$SLUG"
  echo "Started $(date '+%F %H:%M'). Setting up $DOMAIN."

  step "1. Checking the server"
  local t
  for t in git rsync curl tar flock gcc g++ make openssl; do
    command -v "$t" >/dev/null 2>&1 || die "This server doesn't have '$t'. Ask your web host to turn it on."
  done
  pick_ruby
  cat > "$ENVFILE" <<EOF
# Ruby and a private gem folder for Jekyll
export GEM_HOME="\$HOME/.gems$RUBY_TAG"
export PATH="\$GEM_HOME/bin:$RUBY_DIR:\$HOME/bin:\$PATH"
export LANG=en_US.UTF-8
EOF
  . "$ENVFILE"; mkdir -p "$GEM_HOME" "$HOME/tmp"
  note "$(ruby -v)"

  step "2. Installing Jekyll and the theme (can take 10 minutes or more)"
  install_gems
  step "3. Building a test page"
  test_build

  step "4. Creating the private Git repo"
  mkdir -p "$HOME/repos"; chmod 700 "$HOME/repos"
  if [ -d "$REPO" ]; then note "already there"; else quiet git init --bare "$REPO"; note "$REPO"; fi
  git --git-dir="$REPO" symbolic-ref HEAD refs/heads/main
  write_hook; write_site_command

  step "5. Adding a starter site"
  if git --git-dir="$REPO" rev-parse -q --verify refs/heads/main >/dev/null; then
    note "The repo already has a site in it. Left alone."
  else
    t="$(mktemp -d "$STATE/start.XXXXXX")"
    starter_site "$t"
    ( cd "$t"; quiet git init; git symbolic-ref HEAD refs/heads/main; git add -A
      quiet git -c user.name="Site setup" -c user.email="setup@$DOMAIN" commit -m "Starter site"
      git push -q "$REPO" main >> "$DETAIL" 2>&1 )
    rm -rf "$t"
    if grep -q 'BUILD FAILED' "$DETAIL"; then die "The starter site didn't build. Details: $DETAIL"; fi
    note "done"
  fi
  if [ "$MODE" = server ]; then
    if [ ! -d "$WORK/.git" ]; then mkdir -p "$HOME/sites"; quiet git clone -b main "$REPO" "$WORK"; fi
    git -C "$WORK" config user.name "$TITLE"; git -C "$WORK" config user.email "site@$DOMAIN"
    if [ ! -d "$HOME/.htpasswds" ]; then mkdir "$HOME/.htpasswds"; chmod 711 "$HOME/.htpasswds"; fi
    printf 'preview:%s\n' "$PREVIEW_HASH" > "$HOME/.htpasswds/$SLUG-preview"
    chmod 644 "$HOME/.htpasswds/$SLUG-preview"
    note "Your files to edit: $WORK"
  fi

  if [ "$LIVE" = yes ] && [ ! -e "$STATE/live" ]; then
    if [ "$OLD" = copy ]; then
      step "6. Saving a copy of the old files"
      mkdir -p "$HOME/site-backups"
      t="$HOME/site-backups/old-site-$(date +%F-%H%M%S).tgz"
      quiet tar -czf "$t" -C "$WEB" .; quiet tar -tzf "$t"; note "$t"
    fi
    step "7. Going live"
    LIVE_TOUCHED=yes; touch "$STATE/live"
  else
    step "7. Building the site"
  fi
  echo "0 0 refs/heads/main" | "$REPO/hooks/post-receive" 2>&1 | sed 's/^/   /'

  step "8. Checking the site the way a visitor would"
  local problems=0 page
  page="$STATE/page.html"
  if [ -e "$STATE/live" ]; then
    if ! curl -sS -m 20 -o /dev/null "https://$MAIN/" 2>> "$DETAIL"; then
      note "No working certificate yet. Asking cPanel for one and waiting up to 10 minutes."
      uapi SSL start_autossl_check >> "$DETAIL" 2>&1 || true
      for t in 1 2 3 4 5 6 7 8 9 10; do
        sleep "${WAIT_SECONDS:-60}"
        if curl -sS -m 20 -o /dev/null "https://$MAIN/" 2>> "$DETAIL"; then break; fi
      done
    fi
    if curl -sS -m 20 -o "$page" "https://$MAIN/" 2>> "$DETAIL" && grep -qF '/assets/css/main.css' "$page"; then
      note "PASS  https://$MAIN shows the new site"
      if "$HOME/bin/site" https >> "$DETAIL" 2>&1; then note "PASS  visitors are sent to the secure address"
      else note "CHECK the secure redirect wasn't added. Try later: site https"; problems=1; fi
      t="$(curl -sS -m 20 -o "$page" -w '%{http_code}' "https://$MAIN/no-such-page-$$" 2>> "$DETAIL" || true)"
      if [ "$t" = 404 ] && grep -q 'Page not found' "$page"; then note "PASS  wrong addresses show your own page"
      else note "CHECK wrong addresses don't show your own page (status $t)"; problems=1; fi
      if [ "$MODE" = server ]; then
        if "$HOME/bin/site" preview >> "$DETAIL" 2>&1; then note "PASS  the private preview asks for a password"
        else note "CHECK the private preview isn't working yet. Try later: site preview"; problems=1; fi
      fi
    else
      note "CHECK https://$MAIN isn't showing the new site yet."
      note "      Either $DOMAIN doesn't point to this server, or its certificate isn't ready."
      note "      Once it works, run: site https"; problems=1
    fi
    rm -f "$page"
  else
    note "Skipped, because this was a dry run. To publish for real, run: site live"
  fi

  STEP=finished
  if [ $problems -eq 0 ]; then say "FINISHED. Everything passed."; else say "FINISHED, with things to check above."; fi
  if [ "$MODE" = server ]; then
    note "Edit:     File Manager, in sites/$SLUG"
    note "Preview:  site preview"
    note "Publish:  site publish \"what changed\""
  else
    note "On your PC, in Ubuntu, with SITE as this account's SSH nickname:"
    note "  git clone SITE:repos/$SLUG.git ~/dev/$SLUG && cd ~/dev/$SLUG"
    note "  bundle config set --local path vendor/bundle && bundle install"
    note "Then preview with jserve and publish with jpub."
  fi
  note "Back up:  site backup"
  note "If 'site' isn't found, open a new Terminal window or type ~/bin/site instead."
}

# --------------------------------------------------------------------- main ---
[ "$(id -u)" -ne 0 ] || [ -n "${ALLOW_ROOT_FOR_TEST:-}" ] || die "Run this as the hosting account, not as root."
case "${1:-}" in
  --run) run_setup ;;
  --status)
    [ -s "$LOG" ] || die "Setup hasn't been run on this account."
    if running; then echo "Still running."; else echo "Not running. This is how it ended:"; fi
    cat "$LOG" ;;
  '')
    if running; then echo "Setup is already running. Showing its progress:"; tail -n +1 -f --pid="$(cat "$STATE/pid")" "$LOG"; exit; fi
    if [ -s "$CONF" ]; then
      . "$CONF"
      choose AGAIN "This account was set up for $DOMAIN. What now?" same \
        "same=Run again with the same answers" "new=Answer the questions again" "quit=Quit"
      case "$AGAIN" in quit) exit 0 ;; new) interview ;; same) [ "$0" -ef "$STATE/setup.sh" ] || cp "$0" "$STATE/setup.sh" ;; esac
    else interview; fi
    launch ;;
  *) echo "Usage: bash setup-jekyll-cpanel.sh [--status]"; exit 2 ;;
esac
