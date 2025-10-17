;; Loan Manager Contract
;; Manages agricultural loans with tokenized land as collateral

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-amount (err u203))
(define-constant err-insufficient-collateral (err u204))
(define-constant err-loan-not-active (err u205))
(define-constant err-payment-overdue (err u206))
(define-constant err-already-exists (err u207))
(define-constant err-invalid-parameters (err u208))
(define-constant err-ltv-too-high (err u209))
(define-constant err-collateral-locked (err u210))
(define-constant err-loan-defaulted (err u211))
(define-constant err-payment-too-early (err u212))

;; Loan status constants
(define-constant loan-status-pending u0)
(define-constant loan-status-active u1)
(define-constant loan-status-paid u2)
(define-constant loan-status-defaulted u3)
(define-constant loan-status-liquidated u4)

;; Loan type constants
(define-constant loan-type-seasonal u0)
(define-constant loan-type-equipment u1)
(define-constant loan-type-expansion u2)
(define-constant loan-type-refinance u3)
(define-constant loan-type-emergency u4)

;; Payment frequency constants
(define-constant payment-frequency-monthly u1)
(define-constant payment-frequency-quarterly u3)
(define-constant payment-frequency-semi-annual u6)
(define-constant payment-frequency-annual u12)

;; Data Variables
(define-data-var next-loan-id uint u1)
(define-data-var total-loans-originated uint u0)
(define-data-var total-loan-volume uint u0)
(define-data-var total-outstanding-principal uint u0)
(define-data-var max-ltv-ratio uint u8000) ;; 80% maximum LTV
(define-data-var min-loan-amount uint u5000) ;; Minimum $5,000
(define-data-var max-loan-amount uint u1000000) ;; Maximum $1,000,000
(define-data-var platform-origination-fee uint u100) ;; 1% origination fee
(define-data-var default-grace-period uint u4380) ;; ~30 days in blocks

;; Data Maps
;; Loan registry - stores all loan information
(define-map loans
  uint ;; loan-id
  {
    borrower: principal,
    lender: principal,
    collateral-property-id: uint,
    loan-type: uint,
    principal-amount: uint,
    interest-rate: uint, ;; Annual rate in basis points
    term-months: uint,
    payment-frequency: uint, ;; Payments per year
    monthly-payment: uint,
    remaining-principal: uint,
    remaining-payments: uint,
    last-payment-date: uint,
    next-payment-due: uint,
    status: uint,
    origination-date: uint,
    maturity-date: uint,
    ltv-ratio: uint,
    total-interest-paid: uint,
    late-payment-count: uint,
    collateral-locked: bool
  }
)

;; Payment history
(define-map payment-history
  { loan-id: uint, payment-id: uint }
  {
    payment-amount: uint,
    principal-portion: uint,
    interest-portion: uint,
    payment-date: uint,
    late-fee: uint,
    remaining-balance: uint
  }
)

;; Borrower profiles
(define-map borrower-profiles
  principal
  {
    name: (string-ascii 100),
    farm-name: (string-ascii 100),
    farming-experience: uint, ;; years
    crop-types: (string-ascii 100),
    annual-revenue: uint,
    registration-date: uint,
    total-loans: uint,
    current-debt: uint,
    payment-history-score: uint, ;; 0-1000 scale
    is-verified: bool
  }
)

;; Lender profiles
(define-map lender-profiles
  principal
  {
    name: (string-ascii 100),
    lender-type: (string-ascii 50),
    registration-date: uint,
    total-loans-funded: uint,
    total-capital-deployed: uint,
    default-rate: uint, ;; basis points
    is-accredited: bool,
    risk-tolerance: uint ;; 1-10 scale
  }
)

;; Loan applications
(define-map loan-applications
  uint ;; application-id
  {
    applicant: principal,
    property-id: uint,
    requested-amount: uint,
    loan-purpose: (string-ascii 200),
    business-plan: (string-ascii 300),
    application-date: uint,
    status: uint, ;; 0=pending, 1=approved, 2=rejected
    reviewer: (optional principal),
    review-date: uint,
    review-notes: (string-ascii 200)
  }
)

