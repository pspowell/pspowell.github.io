#!/usr/bin/env bash
# setup-jekyll-wsl.sh: runs Steps 2-9 of "Installing Jekyll on WSL" in one go.
# https://pspowell.github.io/2026/11/14/installing-jekyll-on-wsl.html
#
# Usage (inside Ubuntu on WSL):
#   bash setup-jekyll-wsl.sh                  # clones your site (<your-github-user>.github.io)
#   bash setup-jekyll-wsl.sh owner/repo       # clones a different repo
#
# Safe to re-run: every step checks whether it's already done and skips it.
set -euo pipefail

RUBY_VERSION="3.3.4"          # match https://pages.github.com/versions/
DEV_DIR="$HOME/dev"
REPO_ARG="${1:-}"

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

# --- Steps 2-3: Ubuntu packages ----------------------------------------------
say "Updating Ubuntu and installing build tools (enter your Ubuntu password if asked)"
sudo apt update && sudo apt upgrade -y
sudo apt install -y build-essential autoconf bison libssl-dev libreadline-dev \
  zlib1g-dev libyaml-dev libffi-dev libgdbm-dev libncurses-dev pkg-config \
  git curl gh rsync openssh-client

# --- Step 4: rbenv -------------------------------------------------------------
if [ ! -d "$HOME/.rbenv" ]; then
  say "Installing rbenv"
  git clone https://github.com/rbenv/rbenv.git "$HOME/.rbenv"
  git clone https://github.com/rbenv/ruby-build.git "$HOME/.rbenv/plugins/ruby-build"
else
  say "rbenv already installed; updating its list of Ruby versions"
  git -C "$HOME/.rbenv/plugins/ruby-build" pull --quiet || true
fi
grep -q 'rbenv init' "$HOME/.bashrc" || \
  echo 'eval "$(~/.rbenv/bin/rbenv init - bash)"' >> "$HOME/.bashrc"
eval "$("$HOME/.rbenv/bin/rbenv" init - bash)"

# --- Step 5: Ruby --------------------------------------------------------------
if ! rbenv versions --bare | grep -qx "$RUBY_VERSION"; then
  say "Compiling Ruby $RUBY_VERSION (this takes 5-10 minutes)"
  rbenv install "$RUBY_VERSION"
fi
rbenv global "$RUBY_VERSION"
ruby -v

# --- Step 6: Bundler -----------------------------------------------------------
gem list -i bundler >/dev/null || gem install bundler

# --- Step 7: Git and GitHub login ----------------------------------------------
say "Configuring Git"
if [ -z "$(git config --global user.name || true)" ]; then
  read -rp "Your name for Git commits: " GIT_NAME
  git config --global user.name "$GIT_NAME"
fi
if [ -z "$(git config --global user.email || true)" ]; then
  read -rp "Your email for Git commits (your GitHub noreply address keeps it private): " GIT_EMAIL
  git config --global user.email "$GIT_EMAIL"
fi
git config --global core.autocrlf input
git config --global init.defaultBranch main

if ! gh auth status >/dev/null 2>&1; then
  say "GitHub login: choose GitHub.com, HTTPS, Yes, then 'Login with a web browser'"
  gh auth login
fi
gh auth setup-git

# --- Step 8: clone the site and install its gems --------------------------------
if [ -n "$REPO_ARG" ]; then
  REPO_FULL="$REPO_ARG"
else
  GH_USER="$(gh api user --jq .login)"
  case "$GH_USER" in
    # This site's source is in its own repo; pspowell.github.io holds only built pages.
    pspowell) REPO_FULL="pspowell/highserv-site" ;;
    *)        REPO_FULL="$GH_USER/$GH_USER.github.io" ;;
  esac
fi
REPO_DIR="$DEV_DIR/${REPO_FULL#*/}"

