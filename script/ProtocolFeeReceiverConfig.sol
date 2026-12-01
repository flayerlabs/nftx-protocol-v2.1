// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {NFTXSimpleFeeDistributor} from "@src/NFTXSimpleFeeDistributor.sol";
import {INFTXSimpleFeeDistributor} from "@src/interface/INFTXSimpleFeeDistributor.sol";

/// @notice Shared logic to allocate 10% of vault fees to the protocol fee receiver in slot 0.
/// @dev The protocol receiver is placed first so its allocation excludes rolled-over rewards: a staking
/// receiver without stakers rolls its share over to the *next* receiver in the list, so any slot
/// after a staking contract could receive more than its allocation. The remaining 90% keeps the
/// existing 80/20 LP/inventory ratio (72% / 18%), and the treasury remains the final fallback.
/// If the treasury is also the protocol receiver, it can still receive more than 10% in total.
abstract contract ProtocolFeeReceiverConfig {
    address internal constant PROTOCOL_FEE_RECEIVER = 0x1a18ab9c51CBb1EbB60a6f0D13d594F78a351559;

    uint256 internal constant OLD_LP_ALLOC = 0.8 ether;
    uint256 internal constant OLD_INVENTORY_ALLOC = 0.2 ether;

    uint256 internal constant PROTOCOL_ALLOC = 0.1 ether;
    uint256 internal constant LP_ALLOC = 0.72 ether;
    uint256 internal constant INVENTORY_ALLOC = 0.18 ether;

    /// @dev Accepts only the legacy 80/20 configuration or the existing 72/18/10 configuration
    /// with the protocol receiver last. Both must be unpaused and have no extra receivers.
    function _checkCurrentState(NFTXSimpleFeeDistributor distributor) internal view {
        require(!distributor.distributionPaused(), "Distribution is paused");
        require(distributor.allocTotal() == 1 ether, "Unexpected allocTotal");
        bool hasProtocolReceiver = _hasReceiver(distributor, 2);

        (uint256 alloc, address receiver, bool isContract) = distributor.feeReceivers(0);
        require(receiver == distributor.lpStaking(), "Slot 0 != lpStaking");
        require(alloc == (hasProtocolReceiver ? LP_ALLOC : OLD_LP_ALLOC), "Unexpected LP alloc");
        require(isContract, "LP receiver not flagged as contract");

        (alloc, receiver, isContract) = distributor.feeReceivers(1);
        require(receiver == distributor.inventoryStaking(), "Slot 1 != inventoryStaking");
        require(alloc == (hasProtocolReceiver ? INVENTORY_ALLOC : OLD_INVENTORY_ALLOC), "Unexpected inventory alloc");
        require(isContract, "Inventory receiver not flagged as contract");

        if (hasProtocolReceiver) {
            (alloc, receiver, isContract) = distributor.feeReceivers(2);
            require(receiver == PROTOCOL_FEE_RECEIVER, "Slot 2 != protocol");
            require(alloc == PROTOCOL_ALLOC, "Unexpected protocol alloc");
            require(!isContract, "Protocol receiver flagged as contract");
            require(!_hasReceiver(distributor, 3), "Unexpected fourth receiver");
        }
    }

    /// @dev Owner calls, in order, to be sent to the distributor. These should be executed
    /// atomically (e.g. a multisig batch); otherwise pause fee distribution around them.
    function _buildCalls(NFTXSimpleFeeDistributor distributor) internal view returns (bytes[] memory calls) {
        bool hasProtocolReceiver = _hasReceiver(distributor, 2);
        calls = new bytes[](hasProtocolReceiver ? 6 : 5);
        // Slot 0: protocol receiver. Not a contract receiver, so tokens are transferred directly.
        calls[0] = abi.encodeWithSelector(
            INFTXSimpleFeeDistributor.changeReceiverAddress.selector, uint256(0), PROTOCOL_FEE_RECEIVER, false
        );
        calls[1] =
            abi.encodeWithSelector(INFTXSimpleFeeDistributor.changeReceiverAlloc.selector, uint256(0), PROTOCOL_ALLOC);
        // Slot 1: LP staking (moved from slot 0).
        calls[2] = abi.encodeWithSelector(
            INFTXSimpleFeeDistributor.changeReceiverAddress.selector, uint256(1), distributor.lpStaking(), true
        );
        calls[3] = abi.encodeWithSelector(INFTXSimpleFeeDistributor.changeReceiverAlloc.selector, uint256(1), LP_ALLOC);
        // Slot 2: inventory staking (moved from slot 1).
        if (hasProtocolReceiver) {
            calls[4] = abi.encodeWithSelector(
                INFTXSimpleFeeDistributor.changeReceiverAddress.selector,
                uint256(2),
                distributor.inventoryStaking(),
                true
            );
            calls[5] = abi.encodeWithSelector(
                INFTXSimpleFeeDistributor.changeReceiverAlloc.selector, uint256(2), INVENTORY_ALLOC
            );
        } else {
            calls[4] = abi.encodeWithSelector(
                INFTXSimpleFeeDistributor.addReceiver.selector, INVENTORY_ALLOC, distributor.inventoryStaking(), true
            );
        }
    }

    function _execute(NFTXSimpleFeeDistributor distributor, bytes[] memory calls) internal {
        for (uint256 i; i < calls.length; ++i) {
            (bool success,) = address(distributor).call(calls[i]);
            require(success, "Distributor call failed");
        }
    }

    /// @dev Reverts unless the distributor is in the new 10/72/18 configuration.
    function _checkNewState(NFTXSimpleFeeDistributor distributor) internal view {
        require(!distributor.distributionPaused(), "Distribution is paused");
        require(distributor.allocTotal() == 1 ether, "Bad allocTotal");

        (uint256 alloc, address receiver, bool isContract) = distributor.feeReceivers(0);
        require(receiver == PROTOCOL_FEE_RECEIVER, "Slot 0 != protocol");
        require(alloc == PROTOCOL_ALLOC, "Bad protocol alloc");
        require(!isContract, "Protocol receiver flagged as contract");

        (alloc, receiver, isContract) = distributor.feeReceivers(1);
        require(receiver == distributor.lpStaking(), "Slot 1 != lpStaking");
        require(alloc == LP_ALLOC, "Bad LP alloc");
        require(isContract, "LP receiver not flagged as contract");

        (alloc, receiver, isContract) = distributor.feeReceivers(2);
        require(receiver == distributor.inventoryStaking(), "Slot 2 != inventoryStaking");
        require(alloc == INVENTORY_ALLOC, "Bad inventory alloc");
        require(isContract, "Inventory receiver not flagged as contract");
        require(!_hasReceiver(distributor, 3), "Unexpected fourth receiver");
    }

    function _hasReceiver(NFTXSimpleFeeDistributor distributor, uint256 index) private view returns (bool) {
        try distributor.feeReceivers(index) returns (uint256, address, bool) {
            return true;
        } catch {
            return false;
        }
    }
}
