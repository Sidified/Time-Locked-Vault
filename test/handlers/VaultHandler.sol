// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {TimeLockedVault} from "../../src/TimeLockedVault.sol";

/// @notice Handler for invariant testing of TimeLockedVault.
/// @dev Wraps the vault and provides bounded entry points for the invariant
///      framework to call randomly. Tracks the expected ETH balance off-chain
///      so the invariant test can compare to the actual on-chain balance.
contract VaultHandler is Test {
    TimeLockedVault public vault;

    // Pool of actors that interact with the vault
    address[] public actors;

    // Off-chain accounting: how much ETH should the vault hold?
    uint256 public ghost_expectedEthBalance;

    // Tracking for stats / debugging
    uint256 public ghost_depositCalls;
    uint256 public ghost_withdrawCalls;
    uint256 public ghost_skippedWithdraws;

    constructor(TimeLockedVault _vault, address[] memory _actors) {
        vault = _vault;
        actors = _actors;
    }

    /// @notice Bounded deposit. The invariant framework will call this with
    ///         random parameters; we constrain them to realistic ranges.
    function deposit(uint256 actorSeed, uint96 amount, uint96 lockDuration) external {
        // Pick an actor deterministically from the seed
        address actor = actors[actorSeed % actors.length];

        // Bound inputs to valid ranges
        amount = uint96(bound(amount, 1, 100 ether));
        lockDuration = uint96(bound(lockDuration, 1, 365 days));

        // Make sure the actor has enough ETH
        vm.deal(actor, actor.balance + amount);

        // Execute the deposit
        vm.prank(actor);
        vault.deposit{value: amount}(address(0), amount, lockDuration, address(0), 0);

        // Update ghost accounting
        ghost_expectedEthBalance += amount;
        ghost_depositCalls++;
    }

    /// @notice Bounded withdraw. Tries to withdraw a random deposit from a random actor.
    function withdraw(uint256 actorSeed, uint256 depositIdSeed, uint256 timeSkip) external {
        address actor = actors[actorSeed % actors.length];

        // If actor has no deposits, skip (can't withdraw nothing)
        uint256 count = vault.getDepositCount(actor);
        if (count == 0) {
            ghost_skippedWithdraws++;
            return;
        }

        uint256 depositId = depositIdSeed % count;
        TimeLockedVault.Deposit memory d = vault.getDeposit(actor, depositId);

        // If already withdrawn, skip
        if (d.withdrawn) {
            ghost_skippedWithdraws++;
            return;
        }

        // Warp forward enough to unlock the deposit. Bound timeSkip so we don't
        // skip ridiculous amounts of time.
        timeSkip = bound(timeSkip, 0, 365 days);
        vm.warp(d.unlockTime + timeSkip);

        // Execute the withdraw
        vm.prank(actor);
        vault.withdraw(depositId);

        // Update ghost accounting
        ghost_expectedEthBalance -= d.amount;
        ghost_withdrawCalls++;
    }
}
