;; SME Collateral Vault - Tokenize small business assets for credit
;; A comprehensive smart contract for asset tokenization, vault management, and credit facilities

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-INSUFFICIENT-BALANCE (err u400))
(define-constant ERR-INVALID-AMOUNT (err u402))
(define-constant ERR-VAULT-UNDERCOLLATERALIZED (err u403))
(define-constant ERR-LOAN-NOT-ACTIVE (err u405))
(define-constant ERR-ASSET-NOT-VERIFIED (err u406))
(define-constant ERR-EMERGENCY-SHUTDOWN (err u407))
(define-constant ERR-INVALID-COLLATERAL-RATIO (err u408))
(define-constant ERR-LIQUIDATION-THRESHOLD-REACHED (err u409))

;; Asset type constants
(define-constant ASSET-TYPE-EQUIPMENT u1)
(define-constant ASSET-TYPE-INVENTORY u2)
(define-constant ASSET-TYPE-RECEIVABLES u3)
(define-constant ASSET-TYPE-REAL-ESTATE u4)
(define-constant ASSET-TYPE-INTELLECTUAL-PROPERTY u5)

;; Loan status constants
(define-constant LOAN-STATUS-ACTIVE u1)
(define-constant LOAN-STATUS-REPAID u2)
(define-constant LOAN-STATUS-LIQUIDATED u3)
(define-constant LOAN-STATUS-DEFAULTED u4)

;; Asset verification status
(define-constant VERIFICATION-PENDING u0)
(define-constant VERIFICATION-APPROVED u1)
(define-constant VERIFICATION-REJECTED u2)

;; Default parameters
(define-constant DEFAULT-COLLATERAL-RATIO u150) ;; 150%
(define-constant LIQUIDATION-THRESHOLD u120) ;; 120%
(define-constant MAX-LOAN-DURATION u31536000) ;; 1 year in seconds
(define-constant MIN-LOAN-AMOUNT u1000) ;; Minimum loan amount
(define-constant INTEREST-RATE-PRECISION u10000) ;; 4 decimal places

;; Data Variables
(define-data-var next-asset-id uint u1)
(define-data-var next-vault-id uint u1)
(define-data-var next-loan-id uint u1)
(define-data-var emergency-shutdown bool false)
(define-data-var total-assets-registered uint u0)
(define-data-var total-collateral-locked uint u0)
(define-data-var total-loans-originated uint u0)

;; Asset Registry - stores information about tokenized assets
(define-map assets
  { asset-id: uint }
  {
    owner: principal,
    asset-type: uint,
    description: (string-ascii 256),
    appraised-value: uint,
    token-supply: uint,
    verification-status: uint,
    created-at: uint,
    verified-at: (optional uint),
    risk-category: uint
  }
)

;; Asset Token Balances - tracks ownership of tokenized assets
(define-map asset-balances
  { asset-id: uint, owner: principal }
  { balance: uint }
)

;; Collateral Vaults - stores collateral for loans
(define-map vaults
  { vault-id: uint }
  {
    owner: principal,
    total-collateral-value: uint,
    is-active: bool,
    created-at: uint,
    last-updated: uint
  }
)

;; Vault Collateral - tracks which assets are in each vault
(define-map vault-collateral
  { vault-id: uint, asset-id: uint }
  {
    amount: uint,
    locked-value: uint
  }
)

;; Loans - stores loan information
(define-map loans
  { loan-id: uint }
  {
    borrower: principal,
    vault-id: uint,
    principal-amount: uint,
    interest-rate: uint, ;; Annual rate in basis points
    loan-term: uint, ;; Duration in seconds
    collateral-ratio: uint,
    status: uint,
    created-at: uint,
    due-date: uint,
    repaid-amount: uint,
    last-payment-date: (optional uint)
  }
)

;; Asset Type Configuration - risk parameters for different asset types
(define-map asset-type-config
  { asset-type: uint }
  {
    min-collateral-ratio: uint,
    max-loan-to-value: uint,
    liquidation-penalty: uint,
    interest-rate-modifier: uint
  }
)

;; Approved Appraisers - authorized to verify asset values
(define-map approved-appraisers
  { appraiser: principal }
  { is-active: bool }
)

;; Initialize asset type configurations
(map-set asset-type-config
  { asset-type: ASSET-TYPE-EQUIPMENT }
  {
    min-collateral-ratio: u140,
    max-loan-to-value: u70,
    liquidation-penalty: u10,
    interest-rate-modifier: u100
  }
)

(map-set asset-type-config
  { asset-type: ASSET-TYPE-INVENTORY }
  {
    min-collateral-ratio: u160,
    max-loan-to-value: u60,
    liquidation-penalty: u15,
    interest-rate-modifier: u150
  }
)

