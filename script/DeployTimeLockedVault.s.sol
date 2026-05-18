// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {TimeLockedVault} from "../src/TimeLockedVault.sol";

contract DeployTimeLockedVault is Script {
    function run() external returns (TimeLockedVault) {
        vm.startBroadcast();
        TimeLockedVault vault = new TimeLockedVault();
        vm.stopBroadcast();

        console.log("TimeLockedVault deployed at:", address(vault));
        return vault;
    }
}
