// SPDX-License-Identifier: MIT

pragma solidity ^0.8.0;

import "forge-std/Test.sol";
import {NFTXSimpleFeeDistributor} from "@src/NFTXSimpleFeeDistributor.sol";
import {ProtocolFeeReceiverConfig} from "../../script/ProtocolFeeReceiverConfig.sol";

contract MockVaultToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockVaultFactory {
    address public token;

    constructor(address _token) {
        token = _token;
    }

    function vault(uint256) external view returns (address) {
        return token;
    }
}

/// @dev Mimics NFTXLPStaking / NFTXInventoryStaking: pulls rewards, or refuses without stakers.
contract MockStaking {
    MockVaultToken token;
    bool public hasStakers = true;

    constructor(MockVaultToken _token) {
        token = _token;
    }

    function setHasStakers(bool _hasStakers) external {
        hasStakers = _hasStakers;
    }

    function receiveRewards(uint256, uint256 amount) external returns (bool) {
        if (!hasStakers) {
            return false;
        }
        token.transferFrom(msg.sender, address(this), amount);
        return true;
    }
}

abstract contract ProtocolFeeReceiverTestBase is Test, ProtocolFeeReceiverConfig {
    address constant TREASURY = address(0x7EA5);
    uint256 constant VAULT_ID = 0;

    MockVaultToken token;
    MockStaking lpStaking;
    MockStaking inventoryStaking;
    NFTXSimpleFeeDistributor distributor;

    function setUp() public {
        token = new MockVaultToken();
        lpStaking = new MockStaking(token);
        inventoryStaking = new MockStaking(token);

        // Same configuration as the deploy scripts: LP 80%, inventory 20%.
        distributor = new NFTXSimpleFeeDistributor();
        distributor.__SimpleFeeDistributor__init__(address(lpStaking), TREASURY);
        distributor.setNFTXVaultFactory(address(new MockVaultFactory(address(token))));
        distributor.setInventoryStakingAddress(address(inventoryStaking));
        distributor.addReceiver(OLD_INVENTORY_ALLOC, address(inventoryStaking), true);

        if (_startsWithProtocolReceiver()) {
            distributor.changeReceiverAlloc(0, LP_ALLOC);
            distributor.changeReceiverAlloc(1, INVENTORY_ALLOC);
            distributor.addReceiver(PROTOCOL_ALLOC, PROTOCOL_FEE_RECEIVER, false);
        }
    }

    function _startsWithProtocolReceiver() internal pure virtual returns (bool);

    function _configure() internal {
        _checkCurrentState(distributor);
        bytes[] memory calls = _buildCalls(distributor);
        assertEq(calls.length, _startsWithProtocolReceiver() ? 6 : 5);
        _execute(distributor, calls);
        _checkNewState(distributor);
    }

    function checkCurrentState() external view {
        _checkCurrentState(distributor);
    }

    function checkNewState() external view {
        _checkNewState(distributor);
    }

    function _distribute(uint256 amount) internal {
        token.mint(address(distributor), amount);
        distributor.distribute(VAULT_ID);
    }

    function testSplit() public {
        _configure();
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(address(lpStaking)), 720 ether);
        assertEq(token.balanceOf(address(inventoryStaking)), 180 ether);
        assertEq(token.balanceOf(TREASURY), 0);
        assertEq(token.balanceOf(address(distributor)), 0);
    }

    function testLpShareRollsToInventoryWithoutLpStakers() public {
        _configure();
        lpStaking.setHasStakers(false);
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(address(lpStaking)), 0);
        assertEq(token.balanceOf(address(inventoryStaking)), 900 ether);
        assertEq(token.balanceOf(TREASURY), 0);
    }

    function testInventoryShareGoesToTreasuryWithoutInventoryStakers() public {
        _configure();
        inventoryStaking.setHasStakers(false);
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(address(lpStaking)), 720 ether);
        assertEq(token.balanceOf(address(inventoryStaking)), 0);
        assertEq(token.balanceOf(TREASURY), 180 ether);
    }

    function testProtocolStillGetsOnlyTenPercentWithoutAnyStakers() public {
        _configure();
        lpStaking.setHasStakers(false);
        inventoryStaking.setHasStakers(false);
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(TREASURY), 900 ether);
        assertEq(token.balanceOf(address(distributor)), 0);
    }

    function testFuzzProtocolGetsExactlyTenPercent(uint128 amount) public {
        _configure();
        _distribute(amount);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), uint256(amount) / 10);
    }

    function testProtocolCanAlsoReceiveTreasuryFallback() public {
        distributor.setTreasuryAddress(PROTOCOL_FEE_RECEIVER);
        _configure();
        lpStaking.setHasStakers(false);
        inventoryStaking.setHasStakers(false);
        _distribute(1000 ether);

        // This is the live mainnet treasury configuration: total receipts can exceed 10%.
        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 1000 ether);
        assertEq(token.balanceOf(address(distributor)), 0);
    }

    function testRejectsPausedDistribution() public {
        distributor.pauseFeeDistribution(true);

        vm.expectRevert(bytes("Distribution is paused"));
        this.checkCurrentState();
    }

    function testRejectsUnexpectedAllocations() public {
        (uint256 lpAlloc,,) = distributor.feeReceivers(0);
        (uint256 inventoryAlloc,,) = distributor.feeReceivers(1);
        distributor.changeReceiverAlloc(0, lpAlloc - 1);
        distributor.changeReceiverAlloc(1, inventoryAlloc + 1);

        vm.expectRevert(bytes("Unexpected LP alloc"));
        this.checkCurrentState();
    }

    function testRejectsUnexpectedExtraReceiver() public {
        // A zero allocation keeps allocTotal unchanged, so the receiver guard must catch it.
        distributor.addReceiver(0, address(0xBAD), false);

        vm.expectRevert();
        this.checkCurrentState();
    }

    function testRejectsFourthReceiverAfterConfiguration() public {
        _configure();
        distributor.addReceiver(0, address(0xBAD), false);

        vm.expectRevert(bytes("Unexpected fourth receiver"));
        this.checkNewState();
    }

    function testRejectsRerunningConfiguration() public {
        _configure();

        vm.expectRevert(bytes("Slot 0 != lpStaking"));
        this.checkCurrentState();
    }

    function testNonOwnerCannotExecuteCalls() public {
        bytes[] memory calls = _buildCalls(distributor);

        vm.prank(address(0xBEEF));
        (bool success,) = address(distributor).call(calls[0]);

        assertFalse(success);
        _checkCurrentState(distributor);
    }
}

contract ProtocolFeeReceiverTest is ProtocolFeeReceiverTestBase {
    function _startsWithProtocolReceiver() internal pure override returns (bool) {
        return false;
    }
}

contract ExistingProtocolFeeReceiverTest is ProtocolFeeReceiverTestBase {
    function _startsWithProtocolReceiver() internal pure override returns (bool) {
        return true;
    }

    function testRejectsUnexpectedProtocolReceiver() public {
        distributor.changeReceiverAddress(2, address(0xBAD), false);

        vm.expectRevert(bytes("Slot 2 != protocol"));
        this.checkCurrentState();
    }

    function testRejectsProtocolReceiverFlaggedAsContract() public {
        distributor.changeReceiverAddress(2, PROTOCOL_FEE_RECEIVER, true);

        vm.expectRevert(bytes("Protocol receiver flagged as contract"));
        this.checkCurrentState();
    }
}
