#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    TMP_DIR="$(mktemp -d)"
}

teardown() {
    rm -rf "$TMP_DIR"
}

@test "wizard_tui.py parse_kv_file and write_config_file match config.sh escaping" {
    command -v python3 >/dev/null 2>&1 || skip "python3 not installed"

    cat > "${TMP_DIR}/in.conf" <<'EOF'
HOSTNAME="tui-host" # comment with "quotes"
USER_FULLNAME="Jane \"Admin\" \\ Ops" # note "ignored"
ENABLE_SECURE_BOOT="false"
EOF

    run python3 -c "
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('wizard_tui', '${REPO_ROOT}/lib/wizard_tui.py')
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

cfg = mod.parse_kv_file(Path('${TMP_DIR}/in.conf'))
assert cfg['HOSTNAME'] == 'tui-host', cfg
assert cfg['USER_FULLNAME'] == 'Jane \"Admin\" \\\\ Ops', cfg
assert cfg['ENABLE_SECURE_BOOT'] == 'false', cfg

out = Path('${TMP_DIR}/out.conf')
mod.write_config_file(out, cfg)
cfg2 = mod.parse_kv_file(out)
assert cfg2 == cfg, (cfg2, cfg)
"
    [ "$status" -eq 0 ]

    # Verify Bash config.sh reads the file written by wizard_tui.py identically
    run bash -euo pipefail -c "
        source '${REPO_ROOT}/lib/common.sh'
        source '${REPO_ROOT}/lib/config.sh'
        load_config '${REPO_ROOT}' '${TMP_DIR}/out.conf'
        [[ \"\$HOSTNAME\" == 'tui-host' ]]
        [[ \"\$USER_FULLNAME\" == 'Jane \"Admin\" \\ Ops' ]]
        [[ \"\$ENABLE_SECURE_BOOT\" == 'false' ]]
    "
    [ "$status" -eq 0 ]
}

@test "wizard_tui.py validates usernames and hostnames consistently" {
    command -v python3 >/dev/null 2>&1 || skip "python3 not installed"

    run python3 -c "
import importlib.util
spec = importlib.util.spec_from_file_location('wizard_tui', '${REPO_ROOT}/lib/wizard_tui.py')
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

assert mod.is_valid_username('alice')
assert mod.is_valid_username('dev_01')
assert not mod.is_valid_username('root')
assert not mod.is_valid_username('BadUser')
assert not mod.is_valid_username('')

assert mod.is_valid_hostname('debdesks')
assert mod.is_valid_hostname('host-01')
assert not mod.is_valid_hostname('-bad')
assert not mod.is_valid_hostname('bad host')
"
    [ "$status" -eq 0 ]
}
