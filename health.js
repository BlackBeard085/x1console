const fs = require('fs');
const { execFile } = require('child_process');
const colors = require('colors'); // Import colors

// ANSI Escape Codes
const ORANGE = '\x1b[38;5;214m'; // A custom ANSI escape code for orange
const RESET = '\x1b[0m'; // To reset the color

// autopilot.sh restarts the validator whenever this script prints "WARNING".
// Only print it when the validator is confirmed down or delinquent. A failed or
// timed-out RPC call means "unknown", which must never restart a healthy validator.
const ATTEMPTS = 3;
const RETRY_DELAY_MS = 20000;
const COMMAND_TIMEOUT_MS = 60000;
// Used only when the solana CLI points at the validator's own local RPC, so that a
// busy or restarting local RPC doesn't look like an outage. Testnet operators with a
// local CLI URL can set X1_HEALTH_FALLBACK_RPC=https://rpc.testnet.x1.xyz
const FALLBACK_RPC = process.env.X1_HEALTH_FALLBACK_RPC || 'https://rpc.mainnet.x1.xyz';

// Load wallet addresses from a JSON file
function loadWallets() {
    const CONFIG_FILE = 'wallets.json';
    if (fs.existsSync(CONFIG_FILE)) { // Check if the file exists
        try {
            const data = fs.readFileSync(CONFIG_FILE); // Read the file
            return JSON.parse(data); // Parse the JSON data into an object
        } catch (error) {
            console.error('Error reading wallets.json:', error.message);
            return null; // Return null if there is an error
        }
    } else {
        console.error(`${CONFIG_FILE} does not exist.`);
        return null; // Return null if file does not exist
    }
}

// Run a command without a shell; never rejects
function run(cmd, args) {
    return new Promise((resolve) => {
        execFile(cmd, args, { timeout: COMMAND_TIMEOUT_MS, maxBuffer: 64 * 1024 * 1024 }, (error, stdout, stderr) => {
            resolve({ error, stdout: stdout || '', stderr: stderr || '' });
        });
    });
}

// Is a tachyon-validator process running on this machine?
async function validatorProcessRunning() {
    const { error } = await run('pgrep', ['-f', 'bin/tachyon-validator']);
    return !error;
}

// RPC URL from the solana CLI config (the same one `solana validators` uses by default)
async function configuredRpcUrl() {
    const { stdout } = await run('solana', ['config', 'get']);
    const line = stdout.split('\n').find(l => l.startsWith('RPC URL:'));
    return line ? line.slice('RPC URL:'.length).trim() : '';
}

function isLocalUrl(url) {
    return /^https?:\/\/(127\.0\.0\.1|localhost)(:|\/|$)/.test(url);
}

// Ask one RPC endpoint for the validator list and classify our identity:
// active | delinquent | missing (list fetched, identity absent) | unknown (RPC failed)
async function checkVia(url, identityAddress) {
    const args = ['validators'];
    if (url) {
        args.push('--url', url);
    }
    const { error, stdout, stderr } = await run('solana', args);
    if (error || !stdout.trim()) {
        const why = error && error.killed ? 'timed out' : (stderr.trim().split('\n')[0] || (error ? error.message.split('\n')[0] : 'empty output'));
        return { state: 'unknown', detail: why };
    }
    const line = stdout.split('\n').find(l => l.includes(identityAddress));
    if (!line) {
        return { state: 'missing', detail: 'identity not in validator list' };
    }
    return { state: line.includes('⚠️') ? 'delinquent' : 'active', line };
}

function describe(name, result) {
    return `${name}=${result.state}${result.detail ? ' (' + result.detail + ')' : ''}`;
}

function report(identityAddress, healthy, rawLine, note) {
    if (rawLine) {
        console.log(`Raw Validator Information:\n${rawLine}`);
    }
    console.log(`Validator Health Report for Identity: ${identityAddress}`);
    console.log(`- Status: ${healthy ? 'Active'.green : 'Delinquent'.red}`);
    if (note) {
        console.log(note);
    }
    console.log();
}

// Function to check validator health
async function checkValidatorHealth(identityAddress) {
    try {
        const primaryUrl = await configuredRpcUrl();
        const useFallback = isLocalUrl(primaryUrl) && FALLBACK_RPC !== primaryUrl;
        const history = [];

        for (let attempt = 1; attempt <= ATTEMPTS; attempt++) {
            if (!(await validatorProcessRunning())) {
                report(identityAddress, false, null, `${ORANGE}WARNING! No tachyon-validator process is running. ACTION REQUIRED.${RESET}`);
                return;
            }

            const primary = await checkVia(primaryUrl, identityAddress);
            if (primary.state === 'active') {
                report(identityAddress, true, primary.line);
                return;
            }

            let fallback = null;
            if (useFallback) {
                fallback = await checkVia(FALLBACK_RPC, identityAddress);
                if (fallback.state === 'active') {
                    report(identityAddress, true, fallback.line, `Note: local RPC check was ${primary.state}; ${FALLBACK_RPC} shows the validator active.`);
                    return;
                }
            }

            history.push({ primary, fallback });
            console.log(`Health check attempt ${attempt}/${ATTEMPTS}: ${describe('rpc', primary)}${fallback ? ', ' + describe('fallback', fallback) : ''}`);
            if (attempt < ATTEMPTS) {
                await new Promise(res => setTimeout(res, RETRY_DELAY_MS));
            }
        }

        // No attempt showed the validator active. Flag it only if every attempt got a
        // definite answer: delinquent or not listed from the configured RPC, or
        // delinquent from the fallback. ("Not listed" from the fallback doesn't count,
        // because the fallback might be a different cluster.)
        const confirmed = history.every(h =>
            h.primary.state === 'delinquent' || h.primary.state === 'missing' ||
            (h.fallback && h.fallback.state === 'delinquent'));
        const last = history[history.length - 1];

        if (confirmed) {
            const rawLine = last.primary.line || (last.fallback && last.fallback.line);
            const why = last.primary.state === 'missing' && !rawLine
                ? 'Identity address was not found on X1 validators'
                : 'Validator is delinquent';
            report(identityAddress, false, rawLine, `${ORANGE}WARNING! ${why} (confirmed ${ATTEMPTS} times). ACTION REQUIRED.${RESET}`);
        } else {
            console.log(`Validator Health Report for Identity: ${identityAddress}`);
            console.log('- Status: Unknown (RPC check failed, validator process is running). Not flagging as delinquent.');
            console.log();
        }
    } catch (error) {
        console.error('Error fetching validator information:', error);
    }
}

// Main function to run the program
async function main() {
    const wallets = loadWallets(); // Load wallet addresses from JSON file
    if (wallets) {
        const identityWallet = wallets.find(wallet => wallet.name === 'Identity'); // Find the Identity wallet

        if (identityWallet) {
            await checkValidatorHealth(identityWallet.address); // Check the validator health
        } else {
            console.error('Identity wallet not found in wallets.json');
        }
    } else {
        console.error('No wallets found. Please run Check Balances first.');
    }
}

// Start the program
main().catch(console.error); // Handle errors globally for the main execution.
