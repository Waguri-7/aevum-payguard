// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console} from "forge-std/Script.sol";
import {PayGuardEscrow} from "../src/PayGuardEscrow.sol";

/// @notice Deploys PayGuardEscrow against the real tUSD8 on QDay Aevum testnet (44005).
/// @dev Run with: forge script script/Deploy.s.sol --rpc-url aevum --legacy --broadcast
contract Deploy is Script {
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (PayGuardEscrow escrow) {
        vm.startBroadcast();
        escrow = new PayGuardEscrow(TUSD8);
        vm.stopBroadcast();
        console.log("PayGuardEscrow:", address(escrow));
    }
}