(define-data-var next-application-id uint u1)

;; Collateral valuations for loan purposes
(define-map loan-collateral-valuations
  uint ;; loan-id
  {
    property-id: uint,
    valuation-at-origination: uint,
    current-valuation: uint,
    last-valuation-update: uint,
    valuation-method: (string-ascii 50),
    appraiser: principal
  }
)

;; Risk assessment data
(define-map loan-risk-assessments
  uint ;; loan-id
  {
    credit-score: uint,
    debt-to-income-ratio: uint,
    cash-flow-coverage: uint,
    collateral-coverage: uint,
    risk-rating: uint, ;; 1-10 scale (1=lowest risk)
    assessment-date: uint,
    assessor: principal
  }
)

;; Default tracking
(define-map defaults
  uint ;; loan-id
  {
    default-date: uint,
    amount-in-default: uint,
    recovery-attempts: uint,
    liquidation-initiated: bool,
    liquidation-date: uint,
    recovery-amount: uint,
    loss-amount: uint
  }
)

;; Private Functions

;; Calculate monthly payment using amortization formula
(define-private (calculate-monthly-payment (principal uint) (annual-rate uint) (term-months uint))
  (if (is-eq annual-rate u0)
    (/ principal term-months) ;; If no interest, just divide principal
    (let (
      (monthly-rate (/ annual-rate (* u12 u10000))) ;; Convert to monthly decimal
      (payment-multiplier (/ (* monthly-rate (pow (+ u1 monthly-rate) term-months))
                             (- (pow (+ u1 monthly-rate) term-months) u1)))
    )
      (* principal payment-multiplier)
    )
  )
)

;; Calculate loan-to-value ratio
(define-private (calculate-ltv (loan-amount uint) (collateral-value uint))
  (if (is-eq collateral-value u0)
    u10000 ;; 100% if no collateral value
    (/ (* loan-amount u10000) collateral-value)
  )
)

;; Check if loan payment is overdue
(define-private (is-payment-overdue (loan-id uint))
  (let (
    (loan-data (unwrap! (map-get? loans loan-id) false))
    (next-payment-due (get next-payment-due loan-data))
    (grace-period (var-get default-grace-period))
  )
    (> burn-block-height (+ next-payment-due grace-period))
  )
)

;; Calculate next payment due date
(define-private (calculate-next-payment-due (current-due uint) (frequency uint))
  (let (
    (blocks-between-payments (/ (* u4380 u12) frequency)) ;; Approximate blocks per payment period
  )
    (+ current-due blocks-between-payments)
  )
)

;; Update borrower payment history score
(define-private (update-payment-history-score (borrower principal) (was-late bool))
  (let (
    (profile (unwrap! (map-get? borrower-profiles borrower) false))
    (current-score (get payment-history-score profile))
    (score-adjustment (if was-late u50 u10)) ;; -50 for late, +10 for on-time
  )
    (map-set borrower-profiles borrower
      (merge profile {
        payment-history-score: (if was-late
                                 (if (> current-score score-adjustment) 
                                     (- current-score score-adjustment) 
                                     u0)
                                 (if (< (+ current-score score-adjustment) u1000)
                                     (+ current-score score-adjustment)
                                     u1000))
      })
    )
  )
)

;; Public Functions

;; Register as borrower
(define-public (register-borrower
  (name (string-ascii 100))
  (farm-name (string-ascii 100))
  (farming-experience uint)
  (crop-types (string-ascii 100))
  (annual-revenue uint)
)
  (let (
    (caller tx-sender)
  )
    (asserts! (is-none (map-get? borrower-profiles caller)) err-already-exists)
    (map-set borrower-profiles caller {
      name: name,
      farm-name: farm-name,
      farming-experience: farming-experience,
      crop-types: crop-types,
      annual-revenue: annual-revenue,
      registration-date: burn-block-height,
      total-loans: u0,
      current-debt: u0,
      payment-history-score: u500, ;; Start with neutral score
      is-verified: false
    })
    (ok true)
  )
)

