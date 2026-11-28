// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";

import {NFTXSimpleFeeDistributor} from "@src/NFTXSimpleFeeDistributor.sol";
import {INFTXVaultFactory} from "@src/interface/INFTXVaultFactory.sol";

import {ProtocolFeeReceiverConfig} from "./ProtocolFeeReceiverConfig.sol";

/// @notice Routes 10% of all vault fees to the protocol fee receiver (LP 72%, inventory 18%).
///
/// Simulate against live state and print the calls for a multisig batch (no transactions sent):
///   forge script script/addProtocolFeeReceiver.s.sol --rpc-url $MAINNET_RPC_URL
///
/// Broadcast directly, only when the distributor owner is an EOA you control:
///   forge script script/addProtocolFeeReceiver.s.sol --sig "broadcast()" --rpc-url <rpc> --broadcast
contract AddProtocolFeeReceiver is Script, ProtocolFeeReceiverConfig {
    /// @dev Checks live state, prints the owner calls and simulates them as the owner.
    function run() external {
        NFTXSimpleFeeDistributor distributor = _distributor();
        _checkCurrentState(distributor);

        bytes[] memory calls = _buildCalls(distributor);
        address owner = distributor.owner();

        console.log("Send from owner:", owner);
        console.log("To NFTXSimpleFeeDistributor:", address(distributor));
        console.log("Calls (execute atomically, in order):");
        for (uint256 i; i < calls.length; ++i) {
            console.logBytes(calls[i]);
        }

        vm.startPrank(owner);
        _execute(distributor, calls);
        vm.stopPrank();

        _checkNewState(distributor);
        console.log("Simulation succeeded");
    }

    /// @dev The calls are separate transactions here, so distribution is paused around them
    /// (fees go to the treasury while paused) to avoid distributing with a partial config.
    function broadcast() external {
        NFTXSimpleFeeDistributor distributor = _distributor();
        _checkCurrentState(distributor);

        bytes[] memory calls = _buildCalls(distributor);

        vm.startBroadcast();
        distributor.pauseFeeDistribution(true);
        _execute(distributor, calls);
        distributor.pauseFeeDistribution(false);
        vm.stopBroadcast();

        _checkNewState(distributor);
    }

    /// @dev Reads the live distributor from the vault factory, as vaults do when charging fees.
    function _distributor() internal view returns (NFTXSimpleFeeDistributor) {
        address factory;
        if (block.chainid == 1) {
            factory = 0xBE86f647b167567525cCAAfcd6f881F1Ee558216;
        } else if (block.chainid == 42161 || block.chainid == 11155111) {
            factory = 0xE77b89FEc41A7b7dC74eb33602e82F0672FbB33C;
        } else {
            revert("Unsupported chain");
        }
        return
            NFTXSimpleFeeDistributor(
                INFTXVaultFactory(factory).feeDistributor()
            );
    }
}
