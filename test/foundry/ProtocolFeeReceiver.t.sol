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

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) external returns (bool) {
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

contract ProtocolFeeReceiverTest is Test, ProtocolFeeReceiverConfig {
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
        distributor.__SimpleFeeDistributor__init__(
            address(lpStaking),
            TREASURY
        );
        distributor.setNFTXVaultFactory(
            address(new MockVaultFactory(address(token)))
        );
        distributor.setInventoryStakingAddress(address(inventoryStaking));
        distributor.addReceiver(
            OLD_INVENTORY_ALLOC,
            address(inventoryStaking),
            true
        );

        _checkCurrentState(distributor);
        _execute(distributor, _buildCalls(distributor));
        _checkNewState(distributor);
    }

    function _distribute(uint256 amount) internal {
        token.mint(address(distributor), amount);
        distributor.distribute(VAULT_ID);
    }

    function testSplit() public {
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(address(lpStaking)), 720 ether);
        assertEq(token.balanceOf(address(inventoryStaking)), 180 ether);
        assertEq(token.balanceOf(TREASURY), 0);
        assertEq(token.balanceOf(address(distributor)), 0);
    }

    function testLpShareRollsToInventoryWithoutLpStakers() public {
        lpStaking.setHasStakers(false);
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(address(lpStaking)), 0);
        assertEq(token.balanceOf(address(inventoryStaking)), 900 ether);
        assertEq(token.balanceOf(TREASURY), 0);
    }

    function testInventoryShareGoesToTreasuryWithoutInventoryStakers() public {
        inventoryStaking.setHasStakers(false);
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(address(lpStaking)), 720 ether);
        assertEq(token.balanceOf(address(inventoryStaking)), 0);
        assertEq(token.balanceOf(TREASURY), 180 ether);
    }

    function testProtocolStillGetsOnlyTenPercentWithoutAnyStakers() public {
        lpStaking.setHasStakers(false);
        inventoryStaking.setHasStakers(false);
        _distribute(1000 ether);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), 100 ether);
        assertEq(token.balanceOf(TREASURY), 900 ether);
        assertEq(token.balanceOf(address(distributor)), 0);
    }

    function testFuzzProtocolGetsExactlyTenPercent(uint128 amount) public {
        _distribute(amount);

        assertEq(token.balanceOf(PROTOCOL_FEE_RECEIVER), uint256(amount) / 10);
    }
}