;; Register as lender
(define-public (register-lender
  (name (string-ascii 100))
  (lender-type (string-ascii 50))
  (risk-tolerance uint)
)
  (let (
    (caller tx-sender)
  )
    (asserts! (is-none (map-get? lender-profiles caller)) err-already-exists)
    (asserts! (and (>= risk-tolerance u1) (<= risk-tolerance u10)) err-invalid-parameters)
    (map-set lender-profiles caller {
      name: name,
      lender-type: lender-type,
      registration-date: burn-block-height,
      total-loans-funded: u0,
      total-capital-deployed: u0,
      default-rate: u0,
      is-accredited: false,
      risk-tolerance: risk-tolerance
    })
    (ok true)
  )
)

;; Apply for loan
(define-public (apply-for-loan
  (property-id uint)
  (requested-amount uint)
  (loan-purpose (string-ascii 200))
  (business-plan (string-ascii 300))
)
  (let (
    (caller tx-sender)
    (application-id (var-get next-application-id))
  )
    ;; Validate inputs
    (asserts! (>= requested-amount (var-get min-loan-amount)) err-invalid-amount)
    (asserts! (<= requested-amount (var-get max-loan-amount)) err-invalid-amount)
    (asserts! (is-some (map-get? borrower-profiles caller)) err-unauthorized)
    
    ;; In a real implementation, we would check if the property exists via land-registry contract
    ;; For this demo, we'll assume the property exists
    
    ;; Create loan application
    (map-set loan-applications application-id {
      applicant: caller,
      property-id: property-id,
      requested-amount: requested-amount,
      loan-purpose: loan-purpose,
      business-plan: business-plan,
      application-date: burn-block-height,
      status: u0, ;; Pending
      reviewer: none,
      review-date: u0,
      review-notes: ""
    })
    
    (var-set next-application-id (+ application-id u1))
    (ok application-id)
  )
)

;; Originate loan (called by lender after approval)
(define-public (originate-loan
  (application-id uint)
  (interest-rate uint)
  (term-months uint)
  (payment-frequency uint)
  (collateral-valuation uint)
)
  (let (
    (caller tx-sender)
    (loan-id (var-get next-loan-id))
    (application (unwrap! (map-get? loan-applications application-id) err-not-found))
    (borrower (get applicant application))
    (property-id (get property-id application))
    (principal-amount (get requested-amount application))
    (ltv (calculate-ltv principal-amount collateral-valuation))
    (monthly-payment (calculate-monthly-payment principal-amount interest-rate term-months))
  )
    ;; Validate loan parameters
    (asserts! (is-some (map-get? lender-profiles caller)) err-unauthorized)
    (asserts! (is-eq (get status application) u0) err-invalid-parameters) ;; Must be pending
    (asserts! (<= ltv (var-get max-ltv-ratio)) err-ltv-too-high)
    (asserts! (> term-months u0) err-invalid-parameters)
    (asserts! (and (>= payment-frequency u1) (<= payment-frequency u12)) err-invalid-parameters)
    
    ;; Create loan record
    (map-set loans loan-id {
      borrower: borrower,
      lender: caller,
      collateral-property-id: property-id,
      loan-type: loan-type-seasonal, ;; Default type
      principal-amount: principal-amount,
      interest-rate: interest-rate,
      term-months: term-months,
      payment-frequency: payment-frequency,
      monthly-payment: monthly-payment,
      remaining-principal: principal-amount,
      remaining-payments: (* term-months (/ u12 payment-frequency)),
      last-payment-date: u0,
      next-payment-due: (+ burn-block-height u4380), ;; First payment due in ~30 days
      status: loan-status-active,
      origination-date: burn-block-height,
      maturity-date: (+ burn-block-height (* term-months u4380)),
      ltv-ratio: ltv,
      total-interest-paid: u0,
      late-payment-count: u0,
      collateral-locked: true
    })
    
    ;; Record collateral valuation
    (map-set loan-collateral-valuations loan-id {
      property-id: property-id,
      valuation-at-origination: collateral-valuation,
      current-valuation: collateral-valuation,
      last-valuation-update: burn-block-height,
      valuation-method: "Professional Appraisal",
      appraiser: caller
    })
    
    ;; Update application status
    (map-set loan-applications application-id
      (merge application {
        status: u1, ;; Approved
        reviewer: (some caller),
        review-date: burn-block-height
      })
    )
    
    ;; Update borrower profile
    (let (
      (borrower-profile (unwrap! (map-get? borrower-profiles borrower) err-not-found))
    )
      (map-set borrower-profiles borrower
        (merge borrower-profile {
          total-loans: (+ (get total-loans borrower-profile) u1),
          current-debt: (+ (get current-debt borrower-profile) principal-amount)
        })
      )
    )
    
    ;; Update lender profile
    (let (
      (lender-profile (unwrap! (map-get? lender-profiles caller) err-not-found))
    )
      (map-set lender-profiles caller
        (merge lender-profile {
          total-loans-funded: (+ (get total-loans-funded lender-profile) u1),
          total-capital-deployed: (+ (get total-capital-deployed lender-profile) principal-amount)
        })
      )
    )
    
    ;; Update global statistics
    (var-set next-loan-id (+ loan-id u1))
    (var-set total-loans-originated (+ (var-get total-loans-originated) u1))
    (var-set total-loan-volume (+ (var-get total-loan-volume) principal-amount))
    (var-set total-outstanding-principal (+ (var-get total-outstanding-principal) principal-amount))
    
    (ok loan-id)
  )
)