mkdir -p "$DEV_DIR"
# If this repo is already cloned under another folder name, use that copy.
if [ ! -d "$REPO_DIR/.git" ]; then
  for d in "$DEV_DIR"/*/; do
    [ -d "$d.git" ] || continue
    url="$(git -C "$d" remote get-url origin 2>/dev/null || true)"
    url="${url%/}"; url="${url%.git}"
    case "${url,,}" in
      *[/:]"${REPO_FULL,,}") REPO_DIR="${d%/}"; say "Using your existing copy in $REPO_DIR"; break ;;
    esac
  done
fi
if [ ! -d "$REPO_DIR/.git" ]; then
  say "Cloning $REPO_FULL into $REPO_DIR"
  gh repo clone "$REPO_FULL" "$REPO_DIR"
fi
cd "$REPO_DIR"

if [ -f .nojekyll ] && [ ! -f _config.yml ]; then
  say "Stopping: $REPO_FULL holds a finished (already built) site, not the source you edit."
  echo "Run this again with the repo that has your posts and _config.yml:"
  echo "  bash setup-jekyll-wsl.sh owner/repo"
  exit 1
fi

if [ ! -f Gemfile ]; then
  say "No Gemfile found; creating one that matches GitHub Pages"
  cat > Gemfile <<'EOF'
source "https://rubygems.org"

gem "github-pages", group: :jekyll_plugins
gem "webrick"   # needed by `jekyll serve` on Ruby 3.x
EOF
fi
grep -q webrick Gemfile || bundle add webrick

say "Installing the site's gems into vendor/bundle"
bundle config set --local path vendor/bundle
bundle install
grep -qx 'vendor/' .gitignore 2>/dev/null || echo 'vendor/' >> .gitignore

# --- Step 9 shortcuts: jserve, jpull, jpub and jsite ------------------------------
# The shortcuts work on whichever site folder you're in. Outside a site folder they
# use your main site (the first one this script set up). Re-running the script
# replaces the shortcuts with the latest version and never changes the main site.
BASHRC="$HOME/.bashrc"
MAIN_SITE="$(sed -n 's/^export JEKYLL_MAIN_SITE="\(.*\)"$/\1/p' "$BASHRC" | tail -1)"
[ -n "$MAIN_SITE" ] || MAIN_SITE="$REPO_DIR"

# Remove shortcuts from earlier versions of this script (plain functions) and
# the marked block from this version, then write a fresh block.
awk '
  /^# >>> jekyll shortcuts/ {skip=1; next}
  /^# <<< jekyll shortcuts/ {skip=0; next}
  /\(added by setup-jekyll-wsl\.sh\)$/ {old=1; next}
  old && /^}$/ {old=0; next}
  !skip && !old
' "$BASHRC" > "$BASHRC.tmp" && mv "$BASHRC.tmp" "$BASHRC"

cat >> "$BASHRC" <<EOF
# >>> jekyll shortcuts (setup-jekyll-wsl.sh) >>>
export JEKYLL_MAIN_SITE="$MAIN_SITE"
EOF
cat >> "$BASHRC" <<'EOF'
case ":$PATH:" in *":$HOME/bin:"*) ;; *) export PATH="$HOME/bin:$PATH" ;; esac
# Go to the site you're working on: the repo you're in, or the main site.
_jsite_dir() {
  local top; top=$(git rev-parse --show-toplevel 2>/dev/null)
  if [ -n "$top" ] && [ -f "$top/_config.yml" ]; then cd "$top"; else cd "$JEKYLL_MAIN_SITE"; fi
}
# jsite NAME: jump to a site folder in ~/dev (e.g. "jsite philiph966"); no NAME lists them.
jsite() {
  if [ -z "$1" ]; then ls -d ~/dev/*/ 2>/dev/null; return; fi
  local d; d=$(ls -d ~/dev/"$1"*/ 2>/dev/null | head -1)
  if [ -n "$d" ]; then cd "$d" && pwd; else echo "No site in ~/dev starting with '$1'"; return 1; fi
}
# jserve: build and preview the site; uses port 4000, or the next free one.
jserve() {
  _jsite_dir || return
  local port=4000
  while ss -ltn 2>/dev/null | grep -q ":$port "; do port=$((port+1)); done
  echo "Serving $(basename "$PWD") at http://localhost:$port"
  (sleep 6 && explorer.exe "http://localhost:$port") &
  bundle exec jekyll serve --livereload --port "$port" \
    --livereload-port $((35729 + port - 4000)) "$@"
}
# jpull: get the latest changes; reinstalls gems only if the Gemfile changed.
jpull() {
  _jsite_dir || return
  local before; before=$(git rev-parse HEAD)
  git pull --ff-only || return
  if ! git diff --quiet "$before" HEAD -- Gemfile Gemfile.lock; then
    echo "Gemfile changed - updating gems..."
    bundle install
  fi
}
# jpub "message": add, commit and push every change in the site.
jpub() {
  _jsite_dir || return
  git status --short
  git add . && git commit -m "${1:-Update site}" && git push
}
# <<< jekyll shortcuts <<<
EOF

# --- The deploy command: upload a site to your own web host ----------------------
mkdir -p "$HOME/bin"
DEPLOY_NEW="$(mktemp)"
cat > "$DEPLOY_NEW" <<'DEPLOY_EOF'
#!/usr/bin/env bash
# deploy - build the Jekyll site you're in and rsync it to its host.
# Reads the target from a .deploy file in the repo root, e.g.:  mysite:public_html/
# ("mysite" is a Host nickname in ~/.ssh/config.)
# Usage:  deploy        (build and upload)
#         deploy -n     (dry run: build, then show what would change)
set -euo pipefail

dry=""
case "${1:-}" in
  "") ;;
  -n|--dry-run) dry="--dry-run" ;;
  *) echo "Unknown option: $1   (use: deploy, or deploy -n for a dry run)"; exit 2 ;;
esac

root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root"

if [ ! -f .deploy ]; then
  echo "No .deploy file in $root"
  echo "Create one with the target, e.g.:  echo 'mysite:public_html/' > .deploy"
  exit 1
fi

target=$({ grep -vE '^[[:space:]]*(#|$)' .deploy || true; } | head -n1 | tr -d '[:space:]')
case "$target" in
  ?*:?*) ;;
  *) echo "The .deploy file needs a line like:  mysite:public_html/"; exit 1 ;;
esac

echo "== Building $(basename "$root")"
JEKYLL_ENV=production bundle exec jekyll build

echo "== Uploading to $target ${dry:+(dry run)}"
rsync -avz --delete $dry \
  --exclude '.well-known' \
  --exclude 'cgi-bin' \
  --exclude '.htaccess' \
  _site/ "$target"

echo "== Done${dry:+ (dry run: nothing was uploaded)}"
DEPLOY_EOF
if ! cmp -s "$DEPLOY_NEW" "$HOME/bin/deploy"; then
  if [ -f "$HOME/bin/deploy" ]; then cp "$HOME/bin/deploy" "$HOME/bin/deploy.bak-$(date +%Y%m%d-%H%M%S)"; fi
  install -m 755 "$DEPLOY_NEW" "$HOME/bin/deploy"
  say "Installed the deploy command in ~/bin"
fi
rm -f "$DEPLOY_NEW"

say "All set. Close this terminal and open a new one, then type:  jserve"
say "Get the latest changes first with:  jpull"
say "When you're happy with a change, publish it with:  jpub \"New post\""
say "Work on another site in ~/dev with:  jsite NAME   (then jserve, jpull, jpub)"
