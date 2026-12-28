# TimeLockMerkleDropH18 (TLMD18)

Hour 18 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 18 — Three-Quarter Turn (270°): 96 Triangles Make One Congruent Hex".

One standalone contract, `src/TimeLockMerkleDropH18.sol`. It is a claim register, not a token: during a
fixed 24-hour window anyone who presents a leaf and a Merkle proof that verify against the baked-in root
gets that claim recorded on chain. It mints nothing, pays nothing out, charges no fee, cannot be paused
and cannot be upgraded.

## Deployment parameters

| What | Value |
| --- | --- |
| Chain | Sepolia (chain id 11155111) |
| Contract name | `TimeLockMerkleDropH18` |
| Constructor arguments | none |
| `DROP_HOUR` | `18` |
| `UNLOCK_AT` | `1798714800` (2026-12-31T11:00:00Z) |
| `EXPIRES_AT` | `1798801200` (2027-01-01T11:00:00Z), exactly 86400 s after `UNLOCK_AT` |
| `MERKLE_ROOT` | `0x959bf926d337abd5a8e949f2a55e6f4a544d4f362831541b4b6949df192623e4` |
| `OWNER` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` (the launch owner) |
| `symbol()` | `"TLMD18"` |
| `totalSupply()` | `0` |

Every value is a compile-time constant. The constructor takes nothing, reads no chain state, calls no
other contract and cannot revert on `block.timestamp`: the contract deploys before, during or after the
window. Deployment sends no ETH.

The owner is a constant because the brief asks for zero constructor arguments. It is the launch owner's
address, never the deployer (`msg.sender`) or `tx.origin`.

## Interface

| Function | Who | What it does |
| --- | --- | --- |
| `claim(uint256 index, bytes32 leaf, bytes32[] proof)` | anyone | Records a claim of `index` by the caller. |
| `sweepAfterExpiry(address payable to)` | `OWNER` only, from `EXPIRES_AT` on | Sends the whole ETH balance to `to`. |
| `isWindowOpen()` | view | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT` |
| `isClaimed(uint256 index)` | view | Whether `index` has been claimed. |
| `claimRecord(uint256 index)` | view | `(claimant, leaf, claimedAt)`; all zero while unclaimed. |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | view | OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`. Ignores the time window. |
| `symbol()`, `totalSupply()`, `owner()` | view | `"TLMD18"`, `0`, `OWNER` |
| `receive()` | anyone | Accepts optional ETH and emits `EthReceived`. |

### `claim`

Checks run in this order, and the first that fails decides the error:

1. `block.timestamp < UNLOCK_AT` reverts `NotYetUnlocked()`
2. `block.timestamp >= EXPIRES_AT` reverts `DropExpired()`
3. `index` already claimed reverts `AlreadyClaimed()`
4. `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` false reverts `InvalidProof()`

On success it sets the bit for `index` in a packed bitmap (256 indices per storage word), stores
`msg.sender`, the leaf and `uint64(block.timestamp)`, and emits
`DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt)`.
`claim` is not payable and makes no external call.

### `sweepAfterExpiry`

Reverts `NotOwner()` for any caller but `OWNER`, `NotExpired()` while `block.timestamp < EXPIRES_AT`,
`ZeroAddress()` for a zero recipient and `SweepFailed()` if the recipient refuses the ETH (the balance
then stays in the vault and the owner can pick another recipient). It is guarded by OpenZeppelin
`ReentrancyGuard`, emits `ExpiredBalanceSwept(to, amount)`, and can be called again for ETH that arrives
later. With a zero balance it succeeds and moves nothing.

## Powers and trust

- There is one privileged account, `OWNER`, and one privileged action, `sweepAfterExpiry`. The owner
  cannot change the root, the times or the claim records, cannot pause, and cannot hand ownership on:
  there is no `transferOwnership`. If the owner's key is lost, any ETH in the vault stays there.
- ETH sent to the vault is not paid to claimants. It is locked until `EXPIRES_AT` and then goes wherever
  the owner sends it. Nobody needs to send ETH for the drop to work.

## Assumptions and known limits

These follow from the interface the brief fixes. They are covered by tests named `test_semantics_*`, so
the behaviour is on record rather than a surprise.

1. **The leaf is opaque.** The contract receives the leaf already hashed and checks only
   `MerkleProof.verify`. It does not know how leaves are built, so it does not check that a leaf commits
   to the `index` it is claimed under or to the caller. Whoever first presents a verifying pair for an
   index takes that index; one leaf can be used for several indices; and a pending claim can be copied
   from the mempool and sent first by someone else.
2. **Inner nodes and the root verify too.** `MerkleProof.verify` cannot tell a leaf from an inner node.
   Any inner node with the rest of its path verifies, and so does `MERKLE_ROOT` itself with an empty
   proof. The root is public, so anyone can record a claim for any index during the window without
   knowing a real leaf.
3. **What that means.** No value is at stake in this contract: a claim transfers nothing. But a
   `DropClaimed` event or a `claimRecord` alone does not prove the claimant held a real leaf. Anything
   off chain that rewards claims must check the recorded `leaf` against the published leaf set and
   check that the leaf belongs to that `index` and `claimant`. This could not be tightened on chain
   without knowing the leaf encoding and the tree's depth, which the brief does not give; a guess (for
   example refusing empty proofs) could lock out real claimants if the tree has a single leaf.
4. **Indices are unbounded.** Any `uint256` index can be claimed; the contract does not know how many
   leaves the tree has.
5. **Time comes from `block.timestamp`.** A block proposer can move it by a few seconds, which only
   matters within seconds of the two boundaries. The boundaries are exact: the last refused second
   before the window is `UNLOCK_AT - 1`, the first accepted is `UNLOCK_AT`, the last accepted is
   `EXPIRES_AT - 1`, the first refused is `EXPIRES_AT`.
6. **Leaf hashing in the tree must match OpenZeppelin's.** Proofs use sorted-pair `keccak256`
   (`MerkleProof.verify`, the default used by `@openzeppelin/merkle-tree`).

## Compiler

The source is written for Solidity 0.8.24 (`pragma solidity ^0.8.24`) and uses nothing newer.
`foundry.toml` pins `solc = "0.8.26"`, because the launch network builds and checks every launch with
that compiler and its protected checks declare `pragma solidity 0.8.26`; a 0.8.24 pin would stop those
checks from compiling. The contract and the whole test suite were also built and run with solc 0.8.24
(`forge test --use 0.8.24`) and pass unchanged. The deployed bytecode is the 0.8.26 build.

Other settings: `evm_version = "cancun"`, optimizer on with 200 runs, `bytecode_hash = "none"`. No `ffi`,
no file-system permissions. Runtime size is 2,510 bytes.

`forge build` prints lint notes for `src/`: comparisons with `block.timestamp` (the purpose of a time
lock), the `uint64(block.timestamp)` cast (safe: the value is below `EXPIRES_AT`), and an event "after an
external call" in `claim` (the call it means is the internal `MerkleProof` library function; `claim`
calls no other contract). They are notes, not errors.

## Tests

```
forge build
forge test
forge fmt --check
```

56 tests in two suites, unit, fuzz and `vm.warp`:

- `test/TimeLockMerkleDropH18.t.sol` runs against the contract exactly as built, with the production
  root. The leaves behind that root are not in this repository, so the valid claim it uses is the one
  pair known to verify against any root, `(leaf = MERKLE_ROOT, proof = [])`.
- `test/TimeLockMerkleDropH18.Tree.t.sol` runs real multi-level proofs. It deploys the contract, then
  replaces the 32-byte `MERKLE_ROOT` constant in the runtime bytecode with the root of an 11-leaf tree
  built in the test (`test/utils/`). Everything else is the shipped bytecode; a test checks that only
  the root changed.

What they prove:

| Requirement | Tests |
| --- | --- |
| Revert at `UNLOCK_AT - 1` | `test_claim_revertsAtUnlockMinusOne`, `testFuzz_claim_revertsBeforeUnlock`, `test_claim_boundaries_withARealProof` |
| Valid claim at `UNLOCK_AT` | `test_claim_succeedsAtUnlock`, `test_claim_everyLeaf_atUnlock` |
| Valid claim at `EXPIRES_AT - 1` | `test_claim_succeedsAtExpiresMinusOne`, `test_claim_boundaries_withARealProof` |
| Duplicate claim reverts | `test_claim_revertsOnDuplicate`, `testFuzz_claim_revertsOnDuplicate` |
| Revert at `EXPIRES_AT` | `test_claim_revertsAtExpires`, `testFuzz_claim_revertsFromExpiryOn` |
| Invalid proof reverts | `test_claim_revertsOnInvalidProof`, `testFuzz_claim_revertsOnInvalidProof`, `testFuzz_claim_tamperedProofReverts`, `testFuzz_claim_tamperedLeafReverts` |
| `sweepAfterExpiry` gating | `test_sweep_revertsAtExpiresMinusOne_evenForOwner`, `test_sweep_succeedsAtExpires_forOwner`, `test_sweep_revertsForNonOwner_beforeAndAfterExpiry`, `testFuzz_sweep_gating` |
| Sweep reentrancy guard | `test_sweep_reentrancyIsBlockedByTheGuard` |
| Constructor never reverts on time | `testFuzz_constructor_neverRevertsOnTimestamp` |
| Packed bitmap | `test_bitmap_packs256IndicesPerStorageWord`, `testFuzz_bitmap_claimingOneIndexLeavesOthersOpen` |

Not tested: a claim with a real leaf of the production tree (the leaves are not available here), and
behaviour on a live network. No Slither or other static analyser was run. Passing tests are not a
security audit.

## After launch

Nothing has to be configured: the contract has no setters. What is left to people:

| Who | When | What |
| --- | --- | --- |
| Requester | before `UNLOCK_AT` | Publish the leaf set and proofs for the root above, with the leaf encoding, so claimants can build `claim` calls. Check that the tree uses sorted-pair `keccak256`. |
| Claimants | `UNLOCK_AT` to `EXPIRES_AT - 1` | Call `claim(index, leaf, proof)`. Claims are refused outside the window and there is no extension. |
| Whoever consumes claims | any time | Validate each `DropClaimed` against the published leaves (see "Assumptions and known limits"). |
| Owner | from `EXPIRES_AT` on | If the vault holds ETH, call `sweepAfterExpiry(to)` from `0x293a101C65A367263141E0F354f1c6fCD190CEf3`. Optional. |
| Deployer | at launch | Deploy the bytecode as built, with no arguments and no value, and verify the source on the explorer. This repository holds no keys and broadcasts nothing. |

## Dependencies

Vendored as ordinary files under `lib/`, no submodules:

- `lib/openzeppelin-contracts` — OpenZeppelin Contracts 5.6.1 (MIT). Used: `MerkleProof`, `ReentrancyGuard`.
- `lib/forge-std` — forge-std 1.9.7 (MIT or Apache-2.0). Tests only.