;; Make loan payment
(define-public (make-payment (loan-id uint) (payment-amount uint))
  (let (
    (caller tx-sender)
    (loan-data (unwrap! (map-get? loans loan-id) err-not-found))
    (borrower (get borrower loan-data))
    (remaining-principal (get remaining-principal loan-data))
    (interest-rate (get interest-rate loan-data))
    (payment-id (+ (get last-payment-date loan-data) u1))
    (is-late (> burn-block-height (get next-payment-due loan-data)))
    (late-fee (if is-late u100 u0)) ;; $100 late fee
  )
    ;; Validate payment
    (asserts! (is-eq caller borrower) err-unauthorized)
    (asserts! (is-eq (get status loan-data) loan-status-active) err-loan-not-active)
    (asserts! (> payment-amount u0) err-invalid-amount)
    
    ;; Calculate interest and principal portions
    (let (
      (monthly-interest-rate (/ interest-rate (* u12 u10000)))
      (interest-portion (/ (* remaining-principal monthly-interest-rate) u1))
      (principal-portion (if (> payment-amount interest-portion)
                           (- payment-amount interest-portion)
                           u0))
      (new-remaining-principal (if (> remaining-principal principal-portion)
                                 (- remaining-principal principal-portion)
                                 u0))
      (remaining-payments (get remaining-payments loan-data))
      (new-remaining-payments (if (> remaining-payments u1) (- remaining-payments u1) u0))
    )
      ;; Record payment
      (map-set payment-history
        { loan-id: loan-id, payment-id: payment-id }
        {
          payment-amount: payment-amount,
          principal-portion: principal-portion,
          interest-portion: interest-portion,
          payment-date: burn-block-height,
          late-fee: late-fee,
          remaining-balance: new-remaining-principal
        }
      )
      
      ;; Update loan record
      (map-set loans loan-id
        (merge loan-data {
          remaining-principal: new-remaining-principal,
          remaining-payments: new-remaining-payments,
          last-payment-date: burn-block-height,
          next-payment-due: (calculate-next-payment-due 
                              (get next-payment-due loan-data) 
                              (get payment-frequency loan-data)),
          status: (if (is-eq new-remaining-principal u0) loan-status-paid loan-status-active),
          total-interest-paid: (+ (get total-interest-paid loan-data) interest-portion),
          late-payment-count: (if is-late 
                                (+ (get late-payment-count loan-data) u1)
                                (get late-payment-count loan-data)),
          collateral-locked: (not (is-eq new-remaining-principal u0))
        })
      )
      
      ;; Update borrower debt
      (let (
        (borrower-profile (unwrap! (map-get? borrower-profiles borrower) err-not-found))
      )
        (map-set borrower-profiles borrower
          (merge borrower-profile {
            current-debt: (if (> (get current-debt borrower-profile) principal-portion)
                            (- (get current-debt borrower-profile) principal-portion)
                            u0)
          })
        )
      )
      
      ;; Update payment history score
      (update-payment-history-score borrower is-late)
      
      ;; Update outstanding principal
      (var-set total-outstanding-principal 
        (if (> (var-get total-outstanding-principal) principal-portion)
          (- (var-get total-outstanding-principal) principal-portion)
          u0))
      
      (ok {
        principal-paid: principal-portion,
        interest-paid: interest-portion,
        remaining-balance: new-remaining-principal,
        late-fee: late-fee
      })
    )
  )
)

