#!/bin/bash
# Prepares this host for XDP. Tachyon v4.2 and later send shreds with XDP by default, and
# exit at startup if they can't set it up. The validator needs:
#   1. CAP_NET_ADMIN and CAP_NET_RAW on the binary. Copying a new binary over the old one
#      removes them, so they must be set again after every build.
#   2. A locked memory limit that is large enough for the XDP packet buffer.
#
# Usage: ./xdp_setup.sh          Do all steps. Works before the update to v4.2 too
#        ./xdp_setup.sh --host   Prepare the host, if that isn't done yet. Can ask for the sudo password
#        ./xdp_setup.sh --caps   Set the capabilities after a build. Never asks for a password
#        ./xdp_setup.sh --check  Exit 0 if the validator can use XDP, or print what is missing
#
# To keep XDP off, create the file ~/x1console/no_xdp.

# cron doesn't have the sbin directories in its PATH
export PATH="$PATH:/usr/sbin:/sbin"

VALIDATOR_BIN="$HOME/.local/share/solana/install/active_release/bin/tachyon-validator"
OFF_FILE="$HOME/x1console/no_xdp"
MEMLOCK_KB=2000000
LIMITS_FILE="/etc/security/limits.d/91-x1console-xdp.conf"
SUDOERS_FILE="/etc/sudoers.d/x1console-xdp"

memlock_ok() {
    local limit
    limit=$(ulimit -H -l)
    [ "$limit" = "unlimited" ] || [ "$limit" -ge "$MEMLOCK_KB" ]
}

needs_xdp() {
    "$VALIDATOR_BIN" --help 2>/dev/null | grep -q -- "--no-xdp"
}

# Raises the locked memory limit of a running process, if it is too low
raise_memlock() {
    local limit
    limit=$(prlimit --pid "$1" --memlock --noheadings --raw --output HARD 2>/dev/null)
    if [ -n "$limit" ] && [ "$limit" != "unlimited" ] && [ "$limit" -lt $((MEMLOCK_KB * 1024)) ]; then
        sudo prlimit --pid "$1" --memlock=$((MEMLOCK_KB * 1024))
    fi
}

prepare_host() {
    local rule pid memlock_line=""

    echo -e "\nPreparing this host for XDP (Tachyon v4.2 and later)..."
    # Ask for the password once, instead of once for each command below
    if ! sudo true; then
        echo "XDP: skipped, because the setup needs sudo."
        return
    fi
    # Write the limits file last: --host uses it to see that the setup is complete
    if ! command -v setcap > /dev/null && ! sudo apt-get install -y libcap2-bin; then
        echo "XDP: setup failed, because libcap2-bin could not be installed. Run it again later."
        return
    fi

    # Let the Auto-Updater set the capabilities. Allow only this exact command.
    rule=$(mktemp)
    echo "$(whoami) ALL=(root) NOPASSWD: /usr/sbin/setcap cap_net_admin\\,cap_net_raw+ep $VALIDATOR_BIN" > "$rule"
    if ! sudo visudo -cf "$rule" > /dev/null || ! sudo install -o root -g root -m 440 "$rule" "$SUDOERS_FILE"; then
        rm -f "$rule"
        echo "XDP: setup failed, because $SUDOERS_FILE could not be written."
        return
    fi
    rm -f "$rule"

    # New logins and cron jobs get their limit from these files, not from this shell
    if ! memlock_ok || ! grep -qsE '^[^#]*[[:space:]]memlock[[:space:]]' /etc/security/limits.conf /etc/security/limits.d/*.conf; then
        memlock_line="* - memlock $MEMLOCK_KB"
    fi
    # These processes can start the validator: this script, its caller, and an update that
    # the Auto-Updater scheduled earlier
    for pid in "$$" "$PPID" $(pgrep -u "$(id -u)" -f 'autoupdater\.sh'); do
        raise_memlock "$pid"
    done
    if [ -n "$memlock_line" ] || [ ! -f "$LIMITS_FILE" ]; then
        printf '# Written by x1console xdp_setup.sh\n%s\n' "$memlock_line" | sudo tee "$LIMITS_FILE" > /dev/null
    fi
}

set_caps() {
    if needs_xdp && [ ! -e "$OFF_FILE" ]; then
        sudo -n setcap cap_net_admin,cap_net_raw+ep "$VALIDATOR_BIN"
    fi
}

check() {
    local ready=0
    if [ -e "$OFF_FILE" ]; then
        echo "XDP: turned off by $OFF_FILE."
        return 1
    fi
    if ! getcap "$VALIDATOR_BIN" 2>/dev/null | grep -q "cap_net_admin,cap_net_raw.*ep$"; then
        echo "XDP: the validator binary doesn't have CAP_NET_ADMIN and CAP_NET_RAW."
        ready=1
    fi
    # The kernel ignores file capabilities on a nosuid mount
    if findmnt -no OPTIONS -T "$VALIDATOR_BIN" | grep -qw nosuid; then
        echo "XDP: the validator binary is on a filesystem mounted with nosuid."
        ready=1
    fi
    if ! memlock_ok; then
        echo "XDP: the locked memory limit is $(ulimit -H -l) kB, and the validator needs $MEMLOCK_KB kB."
        ready=1
    fi
    return $ready
}

report() {
    if ! needs_xdp; then
        echo "XDP: the installed Tachyon version doesn't use it by default. Nothing more to do."
    elif check; then
        echo "XDP: ready. The validator uses it from the next start."
    else
        echo "XDP: not ready. The validator starts with --no-xdp and uses UDP sockets."
    fi
}

case "$1" in
    --check)
        check
        ;;
    --host)
        if [ ! -f "$LIMITS_FILE" ] || ! memlock_ok; then
            prepare_host
        fi
        ;;
    --caps)
        set_caps
        report
        ;;
    *)
        prepare_host
        set_caps
        report
        ;;
esac
