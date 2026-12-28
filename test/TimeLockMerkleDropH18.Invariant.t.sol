// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH18} from "../src/TimeLockMerkleDropH18.sol";
import {ClaimTree} from "./utils/ClaimTree.sol";
import {RejectsEth} from "./utils/DropFixtures.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

contract DropHandler is ClaimTree {
    TimeLockMerkleDropH18 private immutable drop;
    address private immutable refuser = address(new RejectsEth());
    address[3] private actors;

    // Fund each actor once. Subsequent deposits and payouts use the same pool of ETH.
    uint256[3] private balances;
    uint256 private deposited;
    uint256 private swept;
    bool private paymentMismatch;

    // Revisit slots often, including adjacent bits on both sides of a word boundary.
    uint256[8] private indices = [uint256(0), 1, 254, 255, 256, 257, type(uint256).max - 1, type(uint256).max];

    bytes32[] private leaves;

    struct FirstClaim {
        address claimant;
        bytes32 leaf;
        uint256 timestamp;
    }

    mapping(uint256 => FirstClaim) private first;
    mapping(bytes32 => bool) private spent;
    bool private claimMismatch;

    constructor(TimeLockMerkleDropH18 vault, bytes32[] memory leaves_) {
        drop = vault;
        leaves = leaves_;
        actors = [makeAddr("alice"), makeAddr("bob"), OWNER];
        for (uint256 i; i < actors.length; ++i) {
            balances[i] = 100 ether;
            vm.deal(actors[i], balances[i]);
        }
    }

    /// @dev Move only forward. Visit both sides of each boundary without skipping the open window.
    function advance(uint256 seed) external {
        uint256 now_ = block.timestamp;
        if (now_ == UNLOCK_AT - 1 || now_ == EXPIRES_AT - 1) {
            vm.warp(now_ + 1);
            return;
        }
        uint256 next = now_ + bound(seed, 1 hours, 6 hours);
        if (now_ < EXPIRES_AT && next >= EXPIRES_AT) next = EXPIRES_AT - 1;
        vm.warp(next);
    }

    function deposit(uint8 actorSeed, uint256 amount) external {
        uint256 i = actorSeed % actors.length;
        amount = bound(amount, 0, balances[i]);
        if (!_callMatches(actors[i], amount, "", bytes4(0))) {
            paymentMismatch = true;
            return;
        }
        balances[i] -= amount;
        deposited += amount;
    }

    function sweep(bool asOwner, uint8 actorSeed, uint8 destination) external {
        address caller = asOwner ? OWNER : actors[actorSeed % 2];
        uint256 i = destination % (actors.length + 2);
        address to = i < actors.length ? actors[i] : (i == actors.length ? refuser : address(0));

        bytes4 expectedError;
        if (!asOwner) expectedError = TimeLockMerkleDropH18.NotOwner.selector;
        else if (block.timestamp < EXPIRES_AT) expectedError = TimeLockMerkleDropH18.NotExpired.selector;
        else if (to == address(0)) expectedError = TimeLockMerkleDropH18.ZeroAddress.selector;
        else if (to == refuser) expectedError = TimeLockMerkleDropH18.SweepFailed.selector;

        if (!_callMatches(caller, 0, abi.encodeCall(drop.sweepAfterExpiry, (payable(to))), expectedError)) {
            paymentMismatch = true;
        } else if (expectedError == bytes4(0)) {
            // Use the ledger, never the vault's reported balance, to predict the payment.
            balances[i] += deposited - swept;
            swept = deposited;
        }
    }

    function claim(uint8 actorSeed, uint8 indexSeed, uint8 leafSeed, uint8 kind) external {
        uint256 index = indices[indexSeed % indices.length];
        address who = actors[actorSeed % actors.length];
        uint256 position = leafSeed % leaves.length;
        bytes32 leaf = leaves[position];
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        bool valid = true;
        if (kind % 4 == 0) {
            // What anyone can build from public data alone: the root as its own leaf.
            (leaf, proof, valid) = (drop.MERKLE_ROOT(), _noProof(), false);
        } else if (kind % 4 == 1) {
            // A real leaf with another leaf's proof.
            proof = MerkleTreeLib.proof(leaves, (position + 1) % leaves.length);
            valid = false;
        }

        bytes4 expectedError;
        if (block.timestamp < UNLOCK_AT) {
            expectedError = TimeLockMerkleDropH18.NotYetUnlocked.selector;
        } else if (block.timestamp >= EXPIRES_AT) {
            expectedError = TimeLockMerkleDropH18.DropExpired.selector;
        } else if (first[index].timestamp != 0 || spent[leaf]) {
            expectedError = TimeLockMerkleDropH18.AlreadyClaimed.selector;
        } else if (!valid) {
            expectedError = TimeLockMerkleDropH18.InvalidProof.selector;
        }

        if (!_callMatches(who, 0, abi.encodeCall(drop.claim, (index, leaf, proof)), expectedError)) {
            claimMismatch = true;
        } else if (expectedError == bytes4(0)) {
            first[index] = FirstClaim(who, leaf, block.timestamp);
            spent[leaf] = true;
        }
    }

    // Keep unexpected results visible to invariants even when Forge ignores reverting handler calls.
    function _callMatches(address from, uint256 value, bytes memory data, bytes4 expectedError) private returns (bool) {
        vm.prank(from);
        (bool ok, bytes memory result) = address(drop).call{value: value}(data);
        if (expectedError == bytes4(0)) return ok && result.length == 0;
        return !ok && result.length == 4 && bytes4(result) == expectedError;
    }

    function checkBalances() external view {
        assertFalse(paymentMismatch, "unexpected deposit or sweep result");
        assertEq(address(drop).balance, deposited - swept, "vault ETH");
        for (uint256 i; i < actors.length; ++i) {
            assertEq(actors[i].balance, balances[i], "actor ETH");
        }
    }

    function checkClaims() external view {
        assertFalse(claimMismatch, "unexpected claim result");
        for (uint256 i; i < indices.length; ++i) {
            uint256 index = indices[i];
            FirstClaim memory expected = first[index];
            bool claimed = expected.timestamp != 0;
            assertEq(drop.isClaimed(index), claimed, "bitmap");
            (address who, bytes32 leaf, uint64 at) = drop.claimRecord(index);
            assertEq(who, expected.claimant, "claimant");
            assertEq(leaf, expected.leaf, "leaf");
            assertEq(at, expected.timestamp, "timestamp");
        }
        for (uint256 i; i < leaves.length; ++i) {
            assertEq(drop.isLeafClaimed(leaves[i]), spent[leaves[i]], "spent leaf");
        }
        assertFalse(drop.isLeafClaimed(drop.MERKLE_ROOT()), "the root is not a leaf");
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract TimeLockMerkleDropH18InvariantTest is ClaimTree {
    TimeLockMerkleDropH18 private drop;
    DropHandler private handler;

    function setUp() public {
        vm.warp(UNLOCK_AT - 1);
        // Fewer leaves than the handler has indices, so spent leaves meet free indices often.
        bytes32[] memory leaves;
        (drop, leaves) = _deployWithLeaves(7);
        handler = new DropHandler(drop, leaves);
        targetContract(address(handler));
    }

    function invariant_onlyAuthorizedSweepsMoveDeposits() public view {
        handler.checkBalances();
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
    }

    function invariant_bitmapAndRecordsPreserveFirstClaims() public view {
        handler.checkClaims();
        assertEq(drop.isWindowOpen(), block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT);
    }

    /// @dev A failed payment or an earlier sweep must never lock later deposits.
    function afterInvariant() public {
        if (block.timestamp < EXPIRES_AT) vm.warp(EXPIRES_AT);
        uint256 expected = OWNER.balance + address(drop).balance;
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertEq(address(drop).balance, 0);
        assertEq(OWNER.balance, expected);
        handler.checkClaims();
    }
}
