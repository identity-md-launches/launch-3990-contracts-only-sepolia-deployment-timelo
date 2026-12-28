// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH18} from "../src/TimeLockMerkleDropH18.sol";
import {DropFixtures, ReentrantOwner, RejectsEth} from "./utils/DropFixtures.sol";

/// @notice Tests against the contract exactly as deployed, with the production MERKLE_ROOT.
/// @dev The leaves behind the production root are not public. The one pair known to verify against any
/// root is (leaf = root, proof = []), so that pair is the valid claim used here. Multi-level proofs are
/// covered in TimeLockMerkleDropH18.Tree.t.sol.
contract TimeLockMerkleDropH18Test is DropFixtures {
    TimeLockMerkleDropH18 internal drop;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        drop = new TimeLockMerkleDropH18();
    }

    function _claimAs(address who, uint256 index) internal {
        vm.prank(who);
        drop.claim(index, MERKLE_ROOT, _noProof());
    }

    // ---------------------------------------------------------------- constants and views

    function test_constants_matchTheBrief() public view {
        assertEq(drop.DROP_HOUR(), 18);
        assertEq(drop.UNLOCK_AT(), 1798714800);
        assertEq(drop.EXPIRES_AT(), 1798801200);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 86400);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 24 hours);
        assertEq(drop.MERKLE_ROOT(), 0x959bf926d337abd5a8e949f2a55e6f4a544d4f362831541b4b6949df192623e4);
    }

    function test_symbolAndTotalSupply() public view {
        assertEq(drop.symbol(), "TLMD18");
        assertEq(drop.totalSupply(), 0);
    }

    function test_owner_isTheLaunchOwner_notTheDeployer() public view {
        assertEq(drop.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(drop.OWNER(), drop.owner());
        assertTrue(drop.owner() != address(this));
        assertTrue(drop.owner() != tx.origin);
    }

    function test_freshDeployment_holdsNothingAndRecordsNothing() public view {
        assertEq(address(drop).balance, 0);
        assertFalse(drop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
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

        vm.prank(alice);
        try drop.claim(7, MERKLE_ROOT, _noProof()) {
            assertTrue(open, "claim accepted outside the window");
        } catch {
            assertFalse(open, "claim refused inside the window");
        }
    }

    function test_verifyLeaf() public view {
        assertTrue(drop.verifyLeaf(MERKLE_ROOT, _noProof()));
        assertFalse(drop.verifyLeaf(keccak256("not a leaf"), _noProof()));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("sibling");
        assertFalse(drop.verifyLeaf(MERKLE_ROOT, proof));
    }

    function testFuzz_verifyLeaf_isOpenZeppelinVerify(bytes32 leaf, bytes32[] memory proof) public view {
        assertEq(drop.verifyLeaf(leaf, proof), MerkleProof.verify(proof, MERKLE_ROOT, leaf));
    }

    function test_verifyLeaf_ignoresTheTimeWindow() public {
        vm.warp(UNLOCK_AT - 1);
        assertTrue(drop.verifyLeaf(MERKLE_ROOT, _noProof()));
        vm.warp(EXPIRES_AT);
        assertTrue(drop.verifyLeaf(MERKLE_ROOT, _noProof()));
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
        emit TimeLockMerkleDropH18.DropClaimed(18, 0, alice, MERKLE_ROOT, uint64(UNLOCK_AT));
        _claimAs(alice, 0);

        assertTrue(drop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, alice);
        assertEq(leaf, MERKLE_ROOT);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function test_claim_succeedsAtExpiresMinusOne() public {
        vm.warp(EXPIRES_AT - 1);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH18.DropClaimed(18, 42, bob, MERKLE_ROOT, uint64(EXPIRES_AT - 1));
        _claimAs(bob, 42);

        assertTrue(drop.isClaimed(42));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(42);
        assertEq(claimant, bob);
        assertEq(leaf, MERKLE_ROOT);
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
        emit TimeLockMerkleDropH18.DropClaimed(18, index, who, MERKLE_ROOT, uint64(ts));
        _claimAs(who, index);

        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, who);
        assertEq(leaf, MERKLE_ROOT);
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
        drop.claim(0, keccak256("not a leaf"), _noProof());

        bytes32[] memory proof = new bytes32[](2);
        proof[0] = keccak256("a");
        proof[1] = keccak256("b");
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(0, MERKLE_ROOT, proof);

        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(0, bytes32(0), _noProof());

        assertFalse(drop.isClaimed(0));
        (address claimant,,) = drop.claimRecord(0);
        assertEq(claimant, address(0));
    }

    function testFuzz_claim_revertsOnInvalidProof(uint256 ts, uint256 index, bytes32 leaf, bytes32[] memory proof)
        public
    {
        vm.assume(!MerkleProof.verify(proof, MERKLE_ROOT, leaf));
        ts = bound(ts, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(ts);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(index, leaf, proof);
        assertFalse(drop.isClaimed(index));
    }

    function test_claim_aFailedProofDoesNotBurnTheIndex() public {
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH18.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(9, keccak256("wrong"), _noProof());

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
        _claimAs(alice, 1);
        vm.expectRevert(TimeLockMerkleDropH18.AlreadyClaimed.selector);
        drop.claim(1, bad, _noProof());

        // After expiry, a claimed index reports the expiry.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH18.DropExpired.selector);
        _claimAs(bob, 1);
    }

    function test_claim_takesNoEth() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1 wei}(abi.encodeCall(drop.claim, (uint256(0), MERKLE_ROOT, _noProof())));
        assertFalse(ok);
        assertFalse(drop.isClaimed(0));
        assertEq(address(drop).balance, 0);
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

    // ---------------------------------------------------------------- semantics the brief fixes

    /// @dev The contract takes the leaf already hashed and checks only OpenZeppelin's
    /// MerkleProof.verify(proof, MERKLE_ROOT, leaf). The root itself with an empty proof therefore
    /// verifies, for any index and any caller. This is the specified interface, documented in the README;
    /// the test pins it so the behaviour is visible, not hidden.
    function test_semantics_rootWithEmptyProofVerifiesForAnyone() public {
        vm.warp(UNLOCK_AT);
        _claimAs(makeAddr("stranger"), 123456);
        assertTrue(drop.isClaimed(123456));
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
        assertEq(leaf, MERKLE_ROOT);
        assertEq(claimedAt, UNLOCK_AT);
    }
}
