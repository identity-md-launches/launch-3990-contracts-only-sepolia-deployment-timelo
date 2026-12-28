// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH18 (TLMD18)
/// @notice Hour 18 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 18 - Three-Quarter Turn (270 degrees): 96 Triangles Make One Congruent Hex".
/// @dev A non-token, time-locked Merkle claim vault. It mints nothing, charges nothing, cannot be paused
/// and cannot be upgraded. Every parameter is a compile-time constant, so the constructor takes no
/// arguments, reads no chain state and cannot revert on `block.timestamp`.
///
/// A claim records that `msg.sender` presented a (leaf, proof) pair that verifies against `MERKLE_ROOT`
/// during the 24-hour window `[UNLOCK_AT, EXPIRES_AT)`. The proof must be non-empty, so the public root
/// cannot be presented as its own leaf, and each index and each leaf can be claimed once. The contract
/// does not know how leaves are built, so it cannot check that a leaf belongs to the caller or to the
/// index (see the README). A claim moves no value. The only privileged
/// action is `sweepAfterExpiry`, which lets `OWNER` withdraw any native ETH held, and only once the
/// window has closed.
contract TimeLockMerkleDropH18 is ReentrancyGuard {
    /// @notice Which of the 24 hourly drops this contract is.
    uint8 public constant DROP_HOUR = 18;

    /// @notice First second at which a claim is accepted: 2026-12-31T11:00:00Z.
    uint256 public constant UNLOCK_AT = 1798714800;

    /// @notice First second at which a claim is refused again: 2027-01-01T11:00:00Z, 86400 s after unlock.
    uint256 public constant EXPIRES_AT = 1798801200;

    /// @notice Root of the Merkle tree of claimable leaves for this hour.
    bytes32 public constant MERKLE_ROOT = 0x959bf926d337abd5a8e949f2a55e6f4a544d4f362831541b4b6949df192623e4;

    /// @notice The launch owner: the only account that may call `sweepAfterExpiry`. Fixed for good.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @dev Packed claim bitmap: bit `index % 256` of word `index / 256` is set once `index` is claimed.
    mapping(uint256 word => uint256 bits) private _claimedBitmap;

    /// @dev Who claimed each index, with which leaf, and when.
    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    /// @dev Leaves already used for a claim. A leaf is spent by its first claim, whatever the index.
    mapping(bytes32 leaf => bool used) private _leafClaimed;

    /// @notice Emitted once per claimed index.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Emitted when native ETH is sent to the vault.
    event EthReceived(address indexed from, uint256 amount);

    /// @notice Emitted when the owner sweeps the vault's native ETH balance after expiry.
    event ExpiredBalanceSwept(address indexed to, uint256 amount);

    /// @notice `claim` was called before `UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice `claim` was called at or after `EXPIRES_AT`.
    error DropExpired();
    /// @notice The index has already been claimed, or the leaf has already been used for a claim.
    error AlreadyClaimed();
    /// @notice The proof is empty, or the (leaf, proof) pair does not verify against `MERKLE_ROOT`.
    error InvalidProof();
    /// @notice The caller is not `OWNER`.
    error NotOwner();
    /// @notice `sweepAfterExpiry` was called before `EXPIRES_AT`.
    error NotExpired();
    /// @notice The sweep recipient is the zero address.
    error ZeroAddress();
    /// @notice The sweep recipient refused the ETH.
    error SweepFailed();

    /// @notice Accepts optional native ETH. It stays here until the owner sweeps it after expiry.
    receive() external payable {
        emit EthReceived(msg.sender, msg.value);
    }

    /// @notice Records a claim of `index` by the caller, given a leaf and its Merkle proof.
    /// @dev Checks run in this order: unlock time, expiry, duplicate index, duplicate leaf, proof. No
    /// value moves and no external call is made.
    /// @param index The claim slot to mark as used.
    /// @param leaf The Merkle leaf being claimed, already hashed by the caller. It can be claimed once.
    /// @param proof Sibling hashes from the leaf up to `MERKLE_ROOT` (sorted-pair hashing). Never empty.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();

        uint256 word = index >> 8;
        uint256 mask = 1 << (index & 0xff);
        uint256 bits = _claimedBitmap[word];
        if (bits & mask != 0) revert AlreadyClaimed();
        if (_leafClaimed[leaf]) revert AlreadyClaimed();
        if (!_isValidProof(leaf, proof)) revert InvalidProof();

        // Safe cast: block.timestamp < EXPIRES_AT, which fits in 64 bits.
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitmap[word] = bits | mask;
        _leafClaimed[leaf] = true;
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the vault's whole native ETH balance to `to`. Owner only, and only after expiry.
    /// @param to The recipient of the balance.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotExpired();
        if (to == address(0)) revert ZeroAddress();

        uint256 amount = address(this).balance;
        emit ExpiredBalanceSwept(to, amount);

        (bool sent,) = to.call{value: amount}("");
        if (!sent) revert SweepFailed();
    }

    /// @notice The vault's short identifier. It is not an ERC-20 token.
    function symbol() external pure returns (string memory) {
        return "TLMD18";
    }

    /// @notice Always zero: the vault has no token and mints nothing.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The account allowed to sweep after expiry (same as `OWNER`).
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice True while claims are accepted: `UNLOCK_AT <= block.timestamp < EXPIRES_AT`.
    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has been claimed.
    function isClaimed(uint256 index) public view returns (bool) {
        return _claimedBitmap[index >> 8] & (1 << (index & 0xff)) != 0;
    }

    /// @notice Whether `leaf` has been used for a claim, under any index.
    function isLeafClaimed(bytes32 leaf) external view returns (bool) {
        return _leafClaimed[leaf];
    }

    /// @notice The stored claim for `index`; all zero while it is unclaimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `claim` would accept `leaf` with `proof` as a proof: `proof` is non-empty and
    /// OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` holds. Ignores the time window and
    /// whether the leaf or an index has been claimed.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return _isValidProof(leaf, proof);
    }

    /// @dev With an empty proof `MerkleProof.verify` is just `leaf == MERKLE_ROOT`. The root is public, so
    /// that pair proves nothing about the caller and is refused. A real leaf of a tree with two or more
    /// leaves always has at least one sibling in its proof.
    function _isValidProof(bytes32 leaf, bytes32[] calldata proof) private pure returns (bool) {
        return proof.length != 0 && MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }
}
