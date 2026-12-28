// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH18} from "../../src/TimeLockMerkleDropH18.sol";

/// @notice The values the brief fixes, written out again here so the tests check the contract against
/// the brief and not against itself.
abstract contract DropFixtures is Test {
    uint8 internal constant DROP_HOUR = 18;
    uint256 internal constant UNLOCK_AT = 1798714800;
    uint256 internal constant EXPIRES_AT = 1798801200;
    bytes32 internal constant MERKLE_ROOT = 0x959bf926d337abd5a8e949f2a55e6f4a544d4f362831541b4b6949df192623e4;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    /// @dev Deploys the real contract, then rewrites every copy of MERKLE_ROOT in its runtime bytecode
    /// with `newRoot`. The leaves behind the production root are not public, so this is how the shipped
    /// bytecode is exercised with real multi-level proofs: same code, different 32-byte constant.
    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH18 drop) {
        drop = new TimeLockMerkleDropH18();
        bytes memory code = address(drop).code;
        uint256 hits;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == MERKLE_ROOT) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), newRoot)
                }
                ++hits;
                i += 31;
            }
        }
        assertGt(hits, 0, "MERKLE_ROOT not found in runtime bytecode");
        vm.etch(address(drop), code);
        assertEq(drop.MERKLE_ROOT(), newRoot, "root patch did not take");
    }

    function _noProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }
}

/// @notice Stands in for the owner's code in the reentrancy test: re-enters the sweep while being paid.
contract ReentrantOwner {
    bool public reentered;
    bytes4 public innerError;

    function sweep(TimeLockMerkleDropH18 drop) external {
        drop.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        reentered = true;
        try TimeLockMerkleDropH18(payable(msg.sender)).sweepAfterExpiry(payable(address(this))) {}
        catch (bytes memory reason) {
            innerError = bytes4(reason);
        }
    }
}

/// @notice A recipient that cannot receive ETH.
contract RejectsEth {}
