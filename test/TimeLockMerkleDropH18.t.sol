// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH18} from "../src/TimeLockMerkleDropH18.sol";
import {DropFixtures, ReentrantOwner, RejectsEth} from "./utils/DropFixtures.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Unit, fuzz and vm.warp tests of the shipped contract.
/// @dev The leaves behind the production root are not public, and the contract refuses the one pair anyone
/// could build without them (leaf = MERKLE_ROOT, proof = []). So two instances are used:
/// - `shipped` is the contract exactly as built, with the production root. Nothing here can claim on it.
/// - `drop` is the same runtime bytecode with only MERKLE_ROOT swapped for the root of a pool of test
///   leaves (see DropFixtures). It is used wherever a claim has to succeed.
/// Each leaf can be claimed once, so `_claimAs` takes the next unused leaf of the pool. The contract does
/// not tie a leaf to an index, so any pool leaf can be claimed under any index.
contract TimeLockMerkleDropH18Test is DropFixtures {
    uint256 internal constant POOL = 16;

    TimeLockMerkleDropH18 internal shipped;
    TimeLockMerkleDropH18 internal drop;
    bytes32[] internal pool;
    uint256 internal nextLeaf;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        shipped = new TimeLockMerkleDropH18();
        for (uint256 i; i < POOL; ++i) {
            pool.push(keccak256(bytes.concat(keccak256(abi.encode("TLMD18 test leaf", i)))));
        }
        drop = _deployWithRoot(MerkleTreeLib.root(pool));
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(pool, position);
    }

    /// @dev Claims `index` as `who` with the next unused leaf of the pool, and returns that leaf.
    function _claimAs(address who, uint256 index) internal returns (bytes32 leaf) {
        uint256 position = nextLeaf++;
        leaf = pool[position];
        bytes32[] memory proof = _proof(position);
        vm.prank(who);
        drop.claim(index, leaf, proof);
    }

    // ---------------------------------------------------------------- constants and views

    function test_constants_matchTheBrief() public view {
        assertEq(shipped.DROP_HOUR(), 18);
        assertEq(shipped.UNLOCK_AT(), 1798714800);
        assertEq(shipped.EXPIRES_AT(), 1798801200);
        assertEq(shipped.EXPIRES_AT() - shipped.UNLOCK_AT(), 86400);
        assertEq(shipped.EXPIRES_AT() - shipped.UNLOCK_AT(), 24 hours);
        assertEq(shipped.MERKLE_ROOT(), 0x959bf926d337abd5a8e949f2a55e6f4a544d4f362831541b4b6949df192623e4);
    }

    function test_symbolAndTotalSupply() public view {
        assertEq(shipped.symbol(), "TLMD18");
        assertEq(shipped.totalSupply(), 0);
    }

    function test_owner_isTheLaunchOwner_notTheDeployer() public view {
        assertEq(shipped.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(shipped.OWNER(), shipped.owner());
        assertTrue(shipped.owner() != address(this));
        assertTrue(shipped.owner() != tx.origin);
    }

    function test_freshDeployment_holdsNothingAndRecordsNothing() public view {
        assertEq(address(drop).balance, 0);
        assertFalse(shipped.isClaimed(0));
        assertFalse(shipped.isLeafClaimed(MERKLE_ROOT));
        (address claimant, bytes32 leaf, uint64 claimedAt) = shipped.claimRecord(0);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function testFuzz_constructor_neverRevertsOnTimestamp(uint256 ts) public {
        ts = bound(ts, 0, type(uint64).max);
        vm.warp(ts);
        TimeLockMerkleDropH18 fresh = new TimeLockMerkleDropH18();
        assertEq(fresh.symbol(), "TLMD18");
        assertEq(fresh.isWindowOpen(), ts >= UNLOCK_AT && ts < EXPIRES_AT);
    }

    function test_constructor_deploysBeforeDuringAndAfterTheWindow() public {
        uint256[5] memory times = [uint256(0), UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT, type(uint64).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            assertGt(address(new TimeLockMerkleDropH18()).code.length, 0);
        }
    }

    function test_isWindowOpen_boundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK_AT);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRES_AT - 1);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen());
    }

    function testFuzz_isWindowOpen_matchesTheClaimGate(uint256 ts) public {
        ts = bound(ts, 0, type(uint64).max);
        vm.warp(ts);
        bool open = drop.isWindowOpen();
        assertEq(open, ts >= UNLOCK_AT && ts < EXPIRES_AT);

        bytes32 leaf = pool[0];
        bytes32[] memory proof = _proof(0);
        vm.prank(alice);
        try drop.claim(7, leaf, proof) {
            assertTrue(open, "claim accepted outside the window");
        } catch {
            assertFalse(open, "claim refused inside the window");
        }
    }

    function test_verifyLeaf() public view {
        // A pool leaf with its own proof verifies; another proof, another leaf or no proof does not.
        assertTrue(drop.verifyLeaf(pool[3], _proof(3)));
        assertFalse(drop.verifyLeaf(pool[3], _proof(4)));
        assertFalse(drop.verifyLeaf(keccak256("not a leaf"), _proof(3)));
        assertFalse(drop.verifyLeaf(pool[3], _noProof()));

        // The contract as built: nothing that can be made up here verifies.
        assertFalse(shipped.verifyLeaf(keccak256("not a leaf"), _noProof()));
        assertFalse(shipped.verifyLeaf(pool[3], _proof(3)));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("sibling");
        assertFalse(shipped.verifyLeaf(MERKLE_ROOT, proof));
    }

    /// @dev OpenZeppelin's verify alone accepts (leaf = root, proof = []) for every root. The root is
    /// public, so the contract refuses an empty proof, in `verifyLeaf` as in `claim`.
    function test_verifyLeaf_refusesTheRootWithAnEmptyProof() public view {
        assertTrue(MerkleProof.verify(_noProof(), MERKLE_ROOT, MERKLE_ROOT));
        assertFalse(shipped.verifyLeaf(MERKLE_ROOT, _noProof()));
        assertFalse(drop.verifyLeaf(drop.MERKLE_ROOT(), _noProof()));
    }

    function testFuzz_verifyLeaf_isOpenZeppelinVerifyOnANonEmptyProof(bytes32 leaf, bytes32[] memory proof)
        public
        view
    {
        assertEq(shipped.verifyLeaf(leaf, proof), proof.length != 0 && MerkleProof.verify(proof, MERKLE_ROOT, leaf));
    }

    function testFuzz_verifyLeaf_matchesOpenZeppelinOnPoolProofs(uint256 a, uint256 b) public view {
        a = bound(a, 0, POOL - 1);
        b = bound(b, 0, POOL - 1);
        bytes32[] memory proof = _proof(b);
        assertEq(drop.verifyLeaf(pool[a], proof), MerkleProof.verify(proof, drop.MERKLE_ROOT(), pool[a]));
        assertEq(drop.verifyLeaf(pool[a], proof), a == b);
    }

    function test_verifyLeaf_ignoresTheTimeWindow() public {
        vm.warp(UNLOCK_AT - 1);
        assertTrue(drop.verifyLeaf(pool[0], _proof(0)));
        vm.warp(EXPIRES_AT);
        assertTrue(drop.verifyLeaf(pool[0], _proof(0)));
    }

    // ---------------------------------------------------------------- claim: time lock

    function test_claim_revertsAtUnlockMinusOne() public {
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.NotYetUnlocked.selector);
        _claimAs(alice, 0);
        assertFalse(drop.isClaimed(0));
    }

    function test_claim_succeedsAtUnlock() public {
        vm.warp(UNLOCK_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.DropClaimed(18, 0, alice, pool[0], uint64(UNLOCK_AT));
        _claimAs(alice, 0);

        assertTrue(drop.isClaimed(0));
        assertTrue(drop.isLeafClaimed(pool[0]));
        assertFalse(drop.isLeafClaimed(pool[1]));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, alice);
        assertEq(leaf, pool[0]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function test_claim_succeedsAtExpiresMinusOne() public {
        vm.warp(EXPIRES_AT - 1);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.DropClaimed(18, 42, bob, pool[0], uint64(EXPIRES_AT - 1));
        _claimAs(bob, 42);

        assertTrue(drop.isClaimed(42));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(42);
        assertEq(claimant, bob);
        assertEq(leaf, pool[0]);
        assertEq(claimedAt, EXPIRES_AT - 1);
    }

    function test_claim_revertsAtExpires() public {
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.DropExpired.selector);
        _claimAs(alice, 0);
        assertFalse(drop.isClaimed(0));
    }

    function testFuzz_claim_revertsBeforeUnlock(uint256 ts, uint256 index, bytes32 leaf) public {
        ts = bound(ts, 0, UNLOCK_AT - 1);
        vm.warp(ts);
        vm.expectRevert(TimeLockMerkleDropH18.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(index, leaf, _noProof());
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_revertsFromExpiryOn(uint256 ts, uint256 index, bytes32 leaf) public {
        ts = bound(ts, EXPIRES_AT, type(uint64).max);
        vm.warp(ts);
        vm.expectRevert(TimeLockMerkleDropH18.DropExpired.selector);
        vm.prank(alice);
        drop.claim(index, leaf, _noProof());
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_succeedsAnywhereInsideTheWindow(uint256 ts, uint256 index, address who) public {
        ts = bound(ts, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(ts);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.DropClaimed(18, index, who, pool[0], uint64(ts));
        _claimAs(who, index);

        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, who);
        assertEq(leaf, pool[0]);
        assertEq(claimedAt, ts);
    }

    // ---------------------------------------------------------------- claim: duplicates and proofs

    function test_claim_revertsOnDuplicate() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 5);

        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        _claimAs(alice, 5);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        _claimAs(bob, 5);

        // The first record is untouched.
        (address claimant,, uint64 claimedAt) = drop.claimRecord(5);
        assertEq(claimant, alice);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function testFuzz_claim_revertsOnDuplicate(uint256 index, uint256 gap, address second) public {
        gap = bound(gap, 0, 86399);
        vm.warp(UNLOCK_AT);
        _claimAs(alice, index);

        vm.warp(UNLOCK_AT + gap);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        _claimAs(second, index);

        (address claimant,,) = drop.claimRecord(index);
        assertEq(claimant, alice);
    }

    function test_claim_revertsOnInvalidProof() public {
        vm.warp(UNLOCK_AT);

        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        shipped.claim(0, keccak256("not a leaf"), _noProof());

        bytes32[] memory proof = new bytes32[](2);
        proof[0] = keccak256("a");
        proof[1] = keccak256("b");
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        shipped.claim(0, MERKLE_ROOT, proof);

        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        shipped.claim(0, bytes32(0), _noProof());

        // A leaf of another tree, with its proof there.
        bytes32 foreign = pool[0];
        proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        shipped.claim(0, foreign, proof);

        assertFalse(shipped.isClaimed(0));
        (address claimant,,) = shipped.claimRecord(0);
        assertEq(claimant, address(0));

        // A real leaf with another leaf's proof, and a real proof with another leaf.
        bytes32 leaf = pool[1];
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(0, leaf, proof);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(0, keccak256("not a leaf"), proof);
        assertFalse(drop.isClaimed(0));
        assertFalse(drop.isLeafClaimed(leaf));
    }

    function testFuzz_claim_revertsOnInvalidProof(uint256 ts, uint256 index, bytes32 leaf, bytes32[] memory proof)
        public
    {
        vm.assume(proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf));
        ts = bound(ts, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(ts);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        shipped.claim(index, leaf, proof);
        assertFalse(shipped.isClaimed(index));
        assertFalse(shipped.isLeafClaimed(leaf));
    }

    // ---------------------------------------------------------------- claim: the root is not a leaf

    /// @dev MERKLE_ROOT is a public constant, and with an empty proof OpenZeppelin's verify is just
    /// `leaf == root`. Without the non-empty-proof rule an account that knows nothing of the tree could
    /// take every index the moment the window opens, and real holders would be refused for good.
    function test_claim_revertsOnTheRootWithAnEmptyProof() public {
        address stranger = makeAddr("stranger");
        vm.warp(UNLOCK_AT);

        for (uint256 index; index < 96; ++index) {
            vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
            vm.prank(stranger);
            shipped.claim(index, MERKLE_ROOT, _noProof());
            assertFalse(shipped.isClaimed(index));
        }
        assertFalse(shipped.isLeafClaimed(MERKLE_ROOT));
        (address claimant, bytes32 leaf, uint64 claimedAt) = shipped.claimRecord(0);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);

        // The same holds whatever the root is, and the index stays free for a holder of a real leaf.
        bytes32 poolRoot = drop.MERKLE_ROOT();
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(stranger);
        drop.claim(0, poolRoot, _noProof());
        assertFalse(drop.isClaimed(0));

        _claimAs(alice, 0);
        (claimant,,) = drop.claimRecord(0);
        assertEq(claimant, alice);
    }

    function testFuzz_claim_revertsOnAnEmptyProof(uint256 ts, uint256 index, bytes32 leaf, address who) public {
        ts = bound(ts, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(ts);
        bytes32 poolRoot = drop.MERKLE_ROOT();

        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(who);
        shipped.claim(index, leaf, _noProof());
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(who);
        shipped.claim(index, MERKLE_ROOT, _noProof());
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(who);
        drop.claim(index, poolRoot, _noProof());

        assertFalse(shipped.isClaimed(index));
        assertFalse(drop.isClaimed(index));
    }

    // ---------------------------------------------------------------- claim: a leaf is spent once

    function test_claim_revertsOnAUsedLeafAtAnotherIndex() public {
        vm.warp(UNLOCK_AT);
        bytes32 leaf = _claimAs(alice, 5);
        bytes32[] memory proof = _proof(0);
        assertTrue(drop.isLeafClaimed(leaf));

        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(6, leaf, proof);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(type(uint256).max, leaf, proof);

        assertFalse(drop.isClaimed(6));
        assertFalse(drop.isClaimed(type(uint256).max));
        (address claimant, bytes32 recorded, uint64 claimedAt) = drop.claimRecord(5);
        assertEq(claimant, alice);
        assertEq(recorded, leaf);
        assertEq(claimedAt, UNLOCK_AT);

        // Index 6 is still open to a leaf that has not been used.
        _claimAs(bob, 6);
        (claimant,,) = drop.claimRecord(6);
        assertEq(claimant, bob);
    }

    function testFuzz_claim_aLeafIsSpentByItsFirstClaim(uint256 first, uint256 second, uint256 gap, address who)
        public
    {
        gap = bound(gap, 0, 86399);
        vm.warp(UNLOCK_AT);
        bytes32 leaf = _claimAs(alice, first);
        bytes32[] memory proof = _proof(0);

        vm.warp(UNLOCK_AT + gap);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        vm.prank(who);
        drop.claim(second, leaf, proof);

        assertEq(drop.isClaimed(second), second == first);
        (address claimant,,) = drop.claimRecord(first);
        assertEq(claimant, alice);
    }

    function testFuzz_claim_everyPoolLeafOnce_underAnyIndices(uint256 seed) public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < POOL; ++i) {
            uint256 index = uint256(keccak256(abi.encode(seed, i)));
            bytes32 leaf = _claimAs(alice, index);
            assertTrue(drop.isClaimed(index));
            assertTrue(drop.isLeafClaimed(leaf));
        }
        // Every leaf is spent: none can be recorded again, under any index.
        for (uint256 i; i < POOL; ++i) {
            bytes32 leaf = pool[i];
            bytes32[] memory proof = _proof(i);
            vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
            drop.claim(uint256(keccak256(abi.encode(seed, POOL + i))), leaf, proof);
        }
    }

    function test_claim_aFailedProofDoesNotBurnTheIndex() public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(9, keccak256("wrong"), _noProof());
        assertFalse(drop.isClaimed(9));
        assertFalse(drop.isLeafClaimed(keccak256("wrong")));

        _claimAs(alice, 9);
        (address claimant,,) = drop.claimRecord(9);
        assertEq(claimant, alice);
    }

    function test_claim_checkOrder_timeThenDuplicateThenProof() public {
        bytes32 bad = keccak256("wrong");

        // Before unlock, a bad proof still reports the time lock.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.NotYetUnlocked.selector);
        drop.claim(1, bad, _noProof());

        // Inside the window, a claimed index with a bad proof reports the duplicate.
        vm.warp(UNLOCK_AT);
        bytes32 used = _claimAs(alice, 1);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        drop.claim(1, bad, _noProof());

        // A used leaf at a free index reports the duplicate too, before its proof is read.
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        drop.claim(2, used, _noProof());

        // A free index with an unused leaf and a bad proof reports the proof.
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        drop.claim(2, bad, _noProof());

        // After expiry, a claimed index reports the expiry.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.DropExpired.selector);
        _claimAs(bob, 1);
    }

    function test_claim_takesNoEth() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        bytes memory call = abi.encodeCall(drop.claim, (uint256(0), pool[0], _proof(0)));
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1 wei}(call);
        assertFalse(ok);
        assertFalse(drop.isClaimed(0));
        assertEq(address(drop).balance, 0);

        // The same call without value is accepted: it was the ETH that was refused.
        vm.prank(alice);
        (ok,) = address(drop).call(call);
        assertTrue(ok);
        assertTrue(drop.isClaimed(0));
    }

    // ---------------------------------------------------------------- claim: bitmap

    function test_bitmap_packs256IndicesPerStorageWord() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 0);
        _claimAs(alice, 1);
        _claimAs(alice, 255);
        _claimAs(alice, 256);
        _claimAs(alice, 513);

        // _claimedBitmap is the contract's first storage variable (ReentrancyGuard uses a namespaced slot).
        assertEq(uint256(vm.load(address(drop), keccak256(abi.encode(uint256(0), uint256(0))))), (1 << 255) | 3);
        assertEq(uint256(vm.load(address(drop), keccak256(abi.encode(uint256(1), uint256(0))))), 1);
        assertEq(uint256(vm.load(address(drop), keccak256(abi.encode(uint256(2), uint256(0))))), 2);

        assertTrue(drop.isClaimed(0) && drop.isClaimed(1) && drop.isClaimed(255));
        assertTrue(drop.isClaimed(256) && drop.isClaimed(513));
        assertFalse(drop.isClaimed(2) || drop.isClaimed(254) || drop.isClaimed(257) || drop.isClaimed(512));
    }

    function testFuzz_bitmap_claimingOneIndexLeavesOthersOpen(uint256 a, uint256 b) public {
        vm.assume(a != b);
        vm.warp(UNLOCK_AT);
        _claimAs(alice, a);
        assertTrue(drop.isClaimed(a));
        assertFalse(drop.isClaimed(b));

        _claimAs(bob, b);
        assertTrue(drop.isClaimed(a) && drop.isClaimed(b));
        (address first,,) = drop.claimRecord(a);
        (address second,,) = drop.claimRecord(b);
        assertEq(first, alice);
        assertEq(second, bob);
    }

    function test_bitmap_extremeIndices() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, type(uint256).max);
        assertTrue(drop.isClaimed(type(uint256).max));
        assertFalse(drop.isClaimed(type(uint256).max - 1));
        assertFalse(drop.isClaimed(type(uint256).max - 256));
        assertFalse(drop.isClaimed(255));
    }

    // ---------------------------------------------------------------- ETH in, sweep out

    function test_receive_acceptsEthAndEmits() public {
        vm.deal(alice, 3 ether);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.EthReceived(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(address(drop).balance, 1 ether);

        // A plain 2300-gas transfer is enough.
        vm.prank(alice);
        payable(address(drop)).transfer(2 ether);
        assertEq(address(drop).balance, 3 ether);
    }

    function test_unknownSelector_reverts() public {
        (bool ok,) = address(drop).call(abi.encodeWithSignature("pause()"));
        assertFalse(ok);
        (ok,) = address(drop).call(abi.encodeWithSignature("transferOwnership(address)", alice));
        assertFalse(ok);
        (ok,) = address(drop).call(abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        assertFalse(ok);
    }

    function test_sweep_revertsAtExpiresMinusOne_evenForOwner() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH18.NotExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweep_succeedsAtExpires_forOwner() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.ExpiredBalanceSwept(bob, 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, 1 ether);
    }

    function test_sweep_revertsForNonOwner_beforeAndAfterExpiry() public {
        vm.deal(address(drop), 1 ether);

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH18.NotOwner.selector);
        vm.prank(alice);
        drop.sweepAfterExpiry(payable(alice));

        vm.warp(EXPIRES_AT + 365 days);
        vm.expectRevert(TimeLockMerkleDropH18.NotOwner.selector);
        vm.prank(alice);
        drop.sweepAfterExpiry(payable(alice));

        // The deployer has no power either.
        vm.expectRevert(TimeLockMerkleDropH18.NotOwner.selector);
        drop.sweepAfterExpiry(payable(alice));

        assertEq(address(drop).balance, 1 ether);
    }

    function testFuzz_sweep_gating(uint256 ts, address caller, uint96 amount) public {
        ts = bound(ts, 0, type(uint64).max);
        vm.deal(address(drop), amount);
        vm.warp(ts);

        bool allowed = caller == OWNER && ts >= EXPIRES_AT;
        if (caller != OWNER) {
            vm.expectRevert(TimeLockMerkleDropH18.NotOwner.selector);
        } else if (ts < EXPIRES_AT) {
            vm.expectRevert(TimeLockMerkleDropH18.NotExpired.selector);
        }
        vm.prank(caller);
        drop.sweepAfterExpiry(payable(bob));

        // Conservation: the ETH is either all still in the vault or all with the recipient.
        assertEq(address(drop).balance, allowed ? 0 : amount);
        assertEq(bob.balance, allowed ? amount : 0);
    }

    function testFuzz_sweep_ownerBlockedUntilExpiry(uint256 ts, uint96 amount) public {
        ts = bound(ts, 0, EXPIRES_AT - 1);
        vm.deal(address(drop), amount);
        vm.warp(ts);
        vm.expectRevert(TimeLockMerkleDropH18.NotExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, amount);
    }

    function testFuzz_sweep_ownerAllowedFromExpiry(uint256 ts, uint96 amount) public {
        ts = bound(ts, EXPIRES_AT, type(uint64).max);
        vm.deal(address(drop), amount);
        vm.warp(ts);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 0);
        assertEq(bob.balance, amount);
    }

    function test_sweep_revertsOnZeroRecipient() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.ZeroAddress.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(0)));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweep_revertsWhenRecipientRefuses_andKeepsTheBalance() public {
        address refuser = address(new RejectsEth());
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(refuser));
        assertEq(address(drop).balance, 1 ether);

        // The owner can simply pick another recipient.
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 ether);
    }

    function test_sweep_withNoBalance_isAHarmlessNoOp() public {
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.ExpiredBalanceSwept(bob, 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 0);
    }

    function test_sweep_canRunAgainForEthThatArrivesLater() public {
        vm.warp(EXPIRES_AT);
        vm.deal(address(drop), 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));

        vm.deal(alice, 2 ether);
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 2 ether}("");
        assertTrue(ok);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 3 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_sweep_reentrancyIsBlockedByTheGuard() public {
        // Give the owner address code that re-enters the sweep while it is being paid.
        vm.etch(OWNER, address(new ReentrantOwner()).code);
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);

        ReentrantOwner(payable(OWNER)).sweep(drop);

        assertTrue(ReentrantOwner(payable(OWNER)).reentered());
        assertEq(ReentrantOwner(payable(OWNER)).innerError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(OWNER.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_sweep_doesNotTouchClaimRecords() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 3);
        vm.warp(EXPIRES_AT);
        vm.deal(address(drop), 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));

        assertTrue(drop.isClaimed(3));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(3);
        assertEq(claimant, alice);
        assertEq(leaf, pool[0]);
        assertEq(claimedAt, UNLOCK_AT);
    }
}
