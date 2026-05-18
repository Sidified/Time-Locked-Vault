// SPDX-License-Identifier: MIT

// Layout of Contract:
// version
// imports
// interfaces, libraries, contracts
// errors
// Type declarations
// State variables
// Events
// Modifiers
// Functions
// Layout of Functions:
// constructor
// receive function (if exists)
// fallback function (if exists)
// external
// public
// internal
// private
// view & pure functions

pragma solidity ^0.8.20;
import {ReentrancyGuard} from "@openzeppelin-contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin-contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin-contracts/token/ERC20/utils/SafeERC20.sol";

contract TimeLockedVault is ReentrancyGuard {
    //// ERRORS ////
    error TimeLockedVault__DepositAmountMustBeNonZero();
    error TimeLockedVault__LockDurationMustBeNonZero();
    error TimeLockedVault__DepositorCannotBeTheBeneficiary();
    error TimeLockedVault__VaultLockTimeHasNotPassedYet();
    error TimeLockedVault__BeneficiaryUnLockTimeHasNotPassedYet();
    error TimeLockedVault__DepositDoesNotExist();
    error TimeLockedVault__DepositAlreadyWithdrawn();
    error TimeLockedVault__NotAnAssignedBeneficiary();
    error TimeLockedVault__BeneficiaryDoesNotExistForThisDeposit();
    error TimeLockedVault__InvalidAmountSent();
    error TimeLockedVault__ETHTransferFailed();
    error TimeLockedVault__FeeOnTransferNotSupported();

    //// TYPE DECLARATION ////
    struct Deposit {
        address depositor;
        address token;
        uint256 amount;
        uint256 unlockTime;
        address beneficiary;
        uint256 beneficiaryUnlockTime;
        bool withdrawn;
    }

    //// STATE VARIABLES ////
    mapping(address => mapping(uint256 => Deposit)) private s_deposits;
    mapping(address => uint256) private s_depositCount;

    //// EVENTS ////
    event Deposited(
        address indexed depositor,
        uint256 indexed depositId,
        address token,
        uint256 amount,
        uint256 unlockTime,
        address beneficiary,
        uint256 beneficiaryUnlockTime
    );

    event Withdrawn(
        address indexed depositor, uint256 indexed depositId, address indexed claimedBy, address token, uint256 amount
    );

    //// FUNCTIONS ////

    //// EXTERNAL FUNCTIONS ////
    function deposit(
        address token,
        uint256 amount,
        uint256 lockDuration,
        address beneficiary,
        uint256 beneficiaryGracePeriod
    ) external payable nonReentrant {
        //// CHECKS ////

        if (amount == 0) revert TimeLockedVault__DepositAmountMustBeNonZero();
        if (lockDuration == 0) revert TimeLockedVault__LockDurationMustBeNonZero();
        if (beneficiary == msg.sender) revert TimeLockedVault__DepositorCannotBeTheBeneficiary();

        if (token == address(0)) {
            // ETH Check //
            if (msg.value != amount) revert TimeLockedVault__InvalidAmountSent();
        } else {
            // ERC20 Check //
            if (msg.value != 0) revert TimeLockedVault__InvalidAmountSent();
        }

        //// EFFECTS ////

        uint256 unlockTime = block.timestamp + lockDuration;
        uint256 beneficiaryUnlockTime = unlockTime + beneficiaryGracePeriod;
        uint256 newId = s_depositCount[msg.sender];

        s_deposits[msg.sender][newId] = Deposit({
            depositor: msg.sender,
            token: token, // This naturally handles both address(0) and the ERC20 address
            amount: amount, // Safe to use because of our msg.value checks above
            unlockTime: unlockTime,
            beneficiary: beneficiary,
            beneficiaryUnlockTime: beneficiaryUnlockTime,
            withdrawn: false
        });

        s_depositCount[msg.sender] = newId + 1;

        //// INTERACTIONS ////

        // We only need an external interaction if it's an ERC20 token.
        // If it's ETH, the `msg.value` is already sitting in the contract's balance.

        if (token != address(0)) {
            // FoT (Fee on Transfer) detection: measure actual received amount and revert if it differs.
            // This requires reading balance after the transfer, which technically
            // follows the external call. Safe due to `nonReentrant`.
            uint256 balanceBefore = IERC20(token).balanceOf(address(this));
            SafeERC20.safeTransferFrom(IERC20(token), msg.sender, address(this), amount);
            if (IERC20(token).balanceOf(address(this)) - balanceBefore != amount) {
                revert TimeLockedVault__FeeOnTransferNotSupported();
            }
        }

        //// EMIT ////
        emit Deposited(msg.sender, newId, token, amount, unlockTime, beneficiary, beneficiaryUnlockTime);
    }

    function withdraw(uint256 depositId) external nonReentrant {
        //// CHECKS ////

        // Existence check: depositId must be within the range of IDs the caller has used.
        // Because `s_deposits` is keyed by msg.sender, there's no way for a caller to
        // access another user's deposits through this mapping — the storage layout
        // itself provides authorization. No separate "is this your deposit" check needed.
        if (depositId >= s_depositCount[msg.sender]) {
            revert TimeLockedVault__DepositDoesNotExist();
        }

        // Take a storage reference (not memory copy) because we need to mutate `withdrawn`.
        // A `Deposit memory d` would be a copy — writes to it wouldn't affect storage.
        Deposit storage d = s_deposits[msg.sender][depositId];

        if (d.withdrawn == true) revert TimeLockedVault__DepositAlreadyWithdrawn();

        // Note `<` not `<=`: if block.timestamp == unlockTime, the lock has expired
        // and withdrawal is allowed. The boundary case (exact equality) is inclusive.
        if (block.timestamp < d.unlockTime) {
            revert TimeLockedVault__VaultLockTimeHasNotPassedYet();
        }

        //// EFFECTS ////

        // Footgun warning: this MUST be `=` (assignment), not `==` (comparison).
        // The latter compiles cleanly, does nothing, and creates a double-withdraw bug.
        d.withdrawn = true;

        //// INTERACTIONS ////

        if (d.token != address(0)) {
            // For ERC20s, the vault is sending FROM its own balance — so safeTransfer,
            // not safeTransferFrom.
            SafeERC20.safeTransfer(IERC20(d.token), msg.sender, d.amount);
        } else {
            (bool ok,) = msg.sender.call{value: d.amount}("");
            if (!ok) revert TimeLockedVault__ETHTransferFailed();
        }

        //// EMIT ////
        emit Withdrawn(msg.sender, depositId, msg.sender, d.token, d.amount);
    }

    function claimAsBeneficiary(address depositor, uint256 depositId) external nonReentrant {
        //// CHECKS ////
        if (depositId >= s_depositCount[depositor]) {
            revert TimeLockedVault__DepositDoesNotExist();
        }
        Deposit storage d = s_deposits[depositor][depositId];
        if (d.withdrawn == true) revert TimeLockedVault__DepositAlreadyWithdrawn();
        if (d.beneficiary == address(0)) revert TimeLockedVault__BeneficiaryDoesNotExistForThisDeposit();
        if (d.beneficiary != msg.sender) revert TimeLockedVault__NotAnAssignedBeneficiary();
        if (block.timestamp < d.beneficiaryUnlockTime) revert TimeLockedVault__BeneficiaryUnLockTimeHasNotPassedYet();

        //// EFFECTS ////
        d.withdrawn = true;

        //// INTERACTIONS ////
        if (d.token == address(0)) {
            (bool ok,) = msg.sender.call{value: d.amount}("");
            if (!ok) revert TimeLockedVault__ETHTransferFailed();
        } else {
            SafeERC20.safeTransfer(IERC20(d.token), msg.sender, d.amount);
        }

        //// EMIT ////
        emit Withdrawn(depositor, depositId, msg.sender, d.token, d.amount);
    }

    //// VIEW FUNCTIONS ////
    function getDepositCount(address user) external view returns (uint256) {
        return s_depositCount[user];
    }

    function getDeposit(address user, uint256 depositId) external view returns (Deposit memory) {
        if (depositId >= s_depositCount[user]) {
            revert TimeLockedVault__DepositDoesNotExist();
        }
        return s_deposits[user][depositId];
    }

    function getAllDeposits(address user) external view returns (Deposit[] memory) {
        uint256 totalDeposits = s_depositCount[user];
        // Memory arrays have a fixed length set at allocation. We pre-size to totalDeposits.
        Deposit[] memory userDeposits = new Deposit[](totalDeposits);

        for (uint256 i = 0; i < totalDeposits; i++) {
            userDeposits[i] = s_deposits[user][i];
        }

        return userDeposits;
    }
}

