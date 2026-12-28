// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only Merkle tree builder using the same sorted-pair keccak256 hashing as OpenZeppelin's
/// MerkleProof. A node without a sibling is promoted unchanged to the next level.
library MerkleTreeLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "no leaves");
        bytes32[] memory level = _copy(leaves);
        uint256 n = level.length;
        while (n > 1) {
            n = _reduce(level, n);
        }
        return level[0];
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory) {
        require(position < leaves.length, "no such leaf");
        bytes32[] memory level = _copy(leaves);
        bytes32[] memory path = new bytes32[](256);
        uint256 used;
        uint256 n = level.length;
        while (n > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < n) path[used++] = level[sibling];
            position >>= 1;
            n = _reduce(level, n);
        }
        bytes32[] memory out = new bytes32[](used);
        for (uint256 i; i < used; ++i) {
            out[i] = path[i];
        }
        return out;
    }

    /// @dev Folds the first `n` nodes of `level` into their parents in place; returns the new width.
    function _reduce(bytes32[] memory level, uint256 n) private pure returns (uint256 next) {
        next = (n + 1) / 2;
        for (uint256 i; i < n / 2; ++i) {
            level[i] = hashPair(level[2 * i], level[2 * i + 1]);
        }
        if (n % 2 == 1) level[next - 1] = level[n - 1];
    }

    function _copy(bytes32[] memory src) private pure returns (bytes32[] memory dst) {
        dst = new bytes32[](src.length);
        for (uint256 i; i < src.length; ++i) {
            dst[i] = src[i];
        }
    }
}
