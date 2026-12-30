const { exec } = require('child_process');
const os = require('os');

// Get the current user's username
const username = os.userInfo().username;

// Define the validator directory based on the current user
const validatorDirectory = `~/x1/`;

// Command to stop the validator
const stopCommand = 'tachyon-validator exit -f';

// New command to start the validator via an external script
const startCommand = `./start_validator.sh`;

// Check if the validator process is running. Port 8899 opens only after the snapshot
// download, so it can't tell. [b] keeps pgrep from finding the shell that runs it.
function isValidatorRunning() {
    return new Promise((resolve) => {
        exec("pgrep -f '[b]in/tachyon-validator'", (error, stdout) => {
            resolve(stdout.trim() !== ''); // Resolve true if output is not empty
        });
    });
}

// Execute the script
(async () => {
    try {
        const running = await isValidatorRunning();

        if (running) {
            console.log('Validator is running on port 8899. Stopping it now...');
            exec(`cd ${validatorDirectory} && ${stopCommand}`, (error, stdout, stderr) => {
                if (error) {
                    console.error(`Error stopping validator: ${stderr}`);
                } else {
                    console.log(stdout); // Output from the stop command
                }
            });
            console.log('Validator stopped.');
            // Wait a bit after stopping the validator
            console.log('Waiting 10 seconds before starting the validator...');
            await new Promise(res => setTimeout(res, 10000));
        } else {
            console.log('Validator is not currently running. Proceeding to start it.');
        }

        console.log('Starting the validator now...');
        exec(`${startCommand}`, { stdio: 'ignore' }, (error) => {
            if (error) {
                console.error(`Error starting validator: ${error.message}`);
            } else {
                console.log('Validator start command issued.');
            }
        });

        // Check if the validator has started successfully
        let attempts = 0;
        const maxAttempts = 10; // Maximum number of attempts to check the port
        const delayBetweenAttempts = 10; // Seconds to wait between checks

        while (attempts < maxAttempts) {
            await new Promise(res => setTimeout(res, delayBetweenAttempts * 1000));
            attempts++;
            const isRunning = await isValidatorRunning();

            if (isRunning) {
                console.log('Please wait 1-2 minutes approximately. Allowing time for console to sync with blockchain...');
            await new Promise(res => setTimeout(res, 99000));
                // It can exit soon after the start. Then report that it doesn't run
                if (!(await isValidatorRunning())) continue;
                console.log('Validator started successfully and is running on port 8899. If your validator status is still showing delinquent, please check logs for a slow snapshot download. Please wait for download to complete and confirming validator status before taking further action.');
                return; // Exit the script as the validator is now running
            }

            console.log(`Check ${attempts}: Validator not yet running...`);
        }

        console.log('Failed to start the validator. The validator process is not running. Please check logs for errors, remove ledger and try again.');

    } catch (error) {
        console.error('Failed to manage validator:', error);
    } finally {
        // Ensure the script exits when done
        process.exit();
    }
})();
