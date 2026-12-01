// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

import {Script} from "forge-std/Script.sol";
import {console2 as console} from "forge-std/console2.sol";

import {NFTXSimpleFeeDistributor} from "@src/NFTXSimpleFeeDistributor.sol";
import {INFTXVaultFactory} from "@src/interface/INFTXVaultFactory.sol";

import {ProtocolFeeReceiverConfig} from "./ProtocolFeeReceiverConfig.sol";

/// @notice Places the 10% protocol fee allocation first (LP 72%, inventory 18%).
/// @dev Accepts either the legacy 80/20 state or an existing 72/18/10 state with protocol last.
/// Mainnet already has the latter state. This script reorders its three existing receivers.
/// At mainnet block 26534579 the distributor is 0xFD8a76dC204e461dB5da4f38687AdC9CC5ae4a86,
/// owned by Safe 0x673A039f6a959Fa9dB65D16781e6deFDe30375D9 (3 of 5 signatures).
/// The treasury is also the protocol receiver, so it can receive additional unstaked rewards.
/// Recheck the owner and current state before execution; no ownership transfer is required.
///
/// Simulate against live state and print the calls for a multisig batch (no transactions sent):
///   forge script script/addProtocolFeeReceiver.s.sol --rpc-url $MAINNET_RPC_URL
///
/// On mainnet, submit all six printed calls to the distributor, with value 0, in order as one
/// atomic batch from the owner Safe. A connected signer alone cannot make these owner calls.
/// Running run() only simulates; --broadcast does not turn its prank into a Safe transaction.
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

        console.log("Chain ID:", block.chainid);
        console.log("State block:", block.number);
        console.log("Send from owner:", owner);
        console.log("To NFTXSimpleFeeDistributor:", address(distributor));
        console.log("Treasury fallback:", distributor.treasury());
        console.log("Owner call count:", calls.length);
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
        return NFTXSimpleFeeDistributor(INFTXVaultFactory(factory).feeDistributor());
    }
}
