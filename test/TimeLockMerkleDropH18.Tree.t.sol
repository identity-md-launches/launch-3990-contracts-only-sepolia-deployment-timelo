// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH18} from "../src/TimeLockMerkleDropH18.sol";
import {DropFixtures} from "./utils/DropFixtures.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Claims with real multi-level Merkle proofs, run against the shipped runtime bytecode with
/// only the MERKLE_ROOT constant swapped for the root of a tree built here (see DropFixtures).
/// @dev The leaf encoding below, keccak256(bytes.concat(keccak256(abi.encode(index, account)))), is this
/// suite's choice. The contract takes leaves already hashed and does not depend on any encoding.
contract TimeLockMerkleDropH18TreeTest is DropFixtures {
    uint256 internal constant LEAVES = 11; // odd on purpose: proofs have different lengths

    TimeLockMerkleDropH18 internal drop;
    bytes32[] internal leaves;
    address[] internal accounts;
    bytes32 internal treeRoot;

    function setUp() public {
        for (uint256 i; i < LEAVES; ++i) {
            address account = makeAddr(string.concat("claimant-", vm.toString(i)));
            accounts.push(account);
            leaves.push(_leaf(i, account));
        }
        treeRoot = MerkleTreeLib.root(leaves);
        drop = _deployWithRoot(treeRoot);
    }

    function _leaf(uint256 index, address account) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account))));
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(leaves, position);
    }

    // ---------------------------------------------------------------- the harness itself

    function test_harness_swapsOnlyTheRoot() public {
        TimeLockMerkleDropH18 original = new TimeLockMerkleDropH18();
        assertEq(original.MERKLE_ROOT(), MERKLE_ROOT);
        assertEq(drop.MERKLE_ROOT(), treeRoot);
        assertTrue(treeRoot != MERKLE_ROOT);

        assertEq(address(drop).code.length, address(original).code.length);
        assertEq(drop.DROP_HOUR(), DROP_HOUR);
        assertEq(drop.UNLOCK_AT(), UNLOCK_AT);
        assertEq(drop.EXPIRES_AT(), EXPIRES_AT);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.symbol(), "TLMD18");
        assertEq(drop.totalSupply(), 0);

        // The production root no longer verifies here, so every use of the constant was swapped.
        assertFalse(drop.verifyLeaf(MERKLE_ROOT, _noProof()));
        assertFalse(drop.verifyLeaf(treeRoot, _noProof()));
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        drop.claim(0, MERKLE_ROOT, _noProof());
    }

    function test_harness_treeProofsHaveDifferentLengths() public view {
        assertEq(_proof(0).length, 4);
        assertEq(_proof(10).length, 2);
    }

    // ---------------------------------------------------------------- verifyLeaf

    function test_verifyLeaf_acceptsEveryLeafWithItsProof() public view {
        for (uint256 i; i < LEAVES; ++i) {
            assertTrue(drop.verifyLeaf(leaves[i], _proof(i)));
        }
    }

    function testFuzz_verifyLeaf_rejectsALeafWithAnotherLeafsProof(uint256 a, uint256 b) public view {
        a = bound(a, 0, LEAVES - 1);
        b = bound(b, 0, LEAVES - 1);
        vm.assume(a != b);
        assertFalse(drop.verifyLeaf(leaves[a], _proof(b)));
    }

    // ---------------------------------------------------------------- claim

    function test_claim_everyLeaf_atUnlock() public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < LEAVES; ++i) {
            vm.expectEmit(true, true, true, true, address(drop));
            emit TimeLockMerkleDropH18.DropClaimed(18, i, accounts[i], leaves[i], uint64(UNLOCK_AT));
            vm.prank(accounts[i]);
            drop.claim(i, leaves[i], _proof(i));

            assertTrue(drop.isClaimed(i));
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(i);
            assertEq(claimant, accounts[i]);
            assertEq(leaf, leaves[i]);
            assertEq(claimedAt, UNLOCK_AT);
        }
        assertFalse(drop.isClaimed(LEAVES));
    }

    function test_claim_boundaries_withARealProof() public {
        bytes32[] memory proof = _proof(4);

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.NotYetUnlocked.selector);
        vm.prank(accounts[4]);
        drop.claim(4, leaves[4], proof);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.DropExpired.selector);
        vm.prank(accounts[4]);
        drop.claim(4, leaves[4], proof);

        vm.warp(EXPIRES_AT - 1);
        vm.prank(accounts[4]);
        drop.claim(4, leaves[4], proof);
        (address claimant,, uint64 claimedAt) = drop.claimRecord(4);
        assertEq(claimant, accounts[4]);
        assertEq(claimedAt, EXPIRES_AT - 1);

        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(accounts[4]);
        drop.claim(4, leaves[4], proof);
    }

    function testFuzz_claim_validProofInsideTheWindow(uint256 position, uint256 ts) public {
        position = bound(position, 0, LEAVES - 1);
        ts = bound(ts, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(ts);

        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.DropClaimed(18, position, accounts[position], leaves[position], uint64(ts));
        vm.prank(accounts[position]);
        drop.claim(position, leaves[position], _proof(position));

        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(position);
        assertEq(claimant, accounts[position]);
        assertEq(leaf, leaves[position]);
        assertEq(claimedAt, ts);

        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(accounts[position]);
        drop.claim(position, leaves[position], _proof(position));
    }

    function testFuzz_claim_validProofOutsideTheWindowReverts(uint256 position, uint256 ts) public {
        position = bound(position, 0, LEAVES - 1);
        ts = bound(ts, 0, type(uint64).max);
        vm.assume(ts < UNLOCK_AT || ts >= EXPIRES_AT);
        vm.warp(ts);

        vm.expectRevert(
            ts < UNLOCK_AT ? TimeLockMerkleDropH18.NotYetUnlocked.selector : TimeLockMerkleDropH18.DropExpired.selector
        );
        vm.prank(accounts[position]);
        drop.claim(position, leaves[position], _proof(position));
        assertFalse(drop.isClaimed(position));
    }

    function testFuzz_claim_tamperedProofReverts(uint256 position, uint256 element, uint8 bit) public {
        position = bound(position, 0, LEAVES - 1);
        bytes32[] memory proof = _proof(position);
        element = bound(element, 0, proof.length - 1);
        proof[element] ^= bytes32(uint256(1) << bit);

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(accounts[position]);
        drop.claim(position, leaves[position], proof);
        assertFalse(drop.isClaimed(position));
    }

    function testFuzz_claim_tamperedLeafReverts(uint256 position, uint8 bit) public {
        position = bound(position, 0, LEAVES - 1);
        bytes32 leaf = leaves[position] ^ bytes32(uint256(1) << bit);

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(accounts[position]);
        drop.claim(position, leaf, _proof(position));
        assertFalse(drop.isClaimed(position));
    }

    function test_claim_truncatedOrExtendedProofReverts() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);

        bytes32[] memory shorter = new bytes32[](proof.length - 1);
        bytes32[] memory longer = new bytes32[](proof.length + 1);
        for (uint256 i; i < proof.length; ++i) {
            if (i < shorter.length) shorter[i] = proof[i];
            longer[i] = proof[i];
        }
        longer[proof.length] = keccak256("extra");

        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        drop.claim(0, leaves[0], shorter);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        drop.claim(0, leaves[0], longer);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        drop.claim(0, leaves[0], _noProof());
    }

    // ---------------------------------------------------------------- what a leaf is and is not bound to

    /// @dev A leaf is spent by its first claim: the same (leaf, proof) cannot fill a second index, for the
    /// first claimant or for anyone else.
    function test_claim_oneLeafCannotFillSeveralIndices() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(2);

        vm.prank(accounts[2]);
        drop.claim(2, leaves[2], proof);
        assertTrue(drop.isLeafClaimed(leaves[2]));

        uint256[4] memory others = [uint256(0), 3, 999, type(uint256).max];
        for (uint256 i; i < others.length; ++i) {
            vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
            vm.prank(accounts[2]);
            drop.claim(others[i], leaves[2], proof);
            vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
            vm.prank(makeAddr("stranger"));
            drop.claim(others[i], leaves[2], proof);
            assertFalse(drop.isClaimed(others[i]));
        }

        // The holder of leaf 3 is not displaced from index 3.
        vm.prank(accounts[3]);
        drop.claim(3, leaves[3], _proof(3));
        (address claimant,,) = drop.claimRecord(3);
        assertEq(claimant, accounts[3]);
    }

    function testFuzz_claim_usedLeafRevertsAtAnyIndex(uint256 position, uint256 index, address who) public {
        position = bound(position, 0, LEAVES - 1);
        bytes32[] memory proof = _proof(position);
        vm.warp(UNLOCK_AT);
        vm.prank(accounts[position]);
        drop.claim(position, leaves[position], proof);

        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(who);
        drop.claim(index, leaves[position], proof);
        assertEq(drop.isClaimed(index), index == position);
    }

    /// @dev The tree root with an empty proof is refused: an account that knows only the public root
    /// records nothing, and every holder can still claim afterwards.
    function test_claim_rootWithEmptyProofIsRefused_andHoldersStillClaim() public {
        address stranger = makeAddr("stranger");
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < LEAVES; ++i) {
            vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
            vm.prank(stranger);
            drop.claim(i, treeRoot, _noProof());
        }
        for (uint256 i; i < LEAVES; ++i) {
            vm.prank(accounts[i]);
            drop.claim(i, leaves[i], _proof(i));
            (address claimant,,) = drop.claimRecord(i);
            assertEq(claimant, accounts[i]);
        }
    }

    // ---------------------------------------------------------------- known limits, pinned

    /// @dev KNOWN LIMIT. The contract receives leaves already hashed and does not know their encoding, so
    /// it cannot check that a leaf was built for the caller or for the index. Whoever first presents a
    /// verifying pair is recorded as the claimant, under the index they choose, and that spends the leaf.
    /// Documented in the README as an open decision for the requester; pinned here so it is visible.
    function test_knownLimit_callerAndIndexAreNotBoundToTheLeaf() public {
        vm.warp(UNLOCK_AT);
        address stranger = makeAddr("stranger");
        bytes32[] memory proof = _proof(2);

        // A copied (leaf, proof) is accepted from another account, here under another index.
        vm.prank(stranger);
        drop.claim(7, leaves[2], proof);
        (address claimant, bytes32 leaf,) = drop.claimRecord(7);
        assertEq(claimant, stranger);
        assertEq(leaf, leaves[2]);

        // The account the leaf was built for can no longer record it, at its own index or elsewhere.
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(accounts[2]);
        drop.claim(2, leaves[2], proof);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(accounts[2]);
        drop.claim(500, leaves[2], proof);

        // The holder of leaf 7 finds index 7 taken, but can still record the leaf under a free index.
        proof = _proof(7);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(accounts[7]);
        drop.claim(7, leaves[7], proof);
        vm.prank(accounts[7]);
        drop.claim(2, leaves[7], proof);
        (claimant,,) = drop.claimRecord(2);
        assertEq(claimant, accounts[7]);
    }

    /// @dev KNOWN LIMIT. MerkleProof.verify cannot tell a leaf from an inner node: the parent of two
    /// leaves, with the proof shortened by one, verifies too. Each inner node can be recorded once, like
    /// a leaf; the root cannot, because its proof would be empty. Documented in the README.
    function test_knownLimit_innerNodesVerifyLikeLeaves_once() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        bytes32 parent = MerkleTreeLib.hashPair(leaves[0], leaves[1]);
        bytes32[] memory shorter = new bytes32[](proof.length - 1);
        for (uint256 i; i < shorter.length; ++i) {
            shorter[i] = proof[i + 1];
        }

        assertTrue(drop.verifyLeaf(parent, shorter));
        drop.claim(77, parent, shorter);
        assertTrue(drop.isClaimed(77));

        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        drop.claim(78, parent, shorter);

        // The leaves under that node are untouched.
        vm.prank(accounts[0]);
        drop.claim(0, leaves[0], proof);
        assertTrue(drop.isClaimed(0));
    }
}
