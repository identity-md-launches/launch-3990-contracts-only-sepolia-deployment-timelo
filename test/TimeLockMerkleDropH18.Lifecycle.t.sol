// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH18} from "../src/TimeLockMerkleDropH18.sol";
import {RejectsEth} from "./utils/DropFixtures.sol";
import {ClaimTree} from "./utils/ClaimTree.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

contract TimeLockMerkleDropH18LifecycleTest is ClaimTree {
    address private alice = makeAddr("alice");
    address private bob = makeAddr("bob");

    function test_ownerCannotPauseMintUpgradeOrChangeTheDrop() public {
        TimeLockMerkleDropH18 drop = new TimeLockMerkleDropH18();
        vm.warp(UNLOCK_AT);
        vm.startPrank(OWNER);
        _expectMissing(drop, abi.encodeWithSignature("pause()"));
        _expectMissing(drop, abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        _expectMissing(drop, abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(drop), bytes("")));
        _expectMissing(drop, abi.encodeWithSignature("transferOwnership(address)", alice));
        _expectMissing(drop, abi.encodeWithSignature("setMerkleRoot(bytes32)", keccak256("replacement")));
        _expectMissing(drop, abi.encodeWithSignature("setFee(uint256)", 1));
        vm.stopPrank();

        assertEq(drop.owner(), OWNER);
        assertEq(drop.MERKLE_ROOT(), MERKLE_ROOT);
        assertEq(drop.totalSupply(), 0);
        assertTrue(drop.isWindowOpen());
    }

    function _expectMissing(TimeLockMerkleDropH18 drop, bytes memory data) private {
        (bool ok, bytes memory reason) = address(drop).call(data);
        assertFalse(ok, "unexpected privileged entry point");
        assertEq(reason.length, 0, "expected the unknown-selector revert");
    }

    /// @dev Independent random indices almost never land in the same word. Vary one bit of
    /// the word number and one bit of the offset to exercise all four combinations.
    function testFuzz_bitmapWordAndOffsetAreIndependent(uint256 index, uint8 wordBit, uint8 offsetBit) public {
        (TimeLockMerkleDropH18 drop, bytes32[] memory leaves) = _deployWithLeaves(4);
        uint256 wordMask = uint256(1) << bound(wordBit, 8, 255);
        uint256 offsetMask = uint256(1) << bound(offsetBit, 0, 7);
        uint256 sameWord = index ^ offsetMask;
        uint256 sameOffset = index ^ wordMask;
        uint256 unused = sameOffset ^ offsetMask;

        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        drop.claim(index, leaves[0], MerkleTreeLib.proof(leaves, 0));
        assertFalse(drop.isClaimed(sameWord));
        assertFalse(drop.isClaimed(sameOffset));

        vm.startPrank(bob);
        drop.claim(sameWord, leaves[1], MerkleTreeLib.proof(leaves, 1));
        drop.claim(sameOffset, leaves[2], MerkleTreeLib.proof(leaves, 2));
        // An unused leaf with its own proof: only the claimed index can refuse it.
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, 3);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        drop.claim(index, leaves[3], proof);
        vm.stopPrank();

        assertTrue(drop.isClaimed(index));
        assertTrue(drop.isClaimed(sameWord));
        assertTrue(drop.isClaimed(sameOffset));
        assertFalse(drop.isClaimed(unused));
        (address original,,) = drop.claimRecord(index);
        (address untouched, bytes32 leaf, uint64 at) = drop.claimRecord(unused);
        assertEq(original, alice);
        assertEq(untouched, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(at, 0);
    }

    /// @dev Two distinct leaves in the same bitmap word. Use the existing local tree fixture
    /// so that a record which stores the root or a different claimant's leaf is observable.
    function test_firstAndLastSecond_preserveDistinctRecordsThroughSweep() public {
        uint256 last = type(uint256).max;
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = keccak256(abi.encode(last - 1, alice));
        leaves[1] = keccak256(abi.encode(last, bob));
        bytes32[] memory aliceProof = MerkleTreeLib.proof(leaves, 0);
        bytes32[] memory bobProof = MerkleTreeLib.proof(leaves, 1);
        TimeLockMerkleDropH18 drop = _deployWithRoot(MerkleTreeLib.root(leaves));
        vm.deal(address(drop), 1 wei);

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(last - 1, leaves[0], aliceProof);

        vm.warp(UNLOCK_AT);
        _claimAndCheckLog(drop, alice, last - 1, leaves[0], aliceProof, uint64(UNLOCK_AT));
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(last, leaves[1], _noProof());
        assertFalse(drop.isClaimed(last));

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(last - 1, leaves[1], bobProof);
        _claimAndCheckLog(drop, bob, last, leaves[1], bobProof, uint64(EXPIRES_AT - 1));
        assertEq(address(drop).balance, 1 wei);
        assertEq(drop.totalSupply(), 0);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.DropExpired.selector);
        vm.prank(alice);
        drop.claim(last, leaves[0], _noProof());
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 wei);
        assertEq(address(drop).balance, 0);

        assertTrue(drop.isClaimed(last - 1));
        assertTrue(drop.isClaimed(last));
        assertFalse(drop.isClaimed(last - 2));
        (address first, bytes32 firstLeaf, uint64 opened) = drop.claimRecord(last - 1);
        (address second, bytes32 secondLeaf, uint64 closed) = drop.claimRecord(last);
        assertEq(first, alice);
        assertEq(firstLeaf, leaves[0]);
        assertEq(opened, UNLOCK_AT);
        assertEq(second, bob);
        assertEq(secondLeaf, leaves[1]);
        assertEq(closed, EXPIRES_AT - 1);
    }

    // Check the wire format independently of the event declaration in the implementation.
    function _claimAndCheckLog(
        TimeLockMerkleDropH18 drop,
        address claimant,
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof,
        uint64 at
    ) private {
        vm.recordLogs();
        vm.prank(claimant);
        drop.claim(index, leaf, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(18)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(claimant))));
        assertEq(logs[0].data, abi.encode(leaf, at));
    }

    /// @dev ETH at the predicted address predates receive(). The sweep must include
    /// that ETH as well as later deposits, even after a recipient refused payment.
    function testFuzz_prefundedCreate2_sweepAllAndRetry(bytes32 salt, uint96 prefund, uint96 deposit) public {
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT);
        bytes32 initHash = keccak256(type(TimeLockMerkleDropH18).creationCode);
        address predicted = vm.computeCreate2Address(salt, initHash, address(this));
        vm.deal(predicted, prefund);
        TimeLockMerkleDropH18 drop = new TimeLockMerkleDropH18{salt: salt}();
        assertEq(address(drop), predicted);
        assertEq(drop.owner(), OWNER);
        assertEq(address(drop).balance, prefund);

        vm.deal(alice, deposit);
        vm.prank(alice);
        (bool ok,) = predicted.call{value: deposit}("");
        assertTrue(ok);
        uint256 total = uint256(prefund) + deposit;
        assertEq(predicted.balance, total);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.NotExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));

        vm.warp(EXPIRES_AT);
        // An intermediary cannot use the transaction origin's authority.
        vm.expectRevert(TimeLockMerkleDropH18.NotOwner.selector);
        vm.prank(alice, OWNER);
        drop.sweepAfterExpiry(payable(alice));

        address payable refuser = payable(address(new RejectsEth()));
        vm.expectRevert(TimeLockMerkleDropH18.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(refuser);
        assertEq(predicted.balance, total);
        assertEq(alice.balance, 0);
        assertEq(refuser.balance, 0);

        vm.expectEmit(true, false, false, true, predicted);
        emit TimeLockMerkleDropH18.ExpiredBalanceSwept(bob, total);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, total);
        assertEq(predicted.balance, 0);
    }
}
