# TimeLockedVault — Design Document

A Solidity smart contract that allows users to deposit ETH or ERC20 tokens into a time-locked vault. Each deposit is independent, unlocks after a user-defined duration, and may optionally assign a beneficiary who can withdraw the funds if the depositor never returns.

Built to practice:

* Secure smart contract design patterns
* Authorization logic
* Time-based access control
* Safe asset handling

This document is the deep architectural reference. For a scannable summary, see `README.md`.

---

# Project Structure

```text
TimeLockedVault/
├── src/
│   └── TimeLockedVault.sol           # Main contract
├── test/
│   ├── TimeLockedVault.t.sol         # Unit + fuzz tests
│   ├── Invariants.t.sol              # Invariant tests
│   ├── mocks/
│   │   ├── MockERC20.sol             # Standard ERC20 mock
│   │   ├── FeeOnTransferToken.sol    # Fee-on-transfer mock
│   │   ├── RejectingReceiver.sol     # Rejects ETH transfers
│   │   └── ReentrantAttacker.sol     # Reentrancy attack mock
│   └── handlers/
│       └── VaultHandler.sol          # Invariant handler
├── script/
│   └── DeployTimeLockedVault.s.sol   # Deployment script
├── README.md                         # Project overview
├── DESIGN.md                         # This document
└── foundry.toml
```

---

# Overview

The contract supports:

* ETH deposits
* ERC20 token deposits
* Multiple independent deposits per user
* User-defined lock durations
* Optional beneficiary assignment
* Beneficiary grace-period based claiming
* Full withdrawals only (no partial withdrawals)
* Secure withdrawal patterns using CEI and reentrancy protection

Each deposit is immutable after creation except for the `withdrawn` flag.

---

# Core Design

Each deposit is stored independently using:

```solidity
mapping(address => mapping(uint256 => Deposit)) private s_deposits;
mapping(address => uint256) private s_depositCount;
```

* `s_deposits[user][depositId]` stores a specific deposit
* `s_depositCount[user]` tracks the next deposit ID for that user

Every user may create multiple deposits, and each deposit has its own:

* Asset
* Amount
* Unlock timing
* Beneficiary
* Withdrawal state

User deposit ID spaces are fully independent.

Example:

* Alice’s deposit `0` is unrelated to Bob’s deposit `0`

---

# Actors

## Depositor

The address that creates a deposit.

### Rights

* Deposit ETH or ERC20 tokens
* Withdraw their own deposit after unlock time
* Assign a beneficiary during deposit creation

---

## Beneficiary

An optional address assigned during deposit creation.

### Rights

May withdraw a specific deposit only after:

```text
unlockTime + beneficiaryGracePeriod
```

### Restrictions

* Cannot modify deposits
* Cannot withdraw before beneficiary unlock time
* Cannot be changed after deposit creation

---

## Anyone

Anyone may call view functions and inspect deposit data.

There is no privacy layer. The blockchain is public.

Storage marked `private` only blocks Solidity-level access, not external storage reads.

---

# Deposit Structure

```solidity
struct Deposit {
    address depositor;
    address token;
    uint256 amount;
    uint256 unlockTime;
    address beneficiary;
    uint256 beneficiaryUnlockTime;
    bool withdrawn;
}
```

## Notes

* `token == address(0)` represents ETH
* `withdrawn` permanently marks a claimed deposit
* Struct fields are intentionally not packed for gas optimization in favor of readability

---

# Deposit Flow

## Function Signature

```solidity
function deposit(
    address token,
    uint256 amount,
    uint256 lockDuration,
    address beneficiary,
    uint256 beneficiaryGracePeriod
) external payable nonReentrant
```

---

## ETH Deposits

If:

```solidity
token == address(0)
```

Then:

* `msg.value` must exactly equal `amount`
* ETH arrives automatically with the transaction

---

## ERC20 Deposits

If:

```solidity
token != address(0)
```

Then:

* `msg.value` must be zero
* User must approve the contract beforehand
* Contract pulls tokens using:

```solidity
SafeERC20.safeTransferFrom(...)
```

The contract measures the actual token amount received after the transfer and reverts if it does not match the requested amount.

This protects against fee-on-transfer tokens silently breaking accounting invariants.

---

# Deposit Validation Rules

The deposit function rejects invalid inputs.

## Amount Must Be Non-Zero

```solidity
amount > 0
```

Prevents useless storage spam.

---

## Lock Duration Must Be Non-Zero

```solidity
lockDuration > 0
```

Prevents instant-unlock deposits.

---

## Beneficiary Cannot Equal Depositor

If beneficiary exists:

```solidity
beneficiary != msg.sender
```

`beneficiary == address(0)` is allowed and represents “no beneficiary.”

---

## ETH Deposits Require Exact Value Match

```solidity
msg.value == amount
```

Rejects both underpayment and overpayment.

---

## ERC20 Deposits Cannot Include ETH

```solidity
msg.value == 0
```

Prevents accidental stuck ETH.

---

## Overflow Safety

Unlock timestamps use Solidity `0.8+` checked arithmetic.

Attempts such as:

```solidity
lockDuration = type(uint256).max
```

will automatically revert on overflow.

---

# Withdrawal Design

Deposits are withdrawn in full.

Partial withdrawals are intentionally unsupported.

---

# Depositor Withdrawal

## Function Signature

```solidity
function withdraw(uint256 depositId) external nonReentrant
```

## Requirements

* Deposit exists
* Deposit is not withdrawn
* Current time is greater than or equal to unlock time

Authorization is implicit in the storage layout:

