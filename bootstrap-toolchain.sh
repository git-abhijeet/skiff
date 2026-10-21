#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
destination="${1:-$HOME/Library/Application Support/PhoneBridge/Developer/locked-toolchain}"
target_option="${2:-}"

case "$target_option" in
    "") exec python3 "$project_dir/toolchain.py" bootstrap "$destination" ;;
    --all-targets) exec python3 "$project_dir/toolchain.py" bootstrap "$destination" --all-targets ;;
    *) echo "Usage: bash bootstrap-toolchain.sh [destination] [--all-targets]" >&2; exit 2 ;;
esac
