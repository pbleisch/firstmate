#!/usr/bin/env bash
# fm-landing-undo.sh sweep - runs bin/fm-landing-undo.py, whose header owns what it does.
# It exists because the watcher's check runner (bin/fm-watch.sh run_check_process) runs
# each check under bash.
exec python3 "$(dirname "${BASH_SOURCE[0]}")/fm-landing-undo.py" "$@"
