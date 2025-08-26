;; Digital Asset Custody Platform - Insurance Integration Contract
;; Provides insurance policy management and claims processing capabilities

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u500))
(define-constant ERR-POLICY-NOT-FOUND (err u501))
(define-constant ERR-INVALID-POLICY (err u502))
(define-constant ERR-CLAIM-NOT-FOUND (err u503))
(define-constant ERR-INVALID-CLAIM (err u504))
(define-constant ERR-POLICY-EXPIRED (err u505))
(define-constant ERR-INSUFFICIENT-COVERAGE (err u506))
(define-constant ERR-CLAIM-ALREADY-PROCESSED (err u507))
(define-constant ERR-INVALID-PREMIUM (err u508))

;; Data Variables
(define-data-var insurance-active bool true)
(define-data-var policy-counter uint u1)
(define-data-var claim-counter uint u1)
(define-data-var total-coverage uint u0)
(define-data-var total-premiums-paid uint u0)

;; Data Maps
(define-map insurance-policies
  { policy-id: uint }
  {
    policy-holder: principal,
    policy-type: (string-ascii 50),
    coverage-amount: uint,
    premium-amount: uint,
    premium-frequency: uint, ;; blocks between payments
    start-date: uint,
    end-date: uint,
    active: bool,
    last-premium-paid: uint,
    next-premium-due: uint,
    claims-count: uint,
    total-claims-paid: uint,
    risk-assessment: uint,
    provider: (string-ascii 100)
  }
)

(define-map insurance-claims
  { claim-id: uint }
  {
    policy-id: uint,
    claimant: principal,
    claim-type: (string-ascii 50),
    incident-description: (string-ascii 1000),
    claim-amount: uint,
    incident-date: uint,
    filed-date: uint,
    status: (string-ascii 20),
    approved-amount: (optional uint),
    processed-by: (optional principal),
    processed-date: (optional uint),
    evidence-hash: (optional (buff 32)),
    settlement-address: (optional principal)
  }
)

(define-map coverage-types
  { coverage-type: (string-ascii 50) }
  {
    active: bool,
    base-premium-rate: uint,
    max-coverage: uint,
    risk-multiplier: uint,
    description: (string-ascii 200)
  }
)

(define-map authorized-adjusters
  { adjuster: principal }
  {
    active: bool,
    role: (string-ascii 30),
    max-approval-amount: uint,
    provider: (string-ascii 100),
    added-by: principal,
    added-at: uint
  }
)

(define-map asset-coverage
  { asset-holder: principal, asset-type: (string-ascii 20) }
  {
    policy-id: uint,
    coverage-amount: uint,
    coverage-active: bool,
    last-valuation: uint,
    valuation-date: uint
  }
)

(define-map premium-payments
  { policy-id: uint, payment-id: uint }
  {
    amount: uint,
    paid-by: principal,
    paid-at: uint,
    covers-period-start: uint,
    covers-period-end: uint
  }
)

;; Authorization Functions
(define-private (is-authorized-adjuster (caller principal))
  (match (map-get? authorized-adjusters { adjuster: caller })
    adjuster-data (get active adjuster-data)
    false))

(define-private (is-contract-owner (caller principal))
  (is-eq caller CONTRACT-OWNER))

(define-private (can-manage-policies (caller principal))
  (or (is-contract-owner caller) (is-authorized-adjuster caller)))