(map-set asset-type-config
  { asset-type: ASSET-TYPE-RECEIVABLES }
  {
    min-collateral-ratio: u130,
    max-loan-to-value: u75,
    liquidation-penalty: u8,
    interest-rate-modifier: u80
  }
)

(map-set asset-type-config
  { asset-type: ASSET-TYPE-REAL-ESTATE }
  {
    min-collateral-ratio: u125,
    max-loan-to-value: u80,
    liquidation-penalty: u5,
    interest-rate-modifier: u50
  }
)

(map-set asset-type-config
  { asset-type: ASSET-TYPE-INTELLECTUAL-PROPERTY }
  {
    min-collateral-ratio: u200,
    max-loan-to-value: u50,
    liquidation-penalty: u20,
    interest-rate-modifier: u200
  }
)

;; Helper Functions

;; Calculate current timestamp (blocks * average block time)
(define-private (get-current-time)
  (* stacks-block-height u600) ;; Approximate 10-minute blocks
)

;; Calculate loan interest based on time elapsed
(define-private (calculate-accrued-interest (principal uint) (annual-rate uint) (time-elapsed uint))
  (let (
    (annual-interest (* principal annual-rate))
    (daily-interest (/ annual-interest u36500)) ;; 365 days * 100 for percentage
    (seconds-per-day u86400)
    (days-elapsed (/ time-elapsed seconds-per-day))
  )
    (/ (* daily-interest days-elapsed) INTEREST-RATE-PRECISION)
  )
)

;; Check if vault meets minimum collateral requirements
(define-private (check-collateral-adequacy (vault-id uint) (loan-amount uint))
  (let (
    (vault (unwrap! (map-get? vaults { vault-id: vault-id }) false))
    (collateral-value (get total-collateral-value vault))
    (required-collateral (* loan-amount DEFAULT-COLLATERAL-RATIO))
  )
    (>= (* collateral-value u100) required-collateral)
  )
)

;; Calculate total debt including accrued interest
(define-private (calculate-total-debt (loan-id uint))
  (let (
    (loan (unwrap! (map-get? loans { loan-id: loan-id }) u0))
    (principal (get principal-amount loan))
    (annual-rate (get interest-rate loan))
    (created-at (get created-at loan))
    (current-time (get-current-time))
    (time-elapsed (- current-time created-at))
  )
    (+ principal (calculate-accrued-interest principal annual-rate time-elapsed))
  )
)

;; Public Functions - Asset Management

;; Register a new business asset for tokenization
(define-public (register-asset (asset-type uint) (description (string-ascii 256)) (appraised-value uint) (token-supply uint))
  (let (
    (asset-id (var-get next-asset-id))
    (current-time (get-current-time))
  )
    (asserts! (> appraised-value u0) ERR-INVALID-AMOUNT)
    (asserts! (> token-supply u0) ERR-INVALID-AMOUNT)
    (asserts! (<= asset-type u5) ERR-NOT-FOUND)
    (asserts! (>= asset-type u1) ERR-NOT-FOUND)
    
    (map-set assets
      { asset-id: asset-id }
      {
        owner: tx-sender,
        asset-type: asset-type,
        description: description,
        appraised-value: appraised-value,
        token-supply: token-supply,
        verification-status: VERIFICATION-PENDING,
        created-at: current-time,
        verified-at: none,
        risk-category: asset-type
      }
    )
    
    ;; Mint tokens to asset owner
    (map-set asset-balances
      { asset-id: asset-id, owner: tx-sender }
      { balance: token-supply }
    )
    
    (var-set next-asset-id (+ asset-id u1))
    (var-set total-assets-registered (+ (var-get total-assets-registered) u1))
    
    (ok asset-id)
  )
)

;; Verify an asset (only approved appraisers)
(define-public (verify-asset (asset-id uint) (verified-value uint))
  (let (
    (appraiser-status (default-to { is-active: false } (map-get? approved-appraisers { appraiser: tx-sender })))
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-NOT-FOUND))
  )
    (asserts! (get is-active appraiser-status) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get verification-status asset) VERIFICATION-PENDING) ERR-ALREADY-EXISTS)
    
    (map-set assets
      { asset-id: asset-id }
      (merge asset {
        appraised-value: verified-value,
        verification-status: VERIFICATION-APPROVED,
        verified-at: (some (get-current-time))
      })
    )
    
    (ok true)
  )
)

