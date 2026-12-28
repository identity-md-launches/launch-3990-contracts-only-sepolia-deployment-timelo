// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH18} from "../../src/TimeLockMerkleDropH18.sol";
import {DropFixtures} from "./DropFixtures.sol";
import {MerkleTreeLib} from "./MerkleTreeLib.sol";

/// @notice Leaves with real proofs for the suites that need a claim to succeed. The leaves behind the
/// production root are not public, so the root in the built runtime is replaced by this tree's root.
abstract contract ClaimTree is DropFixtures {
    function _deployWithLeaves(uint256 count) internal returns (TimeLockMerkleDropH18 drop, bytes32[] memory leaves) {
        leaves = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode("claim tree leaf", i))));
        }
        drop = _deployWithRoot(MerkleTreeLib.root(leaves));
    }
}
