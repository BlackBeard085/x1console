#!/bin/bash

export PATH="$HOME/.local/share/solana/install/active_release/bin:$PATH"
export PATH="$HOME/.nvm/versions/node/v20.0.0/bin:$PATH"

# Script to start the tachyon validator

# Path to the wallets.json file
WALLETS_JSON=~/x1console/wallets.json

# Extract the Vote account address from wallets.json
VOTE_ACCOUNT=$(jq -r '.[] | select(.name == "Vote") | .address' "$WALLETS_JSON")

# Check if the VOTE_ACCOUNT was successfully extracted
if [ -z "$VOTE_ACCOUNT" ]; then
    echo "Error: Vote account address could not be found in $WALLETS_JSON."
    exit 1
fi

# Accounts-db path
ACCOUNTS_DIR="/run/accounts"

# Agave 4.0 defaults accounts-db snapshot unpacking to direct I/O (O_DIRECT),
# which tmpfs/zfs/overlayfs filesystems don't support. Opt out when needed.
DIRECT_IO_FLAG=""
case "$(stat -f -c %T "$ACCOUNTS_DIR" 2>/dev/null)" in
    tmpfs|zfs|overlayfs)
        DIRECT_IO_FLAG="--no-accounts-db-snapshots-direct-io"
        ;;
esac

VALIDATOR_BIN="$HOME/.local/share/solana/install/active_release/bin/tachyon-validator"

# Tachyon v4.2 and later send shreds with XDP by default, and exit at startup if they
# can't set it up. If this host isn't ready for XDP, keep UDP sockets as in v4.1.
# v4.1 doesn't know --no-xdp, so only pass it to a binary that lists it.
XDP_FLAG=""
USES_XDP=false
if "$VALIDATOR_BIN" --help 2>/dev/null | grep -q -- "--no-xdp"; then
    ulimit -S -l "$(ulimit -H -l)"
    if [ -z "$XDP_FAILED" ] && "$HOME/x1console/xdp_setup.sh" --check; then
        USES_XDP=true
    else
        echo "Starting the validator with --no-xdp."
        XDP_FLAG="--no-xdp"
    fi
fi

# Start the validator
nohup "$VALIDATOR_BIN" \
    --identity ~/.config/solana/identity.json \
    --vote-account "$VOTE_ACCOUNT" \
    --known-validator 2skZy1HiefFby6a8raendfWGKGRmpcDiwvuPj1v7atch \
    --known-validator 9zkHekQ7TS1JddcGMgMsZYDUc3xvGzUnXCAfKERvuwUR \
    --known-validator ErccS37ii8NbPjsDdGso93vGj7rkF8WhuCV7GhoWmqsS \
    --known-validator 8MUdMKKnod3zD1errE1jjeswLtuZ7jNiTvN2EC5cqbCG \
    --known-validator 3ka4FFFTm3YgTJ17598ApHuzxELd7PcHnHQsY8uqbDsu \
    --known-validator wwcXJz47MTnZacxJ4WSxbhtKuiZvHVqDrBbNCCpjVp1 \
    --accounts "$ACCOUNTS_DIR" \
    --accounts-db-cache-limit-mb 10000 \
    $DIRECT_IO_FLAG \
    $XDP_FLAG \
    --only-known-rpc \
    --log ~/x1/log.txt \
    --ledger ~/x1/ledger \
    --minimal-snapshot-download-speed 5000000 \
    --rpc-port 8899 \
    --full-rpc-api \
    --dynamic-port-range 8000-8030 \
    --entrypoint entrypoint0.mainnet.x1.xyz:8001 \
    --entrypoint entrypoint1.mainnet.x1.xyz:8001 \
    --entrypoint entrypoint2.mainnet.x1.xyz:8001 \
    --entrypoint entrypoint3.mainnet.x1.xyz:8001 \
    --wal-recovery-mode skip_any_corrupted_record \
    --limit-ledger-size 50000000 \
    --enable-rpc-transaction-history \
    --enable-extended-tx-metadata-storage \
    --rpc-pubsub-enable-block-subscription \
    --full-snapshot-interval-slots 5000 \
    --maximum-incremental-snapshots-to-retain 10 \
    --maximum-full-snapshots-to-retain 50 > ~/x1/log.txt 2>&1 &
VALIDATOR_PID=$!

# XDP can fail on a host that passes the check, for example if the network interface doesn't
# support it. The validator then exits soon after the start. Start it once more without XDP.
# Before XDP, it asks up to 4 entrypoints for its IP address, with a timeout of 5 seconds each.
if $USES_XDP; then
    for _ in {1..30}; do
        sleep 1
        kill -0 "$VALIDATOR_PID" 2>/dev/null || break
    done
    if ! kill -0 "$VALIDATOR_PID" 2>/dev/null; then
        wait "$VALIDATOR_PID"
        code=$?
        # 0 or a signal (128 and higher): it didn't fail by itself
        if [ "$code" -ne 0 ] && [ "$code" -lt 128 ]; then
            # The script that called this one can be gone, so don't stop on a closed pipe
            trap '' PIPE
            cp ~/x1/log.txt ~/x1/xdp_error.txt
            echo "The validator exited after a start with XDP. The log is in ~/x1/xdp_error.txt."
            XDP_FAILED=1 exec "$HOME/x1console/start_validator.sh"
        fi
    fi
fi