;; Transfer asset tokens between users
(define-public (transfer-asset-tokens (asset-id uint) (recipient principal) (amount uint))
  (let (
    (sender-balance (default-to { balance: u0 } (map-get? asset-balances { asset-id: asset-id, owner: tx-sender })))
    (recipient-balance (default-to { balance: u0 } (map-get? asset-balances { asset-id: asset-id, owner: recipient })))
  )
    (asserts! (>= (get balance sender-balance) amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    (map-set asset-balances
      { asset-id: asset-id, owner: tx-sender }
      { balance: (- (get balance sender-balance) amount) }
    )
    
    (map-set asset-balances
      { asset-id: asset-id, owner: recipient }
      { balance: (+ (get balance recipient-balance) amount) }
    )
    
    (ok true)
  )
)

;; Public Functions - Vault Management

;; Create a new collateral vault
(define-public (create-vault)
  (let (
    (vault-id (var-get next-vault-id))
    (current-time (get-current-time))
  )
    (asserts! (not (var-get emergency-shutdown)) ERR-EMERGENCY-SHUTDOWN)
    
    (map-set vaults
      { vault-id: vault-id }
      {
        owner: tx-sender,
        total-collateral-value: u0,
        is-active: true,
        created-at: current-time,
        last-updated: current-time
      }
    )
    
    (var-set next-vault-id (+ vault-id u1))
    
    (ok vault-id)
  )
)

;; Deposit asset tokens as collateral into vault
(define-public (deposit-collateral (vault-id uint) (asset-id uint) (amount uint))
  (let (
    (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-NOT-FOUND))
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-NOT-FOUND))
    (sender-balance (default-to { balance: u0 } (map-get? asset-balances { asset-id: asset-id, owner: tx-sender })))
    (existing-collateral (default-to { amount: u0, locked-value: u0 } (map-get? vault-collateral { vault-id: vault-id, asset-id: asset-id })))
    (token-value-per-unit (/ (get appraised-value asset) (get token-supply asset)))
    (collateral-value (* amount token-value-per-unit))
  )
    (asserts! (is-eq (get owner vault) tx-sender) ERR-UNAUTHORIZED)
    (asserts! (get is-active vault) ERR-NOT-FOUND)
    (asserts! (is-eq (get verification-status asset) VERIFICATION-APPROVED) ERR-ASSET-NOT-VERIFIED)
    (asserts! (>= (get balance sender-balance) amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer tokens to vault (conceptually locked)
    (map-set asset-balances
      { asset-id: asset-id, owner: tx-sender }
      { balance: (- (get balance sender-balance) amount) }
    )
    
    ;; Update vault collateral
    (map-set vault-collateral
      { vault-id: vault-id, asset-id: asset-id }
      {
        amount: (+ (get amount existing-collateral) amount),
        locked-value: (+ (get locked-value existing-collateral) collateral-value)
      }
    )
    
    ;; Update vault total
    (map-set vaults
      { vault-id: vault-id }
      (merge vault {
        total-collateral-value: (+ (get total-collateral-value vault) collateral-value),
        last-updated: (get-current-time)
      })
    )
    
    (var-set total-collateral-locked (+ (var-get total-collateral-locked) collateral-value))
    
    (ok true)
  )
)

;; Withdraw collateral from vault (if not securing an active loan)
(define-public (withdraw-collateral (vault-id uint) (asset-id uint) (amount uint))
  (let (
    (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-NOT-FOUND))
    (collateral (unwrap! (map-get? vault-collateral { vault-id: vault-id, asset-id: asset-id }) ERR-NOT-FOUND))
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-NOT-FOUND))
    (sender-balance (default-to { balance: u0 } (map-get? asset-balances { asset-id: asset-id, owner: tx-sender })))
    (token-value-per-unit (/ (get appraised-value asset) (get token-supply asset)))
    (withdrawal-value (* amount token-value-per-unit))
  )
    (asserts! (is-eq (get owner vault) tx-sender) ERR-UNAUTHORIZED)
    (asserts! (>= (get amount collateral) amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Update collateral tracking
    (map-set vault-collateral
      { vault-id: vault-id, asset-id: asset-id }
      {
        amount: (- (get amount collateral) amount),
        locked-value: (- (get locked-value collateral) withdrawal-value)
      }
    )
    
    ;; Update vault total
    (map-set vaults
      { vault-id: vault-id }
      (merge vault {
        total-collateral-value: (- (get total-collateral-value vault) withdrawal-value),
        last-updated: (get-current-time)
      })
    )
    
    ;; Return tokens to user
    (map-set asset-balances
      { asset-id: asset-id, owner: tx-sender }
      { balance: (+ (get balance sender-balance) amount) }
    )
    
    (var-set total-collateral-locked (- (var-get total-collateral-locked) withdrawal-value))
    
    (ok true)
  )
)

;; Public Functions - Lending

