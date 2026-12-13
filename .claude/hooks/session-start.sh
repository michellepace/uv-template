#!/bin/bash
set -euo pipefail
[ "${CLAUDE_CODE_REMOTE:-}" = "true" ] || exit 0
# Claude reads a hook's stdout, not its stderr: send it warnings only
exec 3>&1 1>&2
warn() { echo "⚠️ $*" >&3; }
trap 'warn "session-start.sh stopped early at line $LINENO; cloud setup is incomplete"' ERR
cd "$CLAUDE_PROJECT_DIR"

# Cloud's uv can't self-update: reinstall over it, so PATH can't find the old one
uv_floor=$(sed -nE 's/^required-version *= *">= *([0-9.]+)".*/\1/p' pyproject.toml)
uv_now=$(uv --version | awk '{print $2}')
if [ -n "$uv_floor" ] && [ "$(printf '%s\n' "$uv_floor" "$uv_now" | sort -V | head -1)" != "$uv_floor" ]; then
  uv_dir=$(dirname "$(command -v uv)")
  curl -LsSf "https://github.com/astral-sh/uv/releases/download/$uv_floor/uv-installer.sh" \
    | UV_INSTALL_DIR="$uv_dir" UV_NO_MODIFY_PATH=1 sh \
    || warn "uv $uv_floor not installed; using $uv_now"
fi

{ uv sync && uv run pre-commit install; } || warn "uv sync or pre-commit install failed"

# Cloud doesn't install the repo's plugins
settings=.claude/settings.json
installed=$(claude plugin list --json | jq -c 'map(select(.scope == "project") | .id)')
missing=$(jq -r --argjson installed "$installed" \
  '.enabledPlugins // {} | to_entries[]
   | select(.key | IN($installed[]) | not) | "\(.key) \(.value)"' "$settings")
[ -n "$missing" ] || exit 0

jq -r '.extraKnownMarketplaces // {} | .[].source | select(.source == "github") | .repo' "$settings" \
  | while read -r repo; do
    claude plugin marketplace add "$repo" --scope project || warn "marketplace not added: $repo"
  done
# Install false ones too, so they're ready to enable; install writes true, so re-disable them
while read -r plugin enabled; do
  if ! claude plugin install "$plugin" --scope project; then
    warn "plugin not installed: $plugin"
  elif [ "$enabled" != true ]; then
    claude plugin disable "$plugin" --scope project || warn "plugin not disabled: $plugin"
  fi
done <<< "$missing"
