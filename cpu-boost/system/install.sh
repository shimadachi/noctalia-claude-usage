#!/bin/sh
# Installs the cpu-boost helper and its polkit action.
#
#   sudo sh install.sh               install or update
#   sudo sh install.sh --uninstall   remove both files

set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

HELPER=/usr/local/bin/cpu-boost
POLICY=/usr/share/polkit-1/actions/local.cpu-boost.policy

if [ "$(id -u)" -ne 0 ]; then
    echo "install.sh: must run as root: sudo sh $0 $*" >&2
    exit 1
fi

case ${1-} in
    '')
        src=$(dirname -- "$(readlink -f -- "$0")")
        install -D -o root -g root -m 0755 -- "$src/cpu-boost" "$HELPER"
        install -D -o root -g root -m 0644 -- "$src/local.cpu-boost.policy" "$POLICY"
        printf 'Installed:\n  %s\n  %s\n' "$HELPER" "$POLICY"
        ;;
    --uninstall)
        rm -f -- "$HELPER" "$POLICY"
        printf 'Removed:\n  %s\n  %s\n' "$HELPER" "$POLICY"
        ;;
    *)
        echo 'usage: install.sh [--uninstall]' >&2
        exit 2
        ;;
esac
