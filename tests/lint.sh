#!/usr/bin/env bash
# Runs bash -n syntax checks, CRLF line-ending checks, and ShellCheck (if installed).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

mapfile -t SH_FILES < <(find "$REPO_ROOT" -type f -name '*.sh' ! -path '*/.git/*' | sort)

echo "Checking ${#SH_FILES[@]} shell scripts..."

errors=0
for f in "${SH_FILES[@]}"; do
    # Check for CR characters (CRLF)
    if grep -q $'\r' "$f"; then
        echo "[FAIL] CRLF line endings detected in: $f" >&2
        errors=$((errors + 1))
    fi

    # Bash syntax check
    if ! bash -n "$f"; then
        echo "[FAIL] Syntax error in: $f" >&2
        errors=$((errors + 1))
    fi
done

if command -v shellcheck >/dev/null 2>&1; then
    echo "Running shellcheck -x..."
    if ! shellcheck -x -P "$REPO_ROOT" "${SH_FILES[@]}"; then
        errors=$((errors + 1))
    fi
else
    echo "[WARN] shellcheck not installed; skipped static analysis."
fi

if (( errors > 0 )); then
    echo "Lint failed with $errors error(s)." >&2
    exit 1
fi

echo "All lint checks passed!"
