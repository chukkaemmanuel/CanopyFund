# CanopyFund

CanopyFund is a community-governed funding protocol built on the Stacks blockchain. It channels pooled STX capital into sustainability research and eco-innovation project pipelines through a transparent, stake-weighted governance system. Members stake STX to gain voting power, propose and evaluate funding requests, and collectively decide which projects receive disbursements — all enforced on-chain by Clarity smart contracts.

---

## Table of Contents

- [Overview](#overview)
- [Architecture](#architecture)
- [Features](#features)
- [Governance Parameters](#governance-parameters)
- [Contract Functions](#contract-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Member Management](#member-management)
  - [Proposal Lifecycle](#proposal-lifecycle)
  - [Fund Execution](#fund-execution)
  - [Treasury Management](#treasury-management)
  - [Governance Parameter Updates](#governance-parameter-updates)
- [Error Reference](#error-reference)
- [Proposal Status Codes](#proposal-status-codes)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

CanopyFund operates as a decentralized grant fund governed entirely by its members. Any principal can join by staking a minimum amount of STX. Membership grants the right to submit funding proposals and to vote on proposals submitted by others. Voting weight is proportional to a member's staked balance at the time of the vote. Proposals that satisfy both a quorum requirement and a majority approval threshold are marked approved and become eligible for execution, at which point the requested STX is transferred directly to the designated project lead. A configurable protocol fee is withheld from each disbursement and accumulates in an on-chain treasury controlled by the contract owner.

---

## Architecture

```
Member stakes STX
        |
        v
 [members map] --> total-staked counter
        |
        v
Member submits proposal
        |
        v
 [proposals map] <-- snapshot of total-staked at creation
        |
        v
Members vote FOR / AGAINST (stake locked during open vote)
        |
        v
Voting window expires --> finalize-proposal()
        |
        +--> REJECTED (quorum or majority not met)
        |
        +--> APPROVED
                |
                v
        execute-proposal()
                |
                +--> protocol fee --> [treasury-balance]
                |
                +--> payout --> recipient principal
```

The contract follows a checks-effects-interactions pattern in `execute-proposal`: the proposal status is written to EXECUTED before any external STX transfer is made, preventing re-entrancy.

Clarity does not support on-chain iteration. Stake locks are therefore managed lazily: each voter calls `release-my-vote-lock` individually after a proposal is finalized to decrement their own `active-votes` counter and regain the ability to unstake.

---

## Features

- **Stake-weighted membership.** STX staked by a member determines their voting weight. Members may top up their stake at any time.
- **Open proposal submission.** Any current member may submit a funding proposal specifying a title, description, recipient address, and requested amount. Proposers cannot designate themselves as the recipient.
- **Time-bounded voting.** Each proposal has a configurable voting window measured in Stacks block heights. Votes cast outside the window are rejected.
- **Quorum and approval thresholds.** A proposal passes only when the fraction of total staked weight that participated meets or exceeds the quorum threshold and the fraction of cast votes that are FOR meets or exceeds the approval threshold. Both thresholds are expressed in basis points and are independently configurable.
- **Snapshot-based quorum.** Quorum is evaluated against the total staked weight recorded at the moment the proposal was created, preventing post-submission stake manipulation from affecting passage.
- **Stake locking.** A member's stake is locked against withdrawal for as long as they have active votes on open proposals, preventing vote-and-exit attacks.
- **Lazy stake release.** After a proposal is finalized, each voter calls `release-my-vote-lock` to release their own lock, keeping gas costs predictable and avoiding unbounded loops.
- **On-chain fund execution.** Approved proposals can be executed by any caller. Execution transfers the net payout (after fee) directly to the recipient in a single STX transfer.
- **Protocol fee treasury.** A basis-point fee is withheld from every disbursement and accumulates in a tracked treasury balance. The owner can withdraw accumulated fees to any destination.
- **Owner-governed parameters.** The contract owner can update the minimum stake, voting period, quorum threshold, approval threshold, and protocol fee without redeploying the contract.

---

## Governance Parameters

| Parameter | Data Variable | Default | Description |
|---|---|---|---|
| Minimum stake | `min-stake` | 1,000,000 uSTX (1 STX) | Minimum deposit required to join or top up. |
| Voting period | `voting-period` | 1,440 blocks (~10 days) | Number of blocks a proposal accepts votes. |
| Quorum threshold | `quorum-threshold` | 2,000 bps (20%) | Minimum fraction of snapshot total-staked that must vote. |
| Approval threshold | `approval-threshold` | 5,001 bps (>50%) | Minimum fraction of cast votes that must be FOR. |
| Protocol fee | `protocol-fee-bps` | 100 bps (1%) | Fee retained from each disbursement; maximum 1,000 bps (10%). |

All values are stored in micro-STX (uSTX) for amounts and basis points (1/100 of a percent) for ratios.

---

## Contract Functions

### Read-Only Functions

---

#### `get-member`

```
(get-member (address principal))
```

Returns the member record for the given address, or `none` if the address is not a member.

**Response type:** `(optional { stake: uint, joined-at: uint, active-votes: uint })`

| Field | Description |
|---|---|
| `stake` | Current staked balance in uSTX. |
| `joined-at` | Block height of the first stake deposit. |
| `active-votes` | Number of currently open proposals on which the member has voted. |

---

#### `get-proposal`

```
(get-proposal (proposal-id uint))
```

Returns the full proposal record for the given ID, or `none` if the ID does not exist.

**Response type:** `(optional { proposer, title, description, recipient, amount, status, votes-for, votes-against, start-block, end-block, snapshot-total })`

| Field | Description |
|---|---|
| `proposer` | Principal that submitted the proposal. |
| `title` | Short title string (max 80 ASCII characters). |
| `description` | Detailed description (max 500 ASCII characters). |
| `recipient` | Principal designated to receive the disbursement. |
| `amount` | Requested amount in uSTX. |
| `status` | Numeric status code (see [Proposal Status Codes](#proposal-status-codes)). |
| `votes-for` | Cumulative staked weight voted FOR. |
| `votes-against` | Cumulative staked weight voted AGAINST. |
| `start-block` | Block height at which voting opened. |
| `end-block` | Block height at which voting closes. |
| `snapshot-total` | Total staked weight at the time of proposal submission. |

---

#### `get-vote-record`

```
(get-vote-record (proposal-id uint) (voter principal))
```

Returns whether the given voter has voted on the given proposal and what their position was.

**Response type:** `(optional { voted: bool, support: bool })`

---

#### `get-total-staked`

```
(get-total-staked)
```

Returns the current sum of all member stakes in uSTX.

**Response type:** `uint`

---

#### `get-treasury-balance`

```
(get-treasury-balance)
```

Returns the accumulated protocol fees held in the treasury in uSTX.

**Response type:** `uint`

---

#### `get-proposal-count`

```
(get-proposal-count)
```

Returns the total number of proposals ever submitted (the current highest proposal ID).

**Response type:** `uint`

---

#### `get-governance-params`

```
(get-governance-params)
```

Returns a tuple containing all five mutable governance parameters.

**Response type:** `{ min-stake: uint, voting-period: uint, quorum-threshold: uint, approval-threshold: uint, protocol-fee-bps: uint }`

---

#### `is-voting-open`

```
(is-voting-open (proposal-id uint))
```

Returns `true` if the proposal exists, has `STATUS-PENDING`, and the current block height falls within its voting window.

**Response type:** `bool`

---

#### `compute-result`

```
(compute-result (proposal-id uint))
```

Evaluates whether a proposal meets quorum and approval thresholds based on recorded votes. Returns `true` if the proposal would pass, `false` otherwise or if the proposal does not exist or has a zero snapshot.

This function does not modify state and can be called at any time to preview the outcome before calling `finalize-proposal`.

**Response type:** `bool`

---

### Member Management

---

#### `stake`

```
(stake (amount uint))
```

Deposits STX into the contract to join the fund or to increase an existing stake. The caller must send at least `min-stake` uSTX if joining for the first time; existing members may top up any positive amount provided it is not zero.

The STX is transferred from `tx-sender` to the contract. The caller's stake record and the global `total-staked` counter are updated atomically.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount of uSTX to stake. Must be greater than zero and at least `min-stake` for new members. |

**Returns:** `(ok uint)` — the amount staked.

**Errors:**

| Code | Condition |
|---|---|
| `ERR-ZERO-AMOUNT (u103)` | `amount` is zero. |
| `ERR-INVALID-PARAMETER (u113)` | `amount` is less than the current `min-stake`. |

---

#### `unstake`

```
(unstake (amount uint))
```

Withdraws a specified amount of staked STX back to the caller. The full requested amount is returned; no fee is charged on withdrawal.

A member cannot unstake while `active-votes` is greater than zero (i.e., while they have cast votes on proposals that are still open). They must wait until those proposals are finalized and then call `release-my-vote-lock` for each one before withdrawing.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount of uSTX to withdraw. Must not exceed current stake. |

**Returns:** `(ok uint)` — the amount withdrawn.

**Errors:**

| Code | Condition |
|---|---|
| `ERR-NOT-MEMBER (u102)` | Caller is not a registered member. |
| `ERR-ZERO-AMOUNT (u103)` | `amount` is zero. |
| `ERR-INSUFFICIENT-BALANCE (u104)` | `amount` exceeds the caller's current stake. |
| `ERR-STAKE-LOCKED (u114)` | The caller has one or more active vote locks. |

---

### Proposal Lifecycle

---

#### `submit-proposal`

```
(submit-proposal (title (string-ascii 80))
                 (description (string-ascii 500))
                 (recipient principal)
                 (amount uint))
```

Creates a new funding proposal. Only current members may submit proposals. The proposer cannot designate themselves as the recipient. The proposal begins accepting votes immediately at the current block and closes after `voting-period` blocks.

The current `total-staked` is snapshotted into `snapshot-total` at creation time. This value is used for quorum calculation and is unaffected by subsequent stake changes.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `title` | `(string-ascii 80)` | Short human-readable title for the proposal. |
| `description` | `(string-ascii 500)` | Full description of the project and funding purpose. |
| `recipient` | `principal` | Address of the project lead who will receive the disbursement upon execution. |
| `amount` | `uint` | Requested funding amount in uSTX. |

**Returns:** `(ok uint)` — the newly assigned proposal ID.

**Errors:**

| Code | Condition |
|---|---|
| `ERR-NOT-MEMBER (u102)` | Caller is not a registered member. |
| `ERR-ZERO-AMOUNT (u103)` | `amount` is zero. |
| `ERR-SELF-VOTE (u115)` | `recipient` is the same as `tx-sender`. |

---

#### `vote`

```
(vote (proposal-id uint) (support bool))
```

Casts a FOR or AGAINST vote on an open proposal. Each member may vote at most once per proposal. The member's current staked balance is used as their voting weight. The member's `active-votes` counter is incremented, locking their stake until the proposal is finalized and they call `release-my-vote-lock`.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to vote on. |
| `support` | `bool` | `true` to vote FOR, `false` to vote AGAINST. |

**Returns:** `(ok true)`

**Errors:**

| Code | Condition |
|---|---|
| `ERR-NOT-MEMBER (u102)` | Caller is not a registered member. |
| `ERR-PROPOSAL-NOT-FOUND (u105)` | No proposal exists with the given ID. |
| `ERR-VOTING-CLOSED (u106)` | The voting window has closed or the proposal is not pending. |
| `ERR-ALREADY-VOTED (u108)` | Caller has already voted on this proposal. |

---

#### `finalize-proposal`

```
(finalize-proposal (proposal-id uint))
```

Evaluates a proposal after its voting window has closed and records the final status as either APPROVED or REJECTED. Any caller may invoke this function; it is not restricted to members or the owner. The proposal must still be in PENDING status.

`compute-result` is called internally to determine the outcome. If both quorum and approval thresholds are met, the status is set to APPROVED; otherwise it is set to REJECTED.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to finalize. |

**Returns:** `(ok uint)` — the new status code (`u1` for APPROVED, `u2` for REJECTED).

**Errors:**

| Code | Condition |
|---|---|
| `ERR-PROPOSAL-NOT-FOUND (u105)` | No proposal exists with the given ID. |
| `ERR-VOTING-OPEN (u107)` | The voting window has not yet closed. |
| `ERR-ALREADY-EXECUTED (u110)` | The proposal has already been finalized (status is not PENDING). |

---

#### `release-my-vote-lock`

```
(release-my-vote-lock (proposal-id uint))
```

Decrements the caller's `active-votes` counter after a proposal they voted on has been finalized. This allows the member to unstake once all their vote locks have been released.

Because Clarity does not support loops, stake locks are released lazily. Each voter must call this function once per finalized proposal they participated in. The caller must have voted on the proposal, and the proposal must no longer be in PENDING status.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the finalized proposal for which to release the lock. |

**Returns:** `(ok true)`

**Errors:**

| Code | Condition |
|---|---|
| `ERR-NOT-MEMBER (u102)` | Caller is not a member, or did not vote on the proposal. |
| `ERR-PROPOSAL-NOT-FOUND (u105)` | No proposal exists with the given ID. |
| `ERR-VOTING-OPEN (u107)` | The proposal is still in PENDING status. |

---

### Fund Execution

---

#### `execute-proposal`

```
(execute-proposal (proposal-id uint))
```

Disburses the approved funding to the proposal's designated recipient. Any caller may invoke this function once a proposal reaches APPROVED status. The function is not restricted to the contract owner or the proposer.

The protocol fee is computed as `(amount * protocol-fee-bps) / 10000` and is added to the treasury balance. The remaining net payout is transferred directly to the recipient in a single STX transfer.

The contract must hold sufficient free STX (total contract balance minus the treasury balance) to cover the full requested amount. The proposal status is updated to EXECUTED before any STX transfer is performed (checks-effects-interactions).

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the approved proposal to execute. |

**Returns:** `(ok uint)` — the net payout amount transferred to the recipient (after fee).

**Errors:**

| Code | Condition |
|---|---|
| `ERR-PROPOSAL-NOT-FOUND (u105)` | No proposal exists with the given ID. |
| `ERR-PROPOSAL-NOT-APPROVED (u109)` | The proposal status is not APPROVED. |
| `ERR-INSUFFICIENT-FUNDS (u111)` | The contract's free STX balance is less than the requested amount. |
| `ERR-TRANSFER-FAILED (u112)` | The STX transfer to the recipient failed. |

---

### Treasury Management

---

#### `withdraw-treasury`

```
(withdraw-treasury (amount uint) (destination principal))
```

Transfers accumulated protocol fees from the treasury to any destination address. Restricted to the contract owner.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount of uSTX to withdraw from the treasury. |
| `destination` | `principal` | Address to receive the treasury funds. |

**Returns:** `(ok uint)` — the amount withdrawn.

**Errors:**

| Code | Condition |
|---|---|
| `ERR-NOT-OWNER (u100)` | Caller is not the contract owner. |
| `ERR-ZERO-AMOUNT (u103)` | `amount` is zero. |
| `ERR-INSUFFICIENT-FUNDS (u111)` | `amount` exceeds the current treasury balance. |

---

### Governance Parameter Updates

All governance update functions are restricted to the contract owner (`CONTRACT-OWNER`, fixed at deploy time to the deploying principal).

---

#### `set-min-stake`

```
(set-min-stake (new-min uint))
```

Updates the minimum STX deposit required to join the fund. Must be greater than zero.

**Returns:** `(ok uint)` — the new minimum stake.

---

#### `set-voting-period`

```
(set-voting-period (new-period uint))
```

Updates the number of blocks that proposals remain open for voting. Must be greater than zero. Changes apply only to proposals submitted after the update.

**Returns:** `(ok uint)` — the new voting period in blocks.

---

#### `set-quorum-threshold`

```
(set-quorum-threshold (new-threshold uint))
```

Updates the quorum requirement in basis points. Must be between 0 and 10,000 inclusive. A value of `2000` means 20% of snapshot-total staked weight must participate.

**Returns:** `(ok uint)` — the new quorum threshold in basis points.

---

#### `set-approval-threshold`

```
(set-approval-threshold (new-threshold uint))
```

Updates the approval requirement in basis points. Must be between 1 and 10,000 inclusive. A value of `5001` means more than 50% of cast votes must be FOR.

**Returns:** `(ok uint)` — the new approval threshold in basis points.

---

#### `set-protocol-fee-bps`

```
(set-protocol-fee-bps (new-fee uint))
```

Updates the protocol fee charged on each disbursement. Expressed in basis points; maximum allowed value is `1000` (10%).

**Returns:** `(ok uint)` — the new protocol fee in basis points.

**Common errors for all governance setters:**

| Code | Condition |
|---|---|
| `ERR-NOT-OWNER (u100)` | Caller is not the contract owner. |
| `ERR-INVALID-PARAMETER (u113)` | The provided value is outside the allowed range. |

---

## Error Reference

| Constant | Code | Description |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller must be the contract owner. |
| `ERR-ALREADY-MEMBER` | `u101` | Reserved; address is already a member. |
| `ERR-NOT-MEMBER` | `u102` | Caller is not a registered member (or did not vote). |
| `ERR-ZERO-AMOUNT` | `u103` | Amount argument must be greater than zero. |
| `ERR-INSUFFICIENT-BALANCE` | `u104` | Requested withdrawal exceeds staked balance. |
| `ERR-PROPOSAL-NOT-FOUND` | `u105` | No proposal exists for the given ID. |
| `ERR-VOTING-CLOSED` | `u106` | The proposal's voting window is not currently open. |
| `ERR-VOTING-OPEN` | `u107` | The proposal's voting window has not yet closed. |
| `ERR-ALREADY-VOTED` | `u108` | Member has already cast a vote on this proposal. |
| `ERR-PROPOSAL-NOT-APPROVED` | `u109` | Proposal must be in APPROVED status to execute. |
| `ERR-ALREADY-EXECUTED` | `u110` | Proposal has already been finalized or executed. |
| `ERR-INSUFFICIENT-FUNDS` | `u111` | Contract does not hold enough free STX. |
| `ERR-TRANSFER-FAILED` | `u112` | An STX transfer failed unexpectedly. |
| `ERR-INVALID-PARAMETER` | `u113` | A governance parameter value is out of range. |
| `ERR-STAKE-LOCKED` | `u114` | Member's stake is locked due to active votes. |
| `ERR-SELF-VOTE` | `u115` | Proposer cannot designate themselves as the recipient. |

---

## Proposal Status Codes

| Constant | Value | Meaning |
|---|---|---|
| `STATUS-PENDING` | `u0` | Proposal has been submitted; voting is open or has not yet been finalized. |
| `STATUS-APPROVED` | `u1` | Proposal passed quorum and approval thresholds; eligible for execution. |
| `STATUS-REJECTED` | `u2` | Proposal failed to meet quorum or approval thresholds. |
| `STATUS-EXECUTED` | `u3` | Funds have been disbursed to the recipient. |

---

## Installation

CanopyFund is developed and tested using [Clarinet](https://github.com/hirosystems/clarinet), Hiro's Clarity development toolkit.

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet#installation) v2.x or later
- [Node.js](https://nodejs.org/) v18 or later (for the Clarinet test runner)
- Git

### Clone the repository

```bash
git clone https://github.com/your-org/canopyfund.git
cd canopyfund
```

### Initialize the project (if starting from scratch)

```bash
clarinet new canopyfund
cd canopyfund
```

### Add the contract

Copy `canopyfund.clar` into the `contracts/` directory:

```bash
cp /path/to/canopyfund.clar contracts/canopyfund.clar
```

Register the contract in `Clarinet.toml`:

```toml
[contracts.canopyfund]
path = "contracts/canopyfund.clar"
clarity_version = 3
epoch = "3.0"
```

### Verify the contract

```bash
clarinet check
```

A successful check produces no errors and prints a contract analysis summary.

---

## Running Tests

Place test files in the `tests/` directory. Clarinet supports both TypeScript (Vitest) and native Clarinet unit tests.

### TypeScript tests (recommended)

```bash
npm install
clarinet test
```

### Interactive console

Launch a REPL with the contract pre-loaded for manual exploration:

```bash
clarinet console
```

Example REPL session:

```
>> (contract-call? .canopyfund stake u5000000)
(ok u5000000)

>> (contract-call? .canopyfund get-member tx-sender)
(some { stake: u5000000, joined-at: u1, active-votes: u0 })

>> (contract-call? .canopyfund get-governance-params)
{ min-stake: u1000000, voting-period: u1440, quorum-threshold: u2000,
  approval-threshold: u5001, protocol-fee-bps: u100 }
```

---

## Deployment

### Testnet deployment

1. Configure your testnet account in `settings/Testnet.toml` or via the Stacks CLI.

2. Ensure your deployer address holds sufficient STX for the transaction fee.

3. Deploy using the Stacks CLI:

```bash
stacks-cli deploy \
  --network testnet \
  --contract-name canopyfund \
  --contract-file contracts/canopyfund.clar \
  --fee 2000
```

Or using Clarinet's deployment plans:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

4. Record the deployed contract address for frontend or integration use:

```
ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM.canopyfund
```

### Mainnet deployment

1. Audit the contract thoroughly before mainnet deployment. Pay particular attention to the treasury withdrawal path, the fee calculation, and the quorum/approval threshold arithmetic.

2. Set the deployment network to mainnet in your Clarinet configuration:

```bash
clarinet deployments generate --mainnet
clarinet deployments apply --mainnet
```

3. After deployment, verify the contract is live by querying governance parameters:

```bash
stacks-cli call-read-only \
  --contract ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM.canopyfund \
  --function get-governance-params \
  --network mainnet
```

### Post-deployment checklist

- [ ] Verify `CONTRACT-OWNER` is set to the intended deployer address.
- [ ] Confirm default governance parameters match the intended initial configuration.
- [ ] Test the full proposal lifecycle on testnet before directing members to mainnet.
- [ ] Communicate the deployed contract address and the minimum stake requirement to prospective members.
- [ ] Establish a process for members to call `release-my-vote-lock` after each finalized proposal.

---

## Security Considerations

- **Checks-effects-interactions.** `execute-proposal` updates the proposal status to EXECUTED before performing the STX transfer, preventing re-entrancy within the same transaction.
- **Snapshot-based quorum.** Total staked weight is snapshotted at proposal creation time. Late stake deposits cannot artificially raise the quorum bar after a proposal is submitted.
- **Vote-lock enforcement.** Members cannot withdraw stake while they have unresolved active votes, eliminating the vote-and-exit vector.
- **Self-dealing prevention.** The `submit-proposal` function rejects proposals where the proposer and recipient are the same principal.
- **Treasury isolation.** The treasury balance is tracked as a separate counter. `execute-proposal` subtracts the treasury balance from the contract's total STX balance before checking available funds, ensuring treasury reserves are never inadvertently disbursed to grant recipients.
- **Owner key custody.** The `CONTRACT-OWNER` constant is fixed to `tx-sender` at deploy time and cannot be changed after deployment. Secure the deployer private key carefully, as it controls all governance parameters and treasury withdrawals.
- **No upgradeability.** Clarity contracts are immutable once deployed. Any parameter changes require calling the designated setter functions; logic changes require redeployment to a new contract address.
- **Integer arithmetic.** All fee and threshold calculations use integer basis-point arithmetic. The maximum protocol fee is capped at 1,000 bps (10%) by the `set-protocol-fee-bps` setter.

---

## License

This project is released under the MIT License. See `LICENSE` for details.