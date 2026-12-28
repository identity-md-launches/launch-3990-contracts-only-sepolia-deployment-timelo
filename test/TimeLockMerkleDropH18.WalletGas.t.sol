// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH18} from "../src/TimeLockMerkleDropH18.sol";
import {ClaimTree} from "./utils/ClaimTree.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev The vault logs the sweep before it sends ETH. Log the receipt too, so the
/// gas comparison observes delivery even if the vault's own event stays the same.
contract SweepRecipient {
    uint256 public received;

    event Received(address indexed from, uint256 amount);

    receive() external payable {
        received += msg.value;
        emit Received(msg.sender, msg.value);
    }
}

contract TimeLockMerkleDropH18WalletGasTest is ClaimTree, WalletGas {
    TimeLockMerkleDropH18 private drop;
    bytes32[] private leaves;
    address private user = makeAddr("depositor");

    function setUp() public {
        (drop, leaves) = _deployWithLeaves(5);
        vm.deal(user, 1 ether);
    }

    function test_walletGas_receive() public {
        assertSameAtWalletGas(user, address(drop), 1 ether, "");
    }

    function test_walletGas_claimInFreshAndOccupiedBitmapWords() public {
        vm.warp(UNLOCK_AT);
        bytes memory data = abi.encodeCall(drop.claim, (255, leaves[0], MerkleTreeLib.proof(leaves, 0)));
        assertSameAtWalletGas(user, address(drop), data);

        drop.claim(0, leaves[1], MerkleTreeLib.proof(leaves, 1));
        assertSameAtWalletGas(user, address(drop), data);
    }

    function test_walletGas_fundedSweepToContractAtExpiry() public {
        SweepRecipient recipient = new SweepRecipient();
        vm.prank(user);
        (bool funded,) = address(drop).call{value: 1 ether}("");
        assertTrue(funded);
        vm.warp(EXPIRES_AT);

        address payable to = payable(address(recipient));
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (to)));

        // The helper restores the initial state. Check the actual callback and balances as well.
        vm.prank(OWNER);
        drop.sweepAfterExpiry(to);
        assertEq(recipient.received(), 1 ether);
        assertEq(to.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }
}