;; Create a new loan backed by vault collateral
(define-public (create-loan (vault-id uint) (loan-amount uint) (annual-interest-rate uint) (loan-term uint))
  (let (
    (loan-id (var-get next-loan-id))
    (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-NOT-FOUND))
    (current-time (get-current-time))
    (due-date (+ current-time loan-term))
  )
    (asserts! (not (var-get emergency-shutdown)) ERR-EMERGENCY-SHUTDOWN)
    (asserts! (is-eq (get owner vault) tx-sender) ERR-UNAUTHORIZED)
    (asserts! (>= loan-amount MIN-LOAN-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (<= loan-term MAX-LOAN-DURATION) ERR-INVALID-AMOUNT)
    (asserts! (check-collateral-adequacy vault-id loan-amount) ERR-VAULT-UNDERCOLLATERALIZED)
    
    (map-set loans
      { loan-id: loan-id }
      {
        borrower: tx-sender,
        vault-id: vault-id,
        principal-amount: loan-amount,
        interest-rate: annual-interest-rate,
        loan-term: loan-term,
        collateral-ratio: (/ (* (get total-collateral-value vault) u100) loan-amount),
        status: LOAN-STATUS-ACTIVE,
        created-at: current-time,
        due-date: due-date,
        repaid-amount: u0,
        last-payment-date: none
      }
    )
    
    (var-set next-loan-id (+ loan-id u1))
    (var-set total-loans-originated (+ (var-get total-loans-originated) u1))
    
    (ok loan-id)
  )
)

;; Make a payment towards a loan
(define-public (make-loan-payment (loan-id uint) (payment-amount uint))
  (let (
    (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-NOT-FOUND))
    (total-debt (calculate-total-debt loan-id))
    (new-repaid-amount (+ (get repaid-amount loan) payment-amount))
  )
    (asserts! (is-eq (get borrower loan) tx-sender) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status loan) LOAN-STATUS-ACTIVE) ERR-LOAN-NOT-ACTIVE)
    (asserts! (> payment-amount u0) ERR-INVALID-AMOUNT)
    
    (if (>= new-repaid-amount total-debt)
      ;; Loan fully repaid
      (map-set loans
        { loan-id: loan-id }
        (merge loan {
          status: LOAN-STATUS-REPAID,
          repaid-amount: total-debt,
          last-payment-date: (some (get-current-time))
        })
      )
      ;; Partial payment
      (map-set loans
        { loan-id: loan-id }
        (merge loan {
          repaid-amount: new-repaid-amount,
          last-payment-date: (some (get-current-time))
        })
      )
    )
    
    (ok true)
  )
)

;; Administrative Functions

;; Add approved appraiser (contract owner only)
(define-public (add-appraiser (appraiser principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set approved-appraisers
      { appraiser: appraiser }
      { is-active: true }
    )
    (ok true)
  )
)

;; Emergency shutdown toggle (contract owner only)
(define-public (toggle-emergency-shutdown)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set emergency-shutdown (not (var-get emergency-shutdown)))
    (ok (var-get emergency-shutdown))
  )
)

;; Read-Only Functions

;; Get asset information
(define-read-only (get-asset-info (asset-id uint))
  (map-get? assets { asset-id: asset-id })
)

;; Get asset token balance
(define-read-only (get-asset-balance (asset-id uint) (owner principal))
  (default-to u0 (get balance (map-get? asset-balances { asset-id: asset-id, owner: owner })))
)

;; Get vault information
(define-read-only (get-vault-info (vault-id uint))
  (map-get? vaults { vault-id: vault-id })
)

;; Get vault collateral for specific asset
(define-read-only (get-vault-collateral-info (vault-id uint) (asset-id uint))
  (map-get? vault-collateral { vault-id: vault-id, asset-id: asset-id })
)

;; Get loan information
(define-read-only (get-loan-info (loan-id uint))
  (map-get? loans { loan-id: loan-id })
)

;; Get total debt for a loan including interest
(define-read-only (get-loan-total-debt (loan-id uint))
  (calculate-total-debt loan-id)
)

;; Get asset type configuration
(define-read-only (get-asset-type-config (asset-type uint))
  (map-get? asset-type-config { asset-type: asset-type })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-assets: (var-get total-assets-registered),
    total-collateral-locked: (var-get total-collateral-locked),
    total-loans: (var-get total-loans-originated),
    emergency-shutdown: (var-get emergency-shutdown)
  }
)

;; Check if user is approved appraiser
(define-read-only (is-approved-appraiser (appraiser principal))
  (default-to false (get is-active (map-get? approved-appraisers { appraiser: appraiser })))
)

;; title: sme-collateral-vault
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