;; Default on loan (called by system or lender)
(define-public (default-loan (loan-id uint))
  (let (
    (caller tx-sender)
    (loan-data (unwrap! (map-get? loans loan-id) err-not-found))
    (lender (get lender loan-data))
  )
    ;; Only lender or contract owner can declare default
    (asserts! (or (is-eq caller lender) (is-eq caller contract-owner)) err-unauthorized)
    (asserts! (is-payment-overdue loan-id) err-payment-overdue)
    
    ;; Mark loan as defaulted
    (map-set loans loan-id
      (merge loan-data {
        status: loan-status-defaulted
      })
    )
    
    ;; Record default information
    (map-set defaults loan-id {
      default-date: burn-block-height,
      amount-in-default: (get remaining-principal loan-data),
      recovery-attempts: u0,
      liquidation-initiated: false,
      liquidation-date: u0,
      recovery-amount: u0,
      loss-amount: (get remaining-principal loan-data)
    })
    
    (ok true)
  )
)

;; Read-only functions

;; Get loan details
(define-read-only (get-loan-details (loan-id uint))
  (map-get? loans loan-id)
)

;; Get borrower profile
(define-read-only (get-borrower-profile (borrower principal))
  (map-get? borrower-profiles borrower)
)

;; Get lender profile
(define-read-only (get-lender-profile (lender principal))
  (map-get? lender-profiles lender)
)

;; Get loan application
(define-read-only (get-loan-application (application-id uint))
  (map-get? loan-applications application-id)
)

;; Get payment history
(define-read-only (get-payment-history (loan-id uint) (payment-id uint))
  (map-get? payment-history { loan-id: loan-id, payment-id: payment-id })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-loans: (var-get total-loans-originated),
    total-volume: (var-get total-loan-volume),
    outstanding-principal: (var-get total-outstanding-principal),
    next-loan-id: (var-get next-loan-id),
    max-ltv: (var-get max-ltv-ratio),
    min-loan-amount: (var-get min-loan-amount),
    max-loan-amount: (var-get max-loan-amount)
  }
)

;; Check if loan is eligible for new credit
(define-read-only (check-loan-eligibility (borrower principal) (requested-amount uint))
  (let (
    (profile (map-get? borrower-profiles borrower))
  )
    (match profile
      borrower-info
        (and 
          (get is-verified borrower-info)
          (>= (get payment-history-score borrower-info) u400) ;; Minimum score
          (< (get current-debt borrower-info) (* (get annual-revenue borrower-info) u3)) ;; Debt < 3x revenue
          (>= requested-amount (var-get min-loan-amount))
          (<= requested-amount (var-get max-loan-amount))
        )
      false
    )
  )
)

;; Get collateral valuation for loan
(define-read-only (get-collateral-valuation (loan-id uint))
  (map-get? loan-collateral-valuations loan-id)
)
