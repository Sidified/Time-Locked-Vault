// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {VaultHandler} from "./handlers/VaultHandler.sol";
import {Test} from "forge-std/Test.sol";
import {TimeLockedVault} from "../src/TimeLockedVault.sol";

contract TimeLockedVaultInvariantTest is Test {
    TimeLockedVault vault;
    VaultHandler handler;

    address actor1 = makeAddr("actor1");
    address actor2 = makeAddr("actor2");
    address actor3 = makeAddr("actor3");

    function setUp() external {
        vault = new TimeLockedVault();

        address[] memory actors = new address[](3);
        actors[0] = actor1;
        actors[1] = actor2;
        actors[2] = actor3;

        handler = new VaultHandler(vault, actors);

        // Tell Foundry to only call functions on the handler, not the vault directly
        targetContract(address(handler));
    }

    /// @notice The vault's ETH balance must always equal our off-chain accounting.
    function invariant_VaultEthBalanceMatchesAccountedDeposits() external view {
        assertEq(
            address(vault).balance,
            handler.ghost_expectedEthBalance(),
            "Vault ETH balance must equal sum of unwithdrawn ETH deposits"
        );
    }
}
