;; CanopyFund
;; Channels community-governed capital into sustainability research
;; and eco-innovation project pipelines.
;;
;; Architecture overview:
;;   - Members stake STX to join the fund and gain voting power.
;;   - Anyone may submit a project proposal with a requested budget.
;;   - Members vote FOR or AGAINST each proposal within a voting window.
;;   - Proposals that reach quorum and a majority approval are "approved".
;;   - The contract owner (or any member) can execute approved proposals to
;;     disburse funds directly to the project lead.
;;   - Members may withdraw their stake at any time unless it is locked
;;     during an active vote they have not yet cast.
;;   - A configurable protocol fee (basis points) is retained on each
;;     disbursement and accumulates in the treasury.
;;   - The contract owner can adjust governance parameters and withdraw
;;     treasury fees.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-ALREADY-MEMBER        (err u101))
(define-constant ERR-NOT-MEMBER            (err u102))
(define-constant ERR-ZERO-AMOUNT           (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u104))
(define-constant ERR-PROPOSAL-NOT-FOUND    (err u105))
(define-constant ERR-VOTING-CLOSED         (err u106))
(define-constant ERR-VOTING-OPEN           (err u107))
(define-constant ERR-ALREADY-VOTED         (err u108))
(define-constant ERR-PROPOSAL-NOT-APPROVED (err u109))
(define-constant ERR-ALREADY-EXECUTED      (err u110))
(define-constant ERR-INSUFFICIENT-FUNDS    (err u111))
(define-constant ERR-TRANSFER-FAILED       (err u112))
(define-constant ERR-INVALID-PARAMETER     (err u113))
(define-constant ERR-STAKE-LOCKED          (err u114))
(define-constant ERR-SELF-VOTE             (err u115))

;; Proposal status codes
(define-constant STATUS-PENDING  u0)
(define-constant STATUS-APPROVED u1)
(define-constant STATUS-REJECTED u2)
(define-constant STATUS-EXECUTED u3)

;; ---------------------------------------------------------------------------
;; Governance parameters (mutable by owner)
;; ---------------------------------------------------------------------------

;; Minimum STX (in micro-STX) required to become a member
(define-data-var min-stake uint u1000000)          ;; 1 STX

;; Number of Stacks blocks a proposal stays open for voting
(define-data-var voting-period uint u1440)         ;; ~10 days at ~10 min/block

;; Minimum fraction of total staked weight that must vote (basis points, 0-10000)
(define-data-var quorum-threshold uint u2000)      ;; 20 %

;; Minimum fraction of votes cast that must be FOR (basis points, 0-10000)
(define-data-var approval-threshold uint u5001)    ;; >50 %

;; Protocol fee retained on each disbursement (basis points, 0-1000)
(define-data-var protocol-fee-bps uint u100)       ;; 1 %

;; Accumulated treasury fees (micro-STX)
(define-data-var treasury-balance uint u0)

;; Running proposal counter
(define-data-var proposal-count uint u0)

;; Total staked weight across all members
(define-data-var total-staked uint u0)

;; ---------------------------------------------------------------------------
;; Data maps
;; ---------------------------------------------------------------------------

;; Member registry
(define-map members
  { address: principal }
  {
    stake:          uint,   ;; micro-STX staked
    joined-at:      uint,   ;; block height of first deposit
    active-votes:   uint    ;; number of proposals currently being voted on
  }
)

;; Proposal registry
(define-map proposals
  { proposal-id: uint }
  {
    proposer:       principal,
    title:          (string-ascii 80),
    description:    (string-ascii 500),
    recipient:      principal,  ;; project lead / grant receiver
    amount:         uint,       ;; requested micro-STX
    status:         uint,
    votes-for:      uint,       ;; cumulative staked weight voting FOR
    votes-against:  uint,       ;; cumulative staked weight voting AGAINST
    start-block:    uint,
    end-block:      uint,
    snapshot-total: uint        ;; total-staked at time of proposal creation
  }
)

;; Tracks whether a member has voted on a specific proposal
(define-map vote-records
  { proposal-id: uint, voter: principal }
  { voted: bool, support: bool }
)

;; ---------------------------------------------------------------------------
;; Read-only helpers
;; ---------------------------------------------------------------------------

(define-read-only (get-member (address principal))
  (map-get? members { address: address })
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-vote-record (proposal-id uint) (voter principal))
  (map-get? vote-records { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-total-staked)
  (var-get total-staked)
)

