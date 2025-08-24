;; Digital Asset Custody Platform - Core Contract
;; Handles primary custody operations, asset management, and institutional controls

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-INSUFFICIENT-BALANCE (err u102))
(define-constant ERR-ASSET-NOT-FOUND (err u103))
(define-constant ERR-INVALID-RECIPIENT (err u104))
(define-constant ERR-CUSTODY-LOCKED (err u105))
(define-constant ERR-INVALID-TIMELOCK (err u106))
(define-constant ERR-TIMELOCK-NOT-EXPIRED (err u107))
(define-constant ERR-INVALID-THRESHOLD (err u108))

;; Data Variables
(define-data-var contract-active bool true)
(define-data-var emergency-mode bool false)
(define-data-var total-assets-under-custody uint u0)

;; Data Maps
(define-map custody-accounts
  { account: principal }
  {
    stx-balance: uint,
    active: bool,
    created-at: uint,
    last-activity: uint,
    account-type: (string-ascii 20)
  }
)

(define-map asset-holdings
  { account: principal, asset-contract: principal }
  {
    balance: uint,
    locked: bool,
    lock-expiry: uint,
    insurance-covered: bool
  }
)

(define-map timelock-transactions
  { tx-id: uint }
  {
    sender: principal,
    recipient: principal,
    amount: uint,
    asset-contract: (optional principal),
    unlock-height: uint,
    executed: bool,
    approved-signatures: uint,
    required-signatures: uint
  }
)

(define-map authorized-operators
  { operator: principal }
  {
    role: (string-ascii 20),
    active: bool,
    permissions: uint,
    added-by: principal,
    added-at: uint
  }
)

;; Data Variable for transaction counter
(define-data-var next-tx-id uint u1)

;; Authorization Functions
(define-private (is-authorized (caller principal) (required-role (string-ascii 20)))
  (let ((operator-data (map-get? authorized-operators { operator: caller })))
    (match operator-data
      operator (and
        (get active operator)
        (is-eq (get role operator) required-role))
      false)))

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER))

(define-private (is-emergency-authorized (caller principal))
  (or
    (is-contract-owner caller)
    (is-authorized caller "admin")))

;; Account Management Functions
(define-public (create-custody-account (account principal) (account-type (string-ascii 20)))
  (begin
    (asserts! (or (is-contract-owner tx-sender) (is-authorized tx-sender "admin")) ERR-NOT-AUTHORIZED)
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)
    (asserts! (is-none (map-get? custody-accounts { account: account })) ERR-INVALID-RECIPIENT)

    (map-set custody-accounts
      { account: account }
      {
        stx-balance: u0,
        active: true,
        created-at: block-height,
        last-activity: block-height,
        account-type: account-type
      })

    (ok true)))

(define-public (deactivate-custody-account (account principal))
  (begin
    (asserts! (or (is-contract-owner tx-sender) (is-authorized tx-sender "admin")) ERR-NOT-AUTHORIZED)
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)

    (let ((account-data (unwrap! (map-get? custody-accounts { account: account }) ERR-ASSET-NOT-FOUND)))
      (map-set custody-accounts
        { account: account }
        (merge account-data { active: false, last-activity: block-height }))
      (ok true))))

;; Asset Deposit Functions
(define-public (deposit-stx (amount uint))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)
    (asserts! (not (var-get emergency-mode)) ERR-CUSTODY-LOCKED)

    (let ((account-data (default-to
            { stx-balance: u0, active: true, created-at: block-height, last-activity: block-height, account-type: "individual" }
            (map-get? custody-accounts { account: tx-sender }))))

      (asserts! (get active account-data) ERR-NOT-AUTHORIZED)

      (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

      (map-set custody-accounts
        { account: tx-sender }
        (merge account-data
          {
            stx-balance: (+ (get stx-balance account-data) amount),
            last-activity: block-height
          }))

      (var-set total-assets-under-custody (+ (var-get total-assets-under-custody) amount))
      (ok amount))))

;; Asset Withdrawal Functions
(define-public (withdraw-stx (amount uint) (recipient principal))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)
    (asserts! (not (var-get emergency-mode)) ERR-CUSTODY-LOCKED)

    (let ((account-data (unwrap! (map-get? custody-accounts { account: tx-sender }) ERR-ASSET-NOT-FOUND)))
      (asserts! (get active account-data) ERR-NOT-AUTHORIZED)
      (asserts! (>= (get stx-balance account-data) amount) ERR-INSUFFICIENT-BALANCE)

      (try! (as-contract (stx-transfer? amount tx-sender recipient)))

      (map-set custody-accounts
        { account: tx-sender }
        (merge account-data
          {
            stx-balance: (- (get stx-balance account-data) amount),
            last-activity: block-height
          }))

      (var-set total-assets-under-custody (- (var-get total-assets-under-custody) amount))
      (ok amount))))

