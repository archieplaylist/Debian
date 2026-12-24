#!/usr/bin/env bash
# Runs bash -n syntax checks, CRLF checks (.sh/.py/.conf), Python py_compile,
# host preset validation, and ShellCheck (if installed).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

mapfile -t SH_FILES < <(find "$REPO_ROOT" -type f -name '*.sh' ! -path '*/.git/*' | sort)
mapfile -t TEXT_FILES < <(find "$REPO_ROOT" -type f \( -name '*.sh' -o -name '*.py' -o -name '*.conf' \) ! -path '*/.git/*' ! -path '*/output/*' | sort)

echo "Checking ${#TEXT_FILES[@]} files for CRLF line endings..."
errors=0
for f in "${TEXT_FILES[@]}"; do
    if grep -q $'\r' "$f"; then
        echo "[FAIL] CRLF line endings detected in: $f" >&2
        errors=$((errors + 1))
    fi
done

echo "Checking ${#SH_FILES[@]} shell scripts with bash -n..."
for f in "${SH_FILES[@]}"; do
    if ! bash -n "$f"; then
        echo "[FAIL] Syntax error in: $f" >&2
        errors=$((errors + 1))
    fi
done

if command -v python3 >/dev/null 2>&1; then
    echo "Checking Python syntax (lib/wizard_tui.py)..."
    if ! python3 -m py_compile "${REPO_ROOT}/lib/wizard_tui.py"; then
        echo "[FAIL] Python syntax error in lib/wizard_tui.py" >&2
        errors=$((errors + 1))
    fi
else
    echo "[WARN] python3 not installed; skipped Python syntax check."
fi

echo "Validating default config and host presets..."
if ! bash "${REPO_ROOT}/debian-install.sh" validate >/dev/null; then
    echo "[FAIL] Default config validation failed." >&2
    errors=$((errors + 1))
fi
for hf in "${REPO_ROOT}"/hosts/*.conf; do
    [[ -f "$hf" ]] || continue
    hname="$(basename "$hf" .conf)"
    if ! bash "${REPO_ROOT}/debian-install.sh" validate --host "$hname" >/dev/null; then
        echo "[FAIL] Host preset validation failed: ${hname}" >&2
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
