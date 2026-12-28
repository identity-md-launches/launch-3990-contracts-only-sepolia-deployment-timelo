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

    // ---------------------------------------------------------------- semantics the brief fixes

    /// @dev The contract does not tie a leaf to an index or to the caller: `index` is a free claim slot.
    /// Whoever first presents a verifying pair for an index takes that index, and one leaf can fill
    /// several indices. Documented in the README; pinned here so it is visible.
    function test_semantics_indexAndCallerAreNotBoundToTheLeaf() public {
        vm.warp(UNLOCK_AT);
        address stranger = makeAddr("stranger");
        bytes32[] memory proof = _proof(2);

        vm.prank(stranger);
        drop.claim(2, leaves[2], proof);
        vm.prank(stranger);
        drop.claim(999, leaves[2], proof);

        (address first,,) = drop.claimRecord(2);
        (address second,,) = drop.claimRecord(999);
        assertEq(first, stranger);
        assertEq(second, stranger);

        // The account the leaf was built for is now refused at index 2.
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(accounts[2]);
        drop.claim(2, leaves[2], proof);
    }

    /// @dev MerkleProof.verify cannot tell a leaf from an inner node: the parent of two leaves, with the
    /// proof shortened by one, verifies too. Documented in the README; pinned here so it is visible.
    function test_semantics_innerNodesVerifyLikeLeaves() public {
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
    }
}
