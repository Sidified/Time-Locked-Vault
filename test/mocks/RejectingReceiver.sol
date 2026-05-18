// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TimeLockedVault} from "../../src/TimeLockedVault.sol";

contract RejectingReceiver {
    TimeLockedVault private immutable i_vault;

    error RejectingReceiver__IDoNotAcceptETH();

    constructor(address vaultAddress) {
        i_vault = TimeLockedVault(vaultAddress);
    }

    /// @notice Deposit ETH into the vault. This contract becomes the depositor.
    function depositToVault(uint256 amount, uint256 lockDuration, address beneficiary, uint256 gracePeriod)
        external
        payable
    {
        i_vault.deposit{value: amount}(address(0), amount, lockDuration, beneficiary, gracePeriod);
    }

    /// @notice Try to withdraw — will fail because this contract rejects ETH below.
    function withdrawFromVault(uint256 depositId) external {
        i_vault.withdraw(depositId);
    }

    /// @dev The killer: any ETH sent here reverts. This is what triggers
    // TimeLockedVault__ETHTransferFailed in the vault's withdraw function.
    receive() external payable {
        revert RejectingReceiver__IDoNotAcceptETH();
    }
}
