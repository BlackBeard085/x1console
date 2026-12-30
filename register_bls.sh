#!/bin/bash
# Registers a BLS public key in the vote account of this validator (SIMD-0387).
# Validators need it for Alpenglow, the upcoming consensus upgrade.
# The key is derived from identity.json, so there is no new file to back up.
# It does nothing when the network does not support BLS keys yet, or when the
# account already has a key.
#
#   ./register_bls.sh          from the menu: explains the result
#   ./register_bls.sh --auto   from Autopilot: prints only a new key or a failure

# Use the x1 CLI from the Tachyon build. The solana CLI from Anza looks for the
# feature gate of Solana, which has another address on X1. It then sends an
# update that succeeds but registers no key.
X1="$HOME/x1/tachyon/target/release/x1"
GATE="9WhdYX1mYoXR5KFdrp8qaMrmTokMS8ikUCdMH6cuf6Mi"
IDENTITY="$HOME/.config/solana/identity.json"
VOTE="$HOME/.config/solana/vote.json"
LOG_FILE="$HOME/x1console/bls_registration.log"

AUTO=false
if [ "$1" = "--auto" ]; then
    AUTO=true
    # Errors of the CLI go to the log, not to the mail of cron.
    exec 2>> "$LOG_FILE"
fi

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG_FILE"
}

# Nothing to do now. Autopilot tries again on its next run.
skip() {
    $AUTO || echo -e "\n$1"
    exit 0
}

fail() {
    log "[ERROR] $1"
    echo -e "\n$1"
    exit 1
}

# Always set the keypair: the CLI default is the withdrawer, which can be on
# another machine.
x1() {
    "$X1" -k "$IDENTITY" "$@"
}

vote_account() {
    x1 vote-account "$VOTE" --output json
}

[ -f "$IDENTITY" ] && [ -f "$VOTE" ] || fail "identity.json or vote.json not found in ~/.config/solana."

if [ ! -x "$X1" ]; then
    # An update removes the old build first, so this is normal during an update.
    $AUTO && exit 0
    fail "The x1 CLI was not found. Update the X1 validator first (Other > Update)."
fi
if ! x1 vote-authorize-voter-checked --help | grep -q -- '--use-v2-instruction'; then
    fail "This x1 CLI is too old to register a BLS key. Update the X1 validator first (Other > Update)."
fi

account=$(vote_account)
if ! jq -e 'has("blsPubkeyCompressed")' <<< "$account" > /dev/null 2>&1; then
    fail "Could not read the vote account."
fi
key=$(jq -r '.blsPubkeyCompressed // empty' <<< "$account")
[ -n "$key" ] && skip "This vote account already has a BLS key: $key"

gate=$(x1 feature status "$GATE" --output json)
status=$(jq -r --arg id "$GATE" '.features[] | select(.id == $id) | .status' <<< "$gate" 2>/dev/null)
[ -n "$status" ] || fail "Could not read the BLS feature gate."
[ "$status" = "active" ] || skip "BLS keys are not active on this network yet. There is nothing to do."

# The command below makes the identity the voter. Do not use it to replace another voter.
identity=$(x1 address)
if ! jq -e --arg id "$identity" '.authorizedVoters | length > 0 and all(.[]; . == $id)' <<< "$account" > /dev/null; then
    fail "The voter of this vote account is not identity.json. Register the BLS key with your voter keypair."
fi

# --use-v2-instruction: register a key or fail. Without it, the CLI sends an
# update with no key when it cannot read the feature gate.
$AUTO || echo -e "\nRegistering a BLS key for this vote account..."
if ! result=$(x1 vote-authorize-voter-checked "$VOTE" "$IDENTITY" "$IDENTITY" --use-v2-instruction 2>&1); then
    if grep -q 'already been changed this epoch' <<< "$result"; then
        skip "The voter of this account was already updated in this epoch. Try again in the next epoch."
    fi
    fail "Could not register the BLS key: $result"
fi

# Trust the account, not the exit code of the command.
for _ in 1 2 3 4 5; do
    key=$(vote_account | jq -r '.blsPubkeyCompressed // empty' 2>/dev/null)
    [ -n "$key" ] && break
    sleep 2
done
[ -n "$key" ] || fail "The transaction was sent, but the vote account shows no BLS key yet. Check again in a few minutes."

log "[INFO] Registered BLS key $key"
echo -e "BLS key registered: $key"
