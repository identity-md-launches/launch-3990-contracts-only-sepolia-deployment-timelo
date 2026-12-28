# TimeLockMerkleDropH18 (TLMD18)

Hour 18 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 18 — Three-Quarter Turn (270°): 96 Triangles Make One Congruent Hex".

One standalone contract, `src/TimeLockMerkleDropH18.sol`. It is a claim register, not a token: during a
fixed 24-hour window anyone who presents a leaf and a non-empty Merkle proof that verify against the
baked-in root gets that claim recorded on chain, once per index and once per leaf. It mints nothing, pays nothing out, charges no fee, cannot be paused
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
| `isLeafClaimed(bytes32 leaf)` | view | Whether `leaf` has been used for a claim, under any index. |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | view | Whether `claim` would accept the pair as a proof: `proof` is non-empty and OpenZeppelin `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` holds. Ignores the time window and earlier claims. |
| `symbol()`, `totalSupply()`, `owner()` | view | `"TLMD18"`, `0`, `OWNER` |
| `receive()` | anyone | Accepts optional ETH and emits `EthReceived`. |

### `claim`

Checks run in this order, and the first that fails decides the error:

1. `block.timestamp < UNLOCK_AT` reverts `NotYetUnlocked()`
2. `block.timestamp >= EXPIRES_AT` reverts `DropExpired()`
3. `index` already claimed reverts `AlreadyClaimed()`
4. `leaf` already used for a claim, under any index, reverts `AlreadyClaimed()`
5. `proof` empty, or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` false, reverts `InvalidProof()`

Two rules go beyond a bare `MerkleProof.verify`, and both keep the function signature and the four
errors:

- **The proof must not be empty.** With an empty proof `MerkleProof.verify` is just `leaf == MERKLE_ROOT`,
  and the root is a public constant. Without this rule an account that knows nothing of the tree could
  take every index the second the window opens. `verifyLeaf` applies the same rule, so it never says
  yes to a pair `claim` refuses.
- **A leaf is spent by its first claim.** The same `(leaf, proof)` cannot be recorded under a second
  index, by the first claimant or by anyone else.

On success it sets the bit for `index` in a packed bitmap (256 indices per storage word), marks the leaf
used, stores `msg.sender`, the leaf and `uint64(block.timestamp)`, and emits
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

1. **The tree has at least two leaves.** A real leaf then always has a non-empty proof. A one-leaf tree
   (the leaf is the root) cannot be claimed here; such a tree would have no secret anyway, because the
   root is public.
2. **One claim per leaf, one per index.** The tree is expected to hold one leaf per claim. If the same
   leaf were meant to be claimed several times under different indices, only the first would be accepted.
3. **The leaf is opaque: the caller and the index are not bound to it.** The contract receives the leaf
   already hashed and does not know how leaves are built, so it cannot check that a leaf was made for
   `msg.sender` or for the `index` it is claimed under. Whoever first presents a verifying pair is
   recorded as the claimant, under the index they choose, and that spends the leaf. A pending claim can
   be copied from the mempool, or built from a published proof list, and sent first by someone else; the
   holder it was meant for is then refused (`AlreadyClaimed`) for the rest of the window. Pinned by
   `test_knownLimit_callerAndIndexAreNotBoundToTheLeaf`.
4. **Inner nodes verify like leaves, once each.** `MerkleProof.verify` cannot tell a leaf from an inner
   node, and inner nodes become public with the first real proof. Each can be recorded once under a free
   index; the root cannot, because its proof would be empty. Pinned by
   `test_knownLimit_innerNodesVerifyLikeLeaves_once`.
5. **What that means, and the decision left to the requester.** No value is at stake in this contract: a
   claim transfers nothing. But a `DropClaimed` event or a `claimRecord` alone does not prove that the
   claimant is the account a leaf was meant for. Anything off chain that rewards claims must check the
   recorded `leaf` against the published leaf set (which also filters out inner nodes) and decide whose
   claim it honours. Closing limits 3 and 4 on chain means the contract rebuilding the leaf itself from
   `(index, msg.sender)`, for example `keccak256(bytes.concat(keccak256(abi.encode(index, msg.sender))))`
   as `@openzeppelin/merkle-tree` does, and refusing any other leaf. That needs the exact encoding behind
   `MERKLE_ROOT`, which the brief does not give, and a wrong guess would lock out every real claimant
   for the only window of a contract that cannot be changed. It is therefore not guessed here. If the
   requester's tree does commit to index and account and they want it enforced, they should say which
   encoding it uses before launch; if it does not, the root would have to be rebuilt to get that.
6. **Indices are unbounded.** Any `uint256` index can be claimed; the contract does not know how many
   leaves the tree has.
7. **Time comes from `block.timestamp`.** A block proposer can move it by a few seconds, which only
   matters within seconds of the two boundaries. The boundaries are exact: the last refused second
   before the window is `UNLOCK_AT - 1`, the first accepted is `UNLOCK_AT`, the last accepted is
   `EXPIRES_AT - 1`, the first refused is `EXPIRES_AT`.
8. **Leaf hashing in the tree must match OpenZeppelin's.** Proofs use sorted-pair `keccak256`
   (`MerkleProof.verify`, the default used by `@openzeppelin/merkle-tree`).

## Compiler

The source is written for Solidity 0.8.24 (`pragma solidity ^0.8.24`) and uses nothing newer.
`foundry.toml` pins `solc = "0.8.26"`, because the launch network builds and checks every launch with
that compiler and its protected checks declare `pragma solidity 0.8.26`; a 0.8.24 pin would stop those
checks from compiling. The contract and the whole test suite were also built and run with solc 0.8.24
(`forge test --use 0.8.24`) and pass unchanged. The deployed bytecode is the 0.8.26 build.

Other settings: `evm_version = "cancun"`, optimizer on with 200 runs, `bytecode_hash = "none"`. No `ffi`,
no file-system permissions. Runtime size is 2,671 bytes.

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

65 tests in two suites, unit, fuzz and `vm.warp`. The leaves behind the production root are not in this
repository, and the contract refuses the one pair anyone could build without them
(`leaf = MERKLE_ROOT`, `proof = []`). So every successful claim in the tests runs on the shipped runtime
bytecode with only the 32-byte `MERKLE_ROOT` constant replaced by the root of a tree built in the test
(`test/utils/`); a test checks that only the root changed.

- `test/TimeLockMerkleDropH18.t.sol` checks the contract exactly as built (constants, views, refused
  claims, the refused root) and, on a 16-leaf pool tree, the time lock, duplicates, the bitmap and the
  sweep.
- `test/TimeLockMerkleDropH18.Tree.t.sol` runs real multi-level proofs of an 11-leaf tree whose leaves
  are built per index and account, with proofs of different lengths.

What they prove:

| Requirement | Tests |
| --- | --- |
| Revert at `UNLOCK_AT - 1` | `test_claim_revertsAtUnlockMinusOne`, `testFuzz_claim_revertsBeforeUnlock`, `test_claim_boundaries_withARealProof` |
| Valid claim at `UNLOCK_AT` | `test_claim_succeedsAtUnlock`, `test_claim_everyLeaf_atUnlock` |
| Valid claim at `EXPIRES_AT - 1` | `test_claim_succeedsAtExpiresMinusOne`, `test_claim_boundaries_withARealProof` |
| Duplicate claim reverts (same index) | `test_claim_revertsOnDuplicate`, `testFuzz_claim_revertsOnDuplicate` |
| Duplicate claim reverts (same leaf, other index) | `test_claim_revertsOnAUsedLeafAtAnotherIndex`, `testFuzz_claim_aLeafIsSpentByItsFirstClaim`, `test_claim_oneLeafCannotFillSeveralIndices`, `testFuzz_claim_usedLeafRevertsAtAnyIndex` |
| The public root is not a leaf | `test_claim_revertsOnTheRootWithAnEmptyProof`, `testFuzz_claim_revertsOnAnEmptyProof`, `test_claim_rootWithEmptyProofIsRefused_andHoldersStillClaim`, `test_verifyLeaf_refusesTheRootWithAnEmptyProof` |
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
| Requester | before launch | Check that the tree behind the root above has at least two leaves, one leaf per claim, and uses sorted-pair `keccak256`. Decide whether claims must be bound to index and account on chain (limit 5 above); if so, give the leaf encoding before the contract is deployed, because it cannot be changed afterwards. |
| Requester | before `UNLOCK_AT` | Give each claimant their leaf and proof, with the leaf encoding, so they can build `claim` calls. A proof handed out privately cannot be copied before its holder uses it; a public proof list lets anyone claim any leaf first (limit 3). |
| Claimants | `UNLOCK_AT` to `EXPIRES_AT - 1` | Call `claim(index, leaf, proof)`. Claims are refused outside the window and there is no extension. |
| Whoever consumes claims | any time | Validate each `DropClaimed` against the leaf set and decide whose claim to honour (see "Assumptions and known limits"). |
| Owner | from `EXPIRES_AT` on | If the vault holds ETH, call `sweepAfterExpiry(to)` from `0x293a101C65A367263141E0F354f1c6fCD190CEf3`. Optional. |
| Deployer | at launch | Deploy the bytecode as built, with no arguments and no value, and verify the source on the explorer. This repository holds no keys and broadcasts nothing. |

## Dependencies

Vendored as ordinary files under `lib/`, no submodules:

- `lib/openzeppelin-contracts` — OpenZeppelin Contracts 5.6.1 (MIT). Used: `MerkleProof`, `ReentrancyGuard`.
- `lib/forge-std` — forge-std 1.9.7 (MIT or Apache-2.0). Tests only.
