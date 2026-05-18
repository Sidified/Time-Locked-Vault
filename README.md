# TimeLockedVault

A custodial vault that holds ETH or ERC20 deposits for a user-specified duration, with an optional fallback beneficiary who can claim the funds after an additional grace period if the depositor does not return.

Built as a practice project to drill core Solidity patterns: time-based access control, multi-asset handling, custodial accounting, and adversarial testing.

## What the contract does

A user calls `deposit`, specifying:

- The asset (ETH via `address(0)`, or any standard ERC20)
- The amount
- A lock duration (how long the funds are locked from the depositor)
- An optional beneficiary address
- A beneficiary grace period (extra time after unlock during which only the depositor can withdraw)

After the lock duration passes, the depositor can call `withdraw` to retrieve their funds. Once both the lock duration *and* the beneficiary grace period have passed, the nominated beneficiary (if any) can also claim the funds via `claimAsBeneficiary`. Both parties race for the same flag — whoever claims first wins; the other path becomes inaccessible for that deposit.

The contract supports multiple independent deposits per user, each with its own asset, amount, timing, and beneficiary.

## Design decisions

Every choice here was deliberate. Most have trade-offs worth understanding.

### No admin, no privileged role

The contract has no owner, no pause function, no rescue mechanism. Once deployed, no address has the ability to drain it, freeze it, or change its parameters. The only functions that move funds out are `withdraw` and `claimAsBeneficiary`, both gated by per-deposit state.

**Trade-off:** if a critical bug is discovered post-deployment, there is no recovery path. This is the standard trust assumption for non-upgradeable DeFi primitives.

### Multiple deposits per user

Each user can make arbitrarily many deposits, each with independent terms. Storage is `mapping(address => mapping(uint256 => Deposit))`, with deposit IDs auto-incrementing per user.

**Why this over a single-deposit-per-user model:** the single-deposit model would force users to choose between locking up new funds (loses the new commitment if the old slot is still locked) or resetting the existing lock (defeats the purpose). Per-user-independent IDs is the more useful design.

### Authorization via storage layout, not explicit checks

The `withdraw(uint256 depositId)` function reads from `s_deposits[msg.sender][depositId]`. There is no separate "is this your deposit?" check, because the storage layout makes it impossible to access another user's deposits through this entry point. This is more gas-efficient and audit-readable than a redundant explicit auth check.

The asymmetric `claimAsBeneficiary(address depositor, uint256 depositId)` takes the depositor as an explicit parameter, because the caller is not the storage key. Authorization there is enforced by `require(d.beneficiary == msg.sender)`.

### Fee-on-transfer (FoT) tokens are explicitly rejected

The contract measures the actual amount received during `deposit` (balance-after minus balance-before) and reverts with `FeeOnTransferNotSupported` if the delta does not match the requested amount. This protects the contract's accounting invariant at the cost of incompatibility with FoT tokens like USDT-historical or RFI-style tokens.

**Trade-off:** rebasing tokens, elastic-supply tokens, and any token that mutates user balances outside of transfers are also not supported. These limitations are documented and out of scope for v1.

### Beneficiary immutability after deposit

Once a deposit is created, the beneficiary cannot be changed. To change a beneficiary, the depositor must withdraw and re-deposit (which restarts the lock).

**Trade-off:** less flexible for users whose circumstances change. Prevents an entire class of "beneficiary substitution" attacks and keeps the state machine minimal. Acceptable for v1.

### No partial withdrawals, no lock extension

Deposits are all-or-nothing. Once locked, the duration is fixed.

**Trade-off:** simpler state, fewer edge cases, smaller attack surface. Users who want flexibility can split into multiple smaller deposits.

## Security patterns

- **Checks-Effects-Interactions (CEI)** on both `withdraw` and `claimAsBeneficiary`. The `withdrawn` flag is set before the external transfer.
- **ReentrancyGuard** as defense-in-depth on all state-changing functions. CEI is the primary protection; the guard catches anything CEI misses.
- **SafeERC20** for all ERC20 transfers, to handle tokens that do not return a bool (USDT, BNB) and tokens that return false instead of reverting.
- **Custom errors** instead of revert strings, for gas efficiency and better tooling support.
- **Low-level `.call`** for ETH transfers (not `.transfer` or `.send`), with explicit bool return checking. This ensures compatibility with smart contract wallets that may use more than 2300 gas in their `receive` function.

## Testing

41 tests in total:

- **38 unit tests** covering happy paths, every revert branch, multi-user isolation, race conditions between depositor and beneficiary, asymmetric authorization, and boundary cases on time comparisons
- **2 fuzz tests** running 256 iterations each: round-trip amount preservation and time-boundary enforcement across random durations
- **1 invariant test** running 256 sequences × 500 calls = 128,000 random operations, verifying that the vault's ETH balance always equals the sum of unwithdrawn ETH deposits

Specific scenarios tested with custom mock contracts:

- `FeeOnTransferToken` — verifies the FoT detection path
- `RejectingReceiver` — verifies the `ETHTransferFailed` path
- `ReentrantAttacker` — verifies the `nonReentrant` modifier blocks reentry attempts during ERC20 transfer hooks

Run the full suite:

```bash
forge test
```

For verbose output including invariant test stats:

```bash
forge test -vv
```

## Known limitations

These are deliberate scope decisions for v1, documented for transparency:

- **No support for fee-on-transfer tokens.** Deposits will revert with `FeeOnTransferNotSupported`.
- **No support for rebasing or elastic-supply tokens.** Balance changes outside of transfers will desynchronize internal accounting.
- **No admin recovery.** Bugs discovered post-deployment are not patchable.
- **No partial withdrawals.** Deposits are claimed in full or not at all.
- **No beneficiary updates.** Beneficiaries are immutable per-deposit.
- **No upper bound on lock duration.** Users can lock funds for arbitrarily long durations (subject to `block.timestamp + lockDuration` not overflowing `uint256`).
- **Single invariant test only covers ETH accounting.** Per-token ERC20 invariant tracking is out of scope for v1.

## Local development

Built with [Foundry](https://book.getfoundry.sh/).

```bash
# Install dependencies
forge install

# Build
forge build

# Run all tests
forge test

# Simulate deployment locally
forge script script/DeployTimeLockedVault.s.sol
```

## License

MIT

### For a detailed walkthrough of the contract's design, invariants, and decision rationale, see [DESIGN.md](./DESIGN.md).