;; Policy Management Functions
(define-public (create-insurance-policy
    (policy-holder principal)
    (policy-type (string-ascii 50))
    (coverage-amount uint)
    (premium-amount uint)
    (premium-frequency uint)
    (duration uint)
    (provider (string-ascii 100)))
  (begin
    (asserts! (can-manage-policies tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (var-get insurance-active) ERR-INVALID-POLICY)
    (asserts! (> coverage-amount u0) ERR-INVALID-POLICY)
    (asserts! (> premium-amount u0) ERR-INVALID-PREMIUM)
    (asserts! (> duration u0) ERR-INVALID-POLICY)

    (let ((policy-id (var-get policy-counter))
          (start-date block-height)
          (end-date (+ block-height duration)))

      (map-set insurance-policies
        { policy-id: policy-id }
        {
          policy-holder: policy-holder,
          policy-type: policy-type,
          coverage-amount: coverage-amount,
          premium-amount: premium-amount,
          premium-frequency: premium-frequency,
          start-date: start-date,
          end-date: end-date,
          active: true,
          last-premium-paid: u0,
          next-premium-due: (+ start-date premium-frequency),
          claims-count: u0,
          total-claims-paid: u0,
          risk-assessment: u5, ;; Default medium risk
          provider: provider
        })

      (var-set policy-counter (+ policy-id u1))
      (var-set total-coverage (+ (var-get total-coverage) coverage-amount))
      (ok policy-id))))

(define-public (pay-premium (policy-id uint))
  (begin
    (asserts! (var-get insurance-active) ERR-INVALID-POLICY)

    (let ((policy (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR-POLICY-NOT-FOUND)))
      (asserts! (get active policy) ERR-POLICY-EXPIRED)
      (asserts! (is-eq tx-sender (get policy-holder policy)) ERR-NOT-AUTHORIZED)
      (asserts! (<= block-height (get end-date policy)) ERR-POLICY-EXPIRED)

      (let ((premium-amount (get premium-amount policy)))
        (try! (stx-transfer? premium-amount tx-sender (as-contract tx-sender)))

        (map-set insurance-policies
          { policy-id: policy-id }
          (merge policy
            {
              last-premium-paid: block-height,
              next-premium-due: (+ block-height (get premium-frequency policy))
            }))

        (var-set total-premiums-paid (+ (var-get total-premiums-paid) premium-amount))
        (ok premium-amount)))))

;; Claims Management Functions
(define-public (file-insurance-claim
    (policy-id uint)
    (claim-type (string-ascii 50))
    (incident-description (string-ascii 1000))
    (claim-amount uint)
    (incident-date uint)
    (evidence-hash (optional (buff 32))))
  (begin
    (asserts! (var-get insurance-active) ERR-INVALID-CLAIM)

    (let ((policy (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR-POLICY-NOT-FOUND)))
      (asserts! (get active policy) ERR-POLICY-EXPIRED)
      (asserts! (is-eq tx-sender (get policy-holder policy)) ERR-NOT-AUTHORIZED)
      (asserts! (<= claim-amount (get coverage-amount policy)) ERR-INSUFFICIENT-COVERAGE)
      (asserts! (and (>= incident-date (get start-date policy)) (<= incident-date (get end-date policy))) ERR-INVALID-CLAIM)

      (let ((claim-id (var-get claim-counter)))
        (map-set insurance-claims
          { claim-id: claim-id }
          {
            policy-id: policy-id,
            claimant: tx-sender,
            claim-type: claim-type,
            incident-description: incident-description,
            claim-amount: claim-amount,
            incident-date: incident-date,
            filed-date: block-height,
            status: "pending",
            approved-amount: none,
            processed-by: none,
            processed-date: none,
            evidence-hash: evidence-hash,
            settlement-address: none
          })

        (var-set claim-counter (+ claim-id u1))
        (ok claim-id)))))

(define-public (process-claim (claim-id uint) (approved-amount uint) (settlement-address principal))
  (begin
    (asserts! (is-authorized-adjuster tx-sender) ERR-NOT-AUTHORIZED)

    (let ((claim (unwrap! (map-get? insurance-claims { claim-id: claim-id }) ERR-CLAIM-NOT-FOUND))
          (adjuster-data (unwrap! (map-get? authorized-adjusters { adjuster: tx-sender }) ERR-NOT-AUTHORIZED)))

      (asserts! (is-eq (get status claim) "pending") ERR-CLAIM-ALREADY-PROCESSED)
      (asserts! (<= approved-amount (get max-approval-amount adjuster-data)) ERR-NOT-AUTHORIZED)
      (asserts! (<= approved-amount (get claim-amount claim)) ERR-INVALID-CLAIM)

      (let ((policy (unwrap! (map-get? insurance-policies { policy-id: (get policy-id claim) }) ERR-POLICY-NOT-FOUND)))
        (if (> approved-amount u0)
          (begin
            ;; Approve and pay claim
            (try! (as-contract (stx-transfer? approved-amount tx-sender settlement-address)))

            (map-set insurance-claims
              { claim-id: claim-id }
              (merge claim
                {
                  status: "approved",
                  approved-amount: (some approved-amount),
                  processed-by: (some tx-sender),
                  processed-date: (some block-height),
                  settlement-address: (some settlement-address)
                }))

            (map-set insurance-policies
              { policy-id: (get policy-id claim) }
              (merge policy
                {
                  claims-count: (+ (get claims-count policy) u1),
                  total-claims-paid: (+ (get total-claims-paid policy) approved-amount)
                })))
          ;; Deny claim
          (map-set insurance-claims
            { claim-id: claim-id }
            (merge claim
              {
                status: "denied",
                processed-by: (some tx-sender),
                processed-date: (some block-height)
              })))

        (ok approved-amount)))))

;; Coverage Management Functions
(define-public (add-asset-coverage
    (asset-holder principal)
    (asset-type (string-ascii 20))
    (policy-id uint)
    (coverage-amount uint))
  (begin
    (asserts! (can-manage-policies tx-sender) ERR-NOT-AUTHORIZED)

    (let ((policy (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR-POLICY-NOT-FOUND)))
      (asserts! (get active policy) ERR-POLICY-EXPIRED)
      (asserts! (<= coverage-amount (get coverage-amount policy)) ERR-INSUFFICIENT-COVERAGE)

      (map-set asset-coverage
        { asset-holder: asset-holder, asset-type: asset-type }
        {
          policy-id: policy-id,
          coverage-amount: coverage-amount,
          coverage-active: true,
          last-valuation: coverage-amount,
          valuation-date: block-height
        })
      (ok true))))

;; Adjuster Management Functions
(define-public (add-insurance-adjuster
    (adjuster principal)
    (role (string-ascii 30))
    (max-approval-amount uint)
    (provider (string-ascii 100)))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)

    (map-set authorized-adjusters
      { adjuster: adjuster }
      {
        active: true,
        role: role,
        max-approval-amount: max-approval-amount,
        provider: provider,
        added-by: tx-sender,
        added-at: block-height
      })
    (ok true)))