;; Time-locked Transaction Functions
(define-public (create-timelock-transaction
    (recipient principal)
    (amount uint)
    (asset-contract (optional principal))
    (unlock-delay uint)
    (required-sigs uint))
  (begin
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> unlock-delay u0) ERR-INVALID-TIMELOCK)
    (asserts! (and (> required-sigs u0) (<= required-sigs u10)) ERR-INVALID-THRESHOLD)
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)

    (let ((tx-id (var-get next-tx-id))
          (unlock-height (+ block-height unlock-delay)))

      (map-set timelock-transactions
        { tx-id: tx-id }
        {
          sender: tx-sender,
          recipient: recipient,
          amount: amount,
          asset-contract: asset-contract,
          unlock-height: unlock-height,
          executed: false,
          approved-signatures: u0,
          required-signatures: required-sigs
        })

      (var-set next-tx-id (+ tx-id u1))
      (ok tx-id))))

(define-public (execute-timelock-transaction (tx-id uint))
  (begin
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)

    (let ((tx-data (unwrap! (map-get? timelock-transactions { tx-id: tx-id }) ERR-ASSET-NOT-FOUND)))
      (asserts! (not (get executed tx-data)) ERR-INVALID-AMOUNT)
      (asserts! (>= block-height (get unlock-height tx-data)) ERR-TIMELOCK-NOT-EXPIRED)
      (asserts! (>= (get approved-signatures tx-data) (get required-signatures tx-data)) ERR-NOT-AUTHORIZED)

      (match (get asset-contract tx-data)
        asset-contract
          ;; Handle SIP-010 token transfer (placeholder for future implementation)
          (begin
            (map-set timelock-transactions
              { tx-id: tx-id }
              (merge tx-data { executed: true }))
            (ok true))
        ;; Handle STX transfer
        (begin
          (let ((sender-data (unwrap! (map-get? custody-accounts { account: (get sender tx-data) }) ERR-ASSET-NOT-FOUND)))
            (asserts! (>= (get stx-balance sender-data) (get amount tx-data)) ERR-INSUFFICIENT-BALANCE)

            (try! (as-contract (stx-transfer? (get amount tx-data) tx-sender (get recipient tx-data))))

            (map-set custody-accounts
              { account: (get sender tx-data) }
              (merge sender-data
                {
                  stx-balance: (- (get stx-balance sender-data) (get amount tx-data)),
                  last-activity: block-height
                }))

            (map-set timelock-transactions
              { tx-id: tx-id }
              (merge tx-data { executed: true }))

            (ok true)))))))

;; Operator Management Functions
(define-public (add-operator (operator principal) (role (string-ascii 20)) (permissions uint))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (var-get contract-active) ERR-CUSTODY-LOCKED)

    (map-set authorized-operators
      { operator: operator }
      {
        role: role,
        active: true,
        permissions: permissions,
        added-by: tx-sender,
        added-at: block-height
      })
    (ok true)))

(define-public (remove-operator (operator principal))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)

    (let ((operator-data (unwrap! (map-get? authorized-operators { operator: operator }) ERR-ASSET-NOT-FOUND)))
      (map-set authorized-operators
        { operator: operator }
        (merge operator-data { active: false }))
      (ok true))))

;; Emergency Functions
(define-public (toggle-emergency-mode)
  (begin
    (asserts! (is-emergency-authorized tx-sender) ERR-NOT-AUTHORIZED)
    (var-set emergency-mode (not (var-get emergency-mode)))
    (ok (var-get emergency-mode))))

(define-public (pause-contract)
  (begin
    (asserts! (is-emergency-authorized tx-sender) ERR-NOT-AUTHORIZED)
    (var-set contract-active false)
    (ok true)))

(define-public (resume-contract)
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (var-set contract-active true)
    (var-set emergency-mode false)
    (ok true)))

;; Read-only Functions
(define-read-only (get-custody-account (account principal))
  (map-get? custody-accounts { account: account }))

(define-read-only (get-asset-holding (account principal) (asset-contract principal))
  (map-get? asset-holdings { account: account, asset-contract: asset-contract }))

(define-read-only (get-timelock-transaction (tx-id uint))
  (map-get? timelock-transactions { tx-id: tx-id }))

(define-read-only (get-operator-info (operator principal))
  (map-get? authorized-operators { operator: operator }))

(define-read-only (get-contract-status)
  {
    active: (var-get contract-active),
    emergency-mode: (var-get emergency-mode),
    total-assets: (var-get total-assets-under-custody),
    next-tx-id: (var-get next-tx-id)
  })

(define-read-only (is-account-active (account principal))
  (match (map-get? custody-accounts { account: account })
    account-data (get active account-data)
    false))

;; Initialize contract with owner as admin
(map-set authorized-operators
  { operator: CONTRACT-OWNER }
  {
    role: "admin",
    active: true,
    permissions: u255,
    added-by: CONTRACT-OWNER,
    added-at: block-height
  })
