// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin-contracts/token/ERC20/ERC20.sol";
import {TimeLockedVault} from "../../src/TimeLockedVault.sol";

/// @notice An ERC20 that attempts to re-enter the vault's withdraw function
///         during its own transfer. Used to verify the vault's nonReentrant
///         guard actually blocks recursive entry.
///
///         Attack flow:
///         1. Attacker deposits 1 token into the vault (normal deposit).
///         2. Lock expires.
///         3. Attacker calls vault.withdraw(0).
///         4. Vault calls SafeERC20.safeTransfer(this, attacker, 1 token).
///         5. This contract's `transfer` runs. It calls vault.withdraw(0) AGAIN.
///         6. Without nonReentrant, that second withdraw sees withdrawn==false
///            (effects not yet applied) and tries to drain the deposit again.
///         7. With nonReentrant, the second withdraw reverts. The first one
///            then also reverts (bubble up). Deposit stays safe.
contract ReentrantAttacker is ERC20 {
    TimeLockedVault private immutable i_vault;
    bool private s_attackInProgress;

    constructor(address vaultAddress) ERC20("Attacker Token", "ATK") {
        i_vault = TimeLockedVault(vaultAddress);
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @notice Initiates the attack: deposit then attempt-to-double-withdraw.
    function startAttack(uint256 amount, uint256 lockDuration, uint256 gracePeriod) external {
        // Approve the vault to pull our tokens
        _approve(address(this), address(i_vault), amount);

        // Deposit as ourselves (msg.sender to vault == address(this))
        i_vault.deposit(address(this), amount, lockDuration, address(0), gracePeriod);
    }

    function triggerWithdraw(uint256 depositId) external {
        s_attackInProgress = true;
        i_vault.withdraw(depositId);
        s_attackInProgress = false;
    }

    /// @dev Override transfer to re-enter the vault when called by the vault itself.
    function transfer(address to, uint256 amount) public override returns (bool) {
        // When the vault calls transfer (sending our deposit back), try to re-enter.
        if (s_attackInProgress && msg.sender == address(i_vault)) {
            i_vault.withdraw(0); // attempt re-entry; should revert
        }
        return super.transfer(to, amount);
    }
}