;; Read-only Functions
(define-read-only (get-insurance-policy (policy-id uint))
  (map-get? insurance-policies { policy-id: policy-id }))

(define-read-only (get-insurance-claim (claim-id uint))
  (map-get? insurance-claims { claim-id: claim-id }))

(define-read-only (get-asset-coverage (asset-holder principal) (asset-type (string-ascii 20)))
  (map-get? asset-coverage { asset-holder: asset-holder, asset-type: asset-type }))

(define-read-only (get-adjuster-info (adjuster principal))
  (map-get? authorized-adjusters { adjuster: adjuster }))

(define-read-only (is-policy-active (policy-id uint))
  (match (map-get? insurance-policies { policy-id: policy-id })
    policy (and
      (get active policy)
      (<= block-height (get end-date policy)))
    false))

(define-read-only (get-insurance-status)
  {
    active: (var-get insurance-active),
    policy-counter: (var-get policy-counter),
    claim-counter: (var-get claim-counter),
    total-coverage: (var-get total-coverage),
    total-premiums-paid: (var-get total-premiums-paid)
  })

;; Initialize default coverage types
(map-set coverage-types
  { coverage-type: "custody-protection" }
  {
    active: true,
    base-premium-rate: u1000, ;; 0.1% annually
    max-coverage: u100000000000, ;; 100M microSTX
    risk-multiplier: u100,
    description: "Protection against custody-related losses and theft"
  })

(map-set coverage-types
  { coverage-type: "operational-risk" }
  {
    active: true,
    base-premium-rate: u500, ;; 0.05% annually
    max-coverage: u50000000000, ;; 50M microSTX
    risk-multiplier: u150,
    description: "Coverage for operational failures and system errors"
  })

;; Initialize contract owner as adjuster
(map-set authorized-adjusters
  { adjuster: CONTRACT-OWNER }
  {
    active: true,
    role: "admin",
    max-approval-amount: u100000000000, ;; 100M microSTX
    provider: "Internal",
    added-by: CONTRACT-OWNER,
    added-at: block-height
  })