```solidity
s_deposits[msg.sender][depositId]
```

Because the mapping is keyed by `msg.sender`, callers cannot access another user’s deposits through this function.

---

# Beneficiary Withdrawal

## Function Signature

```solidity
function claimAsBeneficiary(
    address depositor,
    uint256 depositId
) external nonReentrant
```

## Requirements

* Deposit exists
* Deposit is not withdrawn
* Beneficiary is set
* Caller is the assigned beneficiary
* Current time is greater than or equal to beneficiary unlock time

Funds always go to `msg.sender` after beneficiary verification.

---

# Race Condition Handling

After the beneficiary grace period, either:

* Depositor
* Beneficiary

may claim the deposit.

Only the first successful caller receives the funds.

The second call reverts with:

```solidity
DepositAlreadyWithdrawn
```

---

# Withdrawal Security

Withdrawals follow the:

```text
Checks → Effects → Interactions
```

pattern.

Order:

1. Validate authorization and timing
2. Mark deposit as withdrawn
3. Transfer assets

This prevents reentrancy-based double withdrawals.

---

# ETH Transfers

ETH withdrawals use:

```solidity
(bool ok, ) = recipient.call{value: amount}("");
if (!ok) revert TimeLockedVault__ETHTransferFailed();
```

`transfer()` and `send()` are intentionally avoided because they forward only 2300 gas.

---

# ERC20 Transfers

ERC20 withdrawals use:

```solidity
SafeERC20.safeTransfer(IERC20(token), recipient, amount)
```

`safeTransfer()` is used because the vault transfers from its own balance.

---

# Reentrancy Protection

The contract uses two layers of protection:

* CEI pattern
* `nonReentrant` modifier

The test suite verifies that malicious ERC20 callbacks cannot exploit withdrawals.

---

# Events

## Deposited

```solidity
event Deposited(
    address indexed depositor,
    uint256 indexed depositId,
    address token,
    uint256 amount,
    uint256 unlockTime,
    address beneficiary,
    uint256 beneficiaryUnlockTime
);
```

---

## Withdrawn

```solidity
event Withdrawn(
    address indexed depositor,
    uint256 indexed depositId,
    address indexed claimedBy,
    address token,
    uint256 amount
);
```

The `claimedBy` field distinguishes:

* Self-withdrawal
* Beneficiary claim

---

# View Functions

## Get Deposit Count

```solidity
function getDepositCount(address user)
    external
    view
    returns (uint256)
```

Returns total deposits created by a user.

---

## Get Deposit

```solidity
function getDeposit(address user, uint256 depositId)
    external
    view
    returns (Deposit memory)
```

Returns complete deposit information.

---

## Get All Deposits

```solidity
function getAllDeposits(address user)
    external
    view
    returns (Deposit[] memory)
```

Returns all deposits for a user.

Useful for frontends and indexing.

---

# Invariants

The following properties must always remain true.

---

## Token Accounting

For every asset:

```text
contract balance >= total unwithdrawn deposits
```

`>=` is used because anyone may externally send tokens to the contract.

---

## No Double Withdrawals

Once:

```solidity
withdrawn == true
```

No further transfers may occur.

---

## Time Ordering

For every deposit:

```text
beneficiaryUnlockTime >= unlockTime
```

---

## Deposit Immutability

All deposit fields except `withdrawn` are immutable after creation.

---

## Authorization

* Only depositors may call `withdraw`
* Only beneficiaries may call `claimAsBeneficiary`

---

# Testing

The suite includes:

* Unit tests
* Fuzz tests
* Invariant tests
* Reentrancy tests
* Failure-path tests

## Mock Contracts

### FeeOnTransferToken

Tests rejection of fee-on-transfer tokens.

### RejectingReceiver

Tests ETH transfer failure handling.

### ReentrantAttacker

Tests reentrancy protection.

---

## Run Tests

```bash
forge test
forge test -vv
forge test -vvvv
```

---

# Supported Assets

## Supported

* ETH
* Standard ERC20 tokens

---

## Unsupported

### Fee-On-Transfer Tokens

Rejected during deposit.

### Rebasing Tokens

Not supported because balances may change independently.

### Malicious ERC20 Tokens

Users deposit arbitrary unknown tokens at their own risk.

---

# Scope Decisions

## No Admin / Owner Role

The contract has:

* No owner
* No pause
* No rescue function

Only valid withdrawal paths can move funds.

---

## No Beneficiary Updates

Beneficiaries are immutable after deposit creation.

---

## No Partial Withdrawals

Deposits are all-or-nothing.

---

## No Lock Extension or Cancellation

Locks cannot be modified after deposit.

---

## No Upgradability

The contract is not proxy-based.

---

## No Frontend or Cross-Chain Support

Out of scope for v1.

---

# Known Limitations

* Struct fields are not packed for gas optimization
* No upper bound on lock duration
* No support for fee-on-transfer tokens
* No support for rebasing tokens
* `getAllDeposits()` may become expensive for large histories
* ERC20 invariant tracking is limited in v1
* Deployment cost is not optimized

---

# Security Considerations

## CEI Pattern

All state updates occur before external interactions.

---

## Reentrancy Defense

Protected by:

* CEI
* `nonReentrant`

Verified with dedicated attack tests.

---

## Authentication

Authentication always uses:

```solidity
msg.sender
```

`tx.origin` is never used.

---

## Deposit ID Isolation

Deposits are isolated per user via nested mappings.

---

## Public Visibility

All deposit data is publicly readable.

There is no privacy mechanism.