(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

(define-read-only (get-proposal-count)
  (var-get proposal-count)
)

(define-read-only (get-governance-params)
  {
    min-stake:          (var-get min-stake),
    voting-period:      (var-get voting-period),
    quorum-threshold:   (var-get quorum-threshold),
    approval-threshold: (var-get approval-threshold),
    protocol-fee-bps:   (var-get protocol-fee-bps)
  }
)

;; Returns true when a proposal is currently accepting votes
(define-read-only (is-voting-open (proposal-id uint))
  (match (get-proposal proposal-id)
    proposal (and
                (is-eq (get status proposal) STATUS-PENDING)
                (>= stacks-block-height (get start-block proposal))
                (<= stacks-block-height (get end-block proposal)))
    false
  )
)

;; Compute whether a closed proposal has reached quorum and approval thresholds
(define-read-only (compute-result (proposal-id uint))
  (match (get-proposal proposal-id)
    proposal
      (let (
        (snapshot   (get snapshot-total proposal))
        (for-votes  (get votes-for proposal))
        (against    (get votes-against proposal))
        (total-cast (+ for-votes against))
      )
        (if (is-eq snapshot u0)
          false
          (let (
            (quorum-met   (>= (* total-cast u10000) (* snapshot (var-get quorum-threshold))))
            (majority-met (>= (* for-votes u10000) (* total-cast (var-get approval-threshold))))
          )
            (and quorum-met majority-met)
          )
        )
      )
    false
  )
)

;; ---------------------------------------------------------------------------
;; Member management
;; ---------------------------------------------------------------------------

;; Stake STX and join / top-up membership.
;; The caller sends STX which is locked in the contract.
(define-public (stake (amount uint))
  (begin
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= amount (var-get min-stake)) ERR-INVALID-PARAMETER)

    ;; Transfer STX from caller to this contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

    (match (get-member tx-sender)
      existing
        ;; Top-up existing stake
        (map-set members
          { address: tx-sender }
          (merge existing { stake: (+ (get stake existing) amount) })
        )
      ;; New member
      (map-set members
        { address: tx-sender }
        {
          stake:        amount,
          joined-at:    stacks-block-height,
          active-votes: u0
        }
      )
    )

    (var-set total-staked (+ (var-get total-staked) amount))
    (ok amount)
  )
)

;; Withdraw all or part of stake, provided no active vote lock applies.
(define-public (unstake (amount uint))
  (let (
    (member (unwrap! (get-member tx-sender) ERR-NOT-MEMBER))
  )
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (<= amount (get stake member)) ERR-INSUFFICIENT-BALANCE)
    ;; Prevent withdrawal while the member has active vote commitments
    (asserts! (is-eq (get active-votes member) u0) ERR-STAKE-LOCKED)

    (map-set members
      { address: tx-sender }
      (merge member { stake: (- (get stake member) amount) })
    )
    (var-set total-staked (- (var-get total-staked) amount))

    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    (ok amount)
  )
)

;; ---------------------------------------------------------------------------
;; Proposals
;; ---------------------------------------------------------------------------

;; Submit a new funding proposal.
;; Only current members may propose. The proposer cannot be the recipient.
(define-public (submit-proposal
    (title       (string-ascii 80))
    (description (string-ascii 500))
    (recipient   principal)
    (amount      uint))
  (let (
    (member (unwrap! (get-member tx-sender) ERR-NOT-MEMBER))
    (pid    (+ (var-get proposal-count) u1))
  )
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (not (is-eq tx-sender recipient)) ERR-SELF-VOTE)

    (map-set proposals
      { proposal-id: pid }
      {
        proposer:       tx-sender,
        title:          title,
        description:    description,
        recipient:      recipient,
        amount:         amount,
        status:         STATUS-PENDING,
        votes-for:      u0,
        votes-against:  u0,
        start-block:    stacks-block-height,
        end-block:      (+ stacks-block-height (var-get voting-period)),
        snapshot-total: (var-get total-staked)
      }
    )

    (var-set proposal-count pid)
    (ok pid)
  )
)

;; Cast a vote on an open proposal.
;; Voting weight equals the member's current stake.
;; A member's stake is locked (cannot be withdrawn) while they have open votes.
(define-public (vote (proposal-id uint) (support bool))
  (let (
    (member   (unwrap! (get-member tx-sender) ERR-NOT-MEMBER))
    (proposal (unwrap! (get-proposal proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (weight   (get stake member))
  )
    (asserts! (is-voting-open proposal-id) ERR-VOTING-CLOSED)
    (asserts! (is-none (get-vote-record proposal-id tx-sender)) ERR-ALREADY-VOTED)

    ;; Record the vote
    (map-set vote-records
      { proposal-id: proposal-id, voter: tx-sender }
      { voted: true, support: support }
    )

    ;; Update proposal tallies
    (if support
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal { votes-for: (+ (get votes-for proposal) weight) })
      )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal { votes-against: (+ (get votes-against proposal) weight) })
      )
    )

    ;; Lock the voter's stake for the duration of the proposal
    (map-set members
      { address: tx-sender }
      (merge member { active-votes: (+ (get active-votes member) u1) })
    )

    (ok true)
  )
)

;; After voting has closed, any member may call finalize to record the result.
;; Stake release is handled lazily via release-my-vote-lock, which each voter
;; calls themselves post-finalization (Clarity has no iteration / loops).
(define-public (finalize-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (get-proposal proposal-id) ERR-PROPOSAL-NOT-FOUND))
  )
    ;; Voting window must have ended
    (asserts! (> stacks-block-height (get end-block proposal)) ERR-VOTING-OPEN)
    ;; Must still be in pending state
    (asserts! (is-eq (get status proposal) STATUS-PENDING) ERR-ALREADY-EXECUTED)

    (let (
      (result     (compute-result proposal-id))
      (new-status (if result STATUS-APPROVED STATUS-REJECTED))
    )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal { status: new-status })
      )
      (ok new-status)
    )
  )
)

;; Voters call this after a proposal is finalized to release their stake lock.
(define-public (release-my-vote-lock (proposal-id uint))
  (let (
    (member   (unwrap! (get-member tx-sender) ERR-NOT-MEMBER))
    (proposal (unwrap! (get-proposal proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (vote-rec (unwrap! (get-vote-record proposal-id tx-sender) ERR-NOT-MEMBER))
  )
    ;; Proposal must no longer be pending
    (asserts! (not (is-eq (get status proposal) STATUS-PENDING)) ERR-VOTING-OPEN)
    ;; Must have voted on it
    (asserts! (get voted vote-rec) ERR-NOT-MEMBER)
    ;; Decrement the active-vote counter (floor at 0)
    (map-set members
      { address: tx-sender }
      (merge member {
        active-votes: (if (> (get active-votes member) u0)
                        (- (get active-votes member) u1)
                        u0)
      })
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Fund execution
;; ---------------------------------------------------------------------------

;; Execute an approved proposal: disburse funds to the project recipient.
;; Anyone may call this once the proposal is approved.
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (get-proposal proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (amount   (get amount proposal))
    (fee-bps  (var-get protocol-fee-bps))
  )
    (asserts! (is-eq (get status proposal) STATUS-APPROVED) ERR-PROPOSAL-NOT-APPROVED)

    (let (
      (fee       (/ (* amount fee-bps) u10000))
      (payout    (- amount fee))
      (available (- (stx-get-balance (as-contract tx-sender))
                    (var-get treasury-balance)))
    )
      ;; Contract must hold enough free (non-treasury) STX
      (asserts! (>= available amount) ERR-INSUFFICIENT-FUNDS)

      ;; Mark executed before external calls (checks-effects-interactions)
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal { status: STATUS-EXECUTED })
      )

      ;; Accumulate fee in treasury
      (var-set treasury-balance (+ (var-get treasury-balance) fee))

      ;; Disburse payout to recipient
      (try! (as-contract (stx-transfer? payout tx-sender (get recipient proposal))))

      (ok payout)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Treasury management (owner only)
;; ---------------------------------------------------------------------------

(define-public (withdraw-treasury (amount uint) (destination principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (<= amount (var-get treasury-balance)) ERR-INSUFFICIENT-FUNDS)

    (var-set treasury-balance (- (var-get treasury-balance) amount))
    (try! (as-contract (stx-transfer? amount tx-sender destination)))
    (ok amount)
  )
)

;; ---------------------------------------------------------------------------
;; Governance parameter updates (owner only)
;; ---------------------------------------------------------------------------

(define-public (set-min-stake (new-min uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> new-min u0) ERR-INVALID-PARAMETER)
    (var-set min-stake new-min)
    (ok new-min)
  )
)

(define-public (set-voting-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> new-period u0) ERR-INVALID-PARAMETER)
    (var-set voting-period new-period)
    (ok new-period)
  )
)

(define-public (set-quorum-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (<= new-threshold u10000) ERR-INVALID-PARAMETER)
    (var-set quorum-threshold new-threshold)
    (ok new-threshold)
  )
)

(define-public (set-approval-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> new-threshold u0) ERR-INVALID-PARAMETER)
    (asserts! (<= new-threshold u10000) ERR-INVALID-PARAMETER)
    (var-set approval-threshold new-threshold)
    (ok new-threshold)
  )
)

(define-public (set-protocol-fee-bps (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (<= new-fee u1000) ERR-INVALID-PARAMETER) ;; max 10 %
    (var-set protocol-fee-bps new-fee)
    (ok new-fee)
  )
)
