;; Land Registry Contract
;; Manages land tokenization, ownership tracking, and property valuation for agricultural collateral

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-parameters (err u105))
(define-constant err-property-locked (err u106))
(define-constant err-insufficient-value (err u107))
(define-constant err-verification-failed (err u108))
(define-constant err-property-disputed (err u109))
(define-constant err-invalid-coordinates (err u110))

;; Property status constants
(define-constant property-status-pending u0)
(define-constant property-status-verified u1)
(define-constant property-status-locked u2)
(define-constant property-status-disputed u3)
(define-constant property-status-liquidated u4)

;; Property type constants
(define-constant property-type-cropland u0)
(define-constant property-type-pasture u1)
(define-constant property-type-orchard u2)
(define-constant property-type-mixed u3)
(define-constant property-type-development u4)

;; Data Variables
(define-data-var next-property-id uint u1)
(define-data-var total-registered-properties uint u0)
(define-data-var total-land-value uint u0)
(define-data-var platform-fee-rate uint u50) ;; 0.5% in basis points
(define-data-var min-property-value uint u10000) ;; Minimum $10,000 equivalent
(define-data-var valuation-validity-period uint u26280) ;; ~6 months in blocks

;; Data Maps
;; Property registry - stores all land parcel information
(define-map properties
  uint ;; property-id
  {
    owner: principal,
    property-name: (string-ascii 100),
    description: (string-ascii 200),
    property-type: uint,
    total-acres: uint,
    latitude: uint, ;; Scaled coordinates (multiply by 1000000)
    longitude: uint,
    address: (string-ascii 200),
    legal-description: (string-ascii 300),
    current-valuation: uint,
    last-valuation-date: uint,
    status: uint,
    registration-date: uint,
    verification-date: uint,
    lock-expiry: uint, ;; Block height when lock expires
    locked-by: (optional principal), ;; Who locked the property
    annual-taxes: uint,
    zoning-classification: (string-ascii 50)
  }
)

;; Property ownership history
(define-map ownership-history
  { property-id: uint, transfer-id: uint }
  {
    previous-owner: principal,
    new-owner: principal,
    transfer-date: uint,
    transfer-price: uint,
    transfer-reason: (string-ascii 100)
  }
)

;; Owner's property portfolio
(define-map owner-properties
  principal
  (list 100 uint) ;; list of property-ids
)

;; Property valuations history
(define-map valuation-history
  { property-id: uint, valuation-id: uint }
  {
    appraiser: principal,
    valuation-amount: uint,
    valuation-date: uint,
    valuation-method: (string-ascii 50),
    comparable-sales: uint,
    market-conditions: (string-ascii 100),
    notes: (string-ascii 200)
  }
)

;; Verification records
(define-map property-verifications
  uint ;; property-id
  {
    verifier: principal,
    verification-date: uint,
    documents-verified: bool,
    boundaries-surveyed: bool,
    title-clear: bool,
    taxes-current: bool,
    environmental-clear: bool,
    verification-notes: (string-ascii 200)
  }
)

;; User profiles for property owners
(define-map user-profiles
  principal
  {
    name: (string-ascii 100),
    contact-info: (string-ascii 100),
    registration-date: uint,
    total-properties: uint,
    total-land-value: uint,
    is-verified: bool,
    credit-score: uint,
    default-history: uint
  }
)

;; Property liens and encumbrances
(define-map property-liens
  { property-id: uint, lien-id: uint }
  {
    lien-holder: principal,
    lien-amount: uint,
    lien-type: (string-ascii 50),
    filing-date: uint,
    priority: uint,
    is-active: bool
  }
)

;; Market data for property pricing
(define-map market-data
  (string-ascii 50) ;; region/county identifier
  {
    average-price-per-acre: uint,
    total-sales-volume: uint,
    last-updated: uint,
    active-listings: uint,
    days-on-market-avg: uint
  }
)

;; Private Functions

;; Add property to owner's portfolio
(define-private (add-property-to-owner (owner principal) (property-id uint))
  (let (
    (current-properties (default-to (list) (map-get? owner-properties owner)))
  )
    (map-set owner-properties owner 
      (unwrap! (as-max-len? (append current-properties property-id) u100) false)
    )
  )
)

;; Calculate property tax burden
(define-private (calculate-annual-taxes (valuation uint) (tax-rate uint))
  (/ (* valuation tax-rate) u10000)
)

;; Validate geographic coordinates
(define-private (validate-coordinates (latitude uint) (longitude uint))
  (and 
    (and (>= latitude u25000000) (<= latitude u49000000))  ;; US latitude range
    (and (>= longitude u67000000) (<= longitude u125000000)) ;; US longitude range (positive for west)
  )
)

;; Check if property valuation is current
(define-private (is-valuation-current (property-id uint))
  (let (
    (property-data (unwrap! (map-get? properties property-id) false))
    (last-valuation-date (get last-valuation-date property-data))
    (validity-period (var-get valuation-validity-period))
  )
    (> (+ last-valuation-date validity-period) burn-block-height)
  )
)

;; Calculate loan-to-value ratio
(define-private (calculate-ltv (loan-amount uint) (property-value uint))
  (if (is-eq property-value u0)
    u10000 ;; 100% if no value
    (/ (* loan-amount u10000) property-value)
  )
)

;; Public Functions

;; Register new user profile
(define-public (register-user (name (string-ascii 100)) (contact-info (string-ascii 100)))
  (let (
    (caller tx-sender)
  )
    (asserts! (is-none (map-get? user-profiles caller)) err-already-exists)
    (map-set user-profiles caller {
      name: name,
      contact-info: contact-info,
      registration-date: burn-block-height,
      total-properties: u0,
      total-land-value: u0,
      is-verified: false,
      credit-score: u650, ;; Default credit score
      default-history: u0
    })
    (ok true)
  )
)

;; Register new property
(define-public (register-property
  (property-name (string-ascii 100))
  (description (string-ascii 200))
  (property-type uint)
  (total-acres uint)
  (latitude uint)
  (longitude uint)
  (address (string-ascii 200))
  (legal-description (string-ascii 300))
  (initial-valuation uint)
  (annual-taxes uint)
  (zoning-classification (string-ascii 50))
)
  (let (
    (caller tx-sender)
    (property-id (var-get next-property-id))
  )
    ;; Validate inputs
    (asserts! (> total-acres u0) err-invalid-parameters)
    (asserts! (>= initial-valuation (var-get min-property-value)) err-insufficient-value)
    (asserts! (validate-coordinates latitude longitude) err-invalid-coordinates)
    (asserts! (<= property-type property-type-development) err-invalid-parameters)
    
    ;; Check user is registered
    (asserts! (is-some (map-get? user-profiles caller)) err-unauthorized)
    
    ;; Create property record
    (map-set properties property-id {
      owner: caller,
      property-name: property-name,
      description: description,
      property-type: property-type,
      total-acres: total-acres,
      latitude: latitude,
      longitude: longitude,
      address: address,
      legal-description: legal-description,
      current-valuation: initial-valuation,
      last-valuation-date: burn-block-height,
      status: property-status-pending,
      registration-date: burn-block-height,
      verification-date: u0,
      lock-expiry: u0,
      locked-by: none,
      annual-taxes: annual-taxes,
      zoning-classification: zoning-classification
    })
    
    ;; Add to owner's portfolio
    (add-property-to-owner caller property-id)
    
    ;; Update user profile
    (let (
      (user-profile (unwrap! (map-get? user-profiles caller) err-not-found))
    )
      (map-set user-profiles caller
        (merge user-profile {
          total-properties: (+ (get total-properties user-profile) u1),
          total-land-value: (+ (get total-land-value user-profile) initial-valuation)
        })
      )
    )
    
    ;; Update global counters
    (var-set next-property-id (+ property-id u1))
    (var-set total-registered-properties (+ (var-get total-registered-properties) u1))
    (var-set total-land-value (+ (var-get total-land-value) initial-valuation))
    
    (ok property-id)
  )
)

;; Verify property (called by authorized verifier)
(define-public (verify-property 
  (property-id uint)
  (documents-verified bool)
  (boundaries-surveyed bool)
  (title-clear bool)
  (taxes-current bool)
  (environmental-clear bool)
  (verification-notes (string-ascii 200))
)
  (let (
    (caller tx-sender)
    (property-data (unwrap! (map-get? properties property-id) err-not-found))
  )
    ;; Only contract owner or designated verifiers can verify
    ;; For this demo, we'll allow the contract owner to verify
    (asserts! (is-eq caller contract-owner) err-unauthorized)
    
    ;; Create verification record
    (map-set property-verifications property-id {
      verifier: caller,
      verification-date: burn-block-height,
      documents-verified: documents-verified,
      boundaries-surveyed: boundaries-surveyed,
      title-clear: title-clear,
      taxes-current: taxes-current,
      environmental-clear: environmental-clear,
      verification-notes: verification-notes
    })
    
    ;; Update property status if all verifications pass
    (let (
      (all-verified (and documents-verified 
                        boundaries-surveyed 
                        title-clear 
                        taxes-current 
                        environmental-clear))
    )
      (map-set properties property-id
        (merge property-data {
          status: (if all-verified property-status-verified property-status-pending),
          verification-date: (if all-verified burn-block-height u0)
        })
      )
    )
    
    (ok true)
  )
)

;; Update property valuation
(define-public (update-valuation 
  (property-id uint)
  (new-valuation uint)
  (valuation-method (string-ascii 50))
  (comparable-sales uint)
  (market-conditions (string-ascii 100))
  (notes (string-ascii 200))
)
  (let (
    (caller tx-sender)
    (property-data (unwrap! (map-get? properties property-id) err-not-found))
    (owner (get owner property-data))
    (current-valuation (get current-valuation property-data))
    (valuation-id (+ (get last-valuation-date property-data) u1))
  )
    ;; Only property owner or authorized appraiser can update valuation
    (asserts! (or (is-eq caller owner) (is-eq caller contract-owner)) err-unauthorized)
    (asserts! (> new-valuation u0) err-invalid-amount)
    
    ;; Create valuation history record
    (map-set valuation-history
      { property-id: property-id, valuation-id: valuation-id }
      {
        appraiser: caller,
        valuation-amount: new-valuation,
        valuation-date: burn-block-height,
        valuation-method: valuation-method,
        comparable-sales: comparable-sales,
        market-conditions: market-conditions,
        notes: notes
      }
    )
    
    ;; Update property valuation
    (map-set properties property-id
      (merge property-data {
        current-valuation: new-valuation,
        last-valuation-date: burn-block-height
      })
    )
    
    ;; Update user's total land value
    (let (
      (user-profile (unwrap! (map-get? user-profiles owner) err-not-found))
      (value-difference (if (> new-valuation current-valuation)
                          (- new-valuation current-valuation)
                          u0))
    )
      (if (> new-valuation current-valuation)
        (map-set user-profiles owner
          (merge user-profile {
            total-land-value: (+ (get total-land-value user-profile) value-difference)
          })
        )
        (map-set user-profiles owner
          (merge user-profile {
            total-land-value: (if (> (get total-land-value user-profile) (- current-valuation new-valuation))
                                (- (get total-land-value user-profile) (- current-valuation new-valuation))
                                u0)
          })
        )
      )
    )
    
    ;; Update global land value
    (if (> new-valuation current-valuation)
      (var-set total-land-value (+ (var-get total-land-value) (- new-valuation current-valuation)))
      (var-set total-land-value (if (> (var-get total-land-value) (- current-valuation new-valuation))
                                  (- (var-get total-land-value) (- current-valuation new-valuation))
                                  u0))
    )
    
    (ok new-valuation)
  )
)

;; Lock property for collateral use
(define-public (lock-property (property-id uint) (lock-duration uint) (locker principal))
  (let (
    (caller tx-sender)
    (property-data (unwrap! (map-get? properties property-id) err-not-found))
    (owner (get owner property-data))
    (current-status (get status property-data))
  )
    ;; Only property owner can lock property or authorized loan contract
    (asserts! (is-eq caller owner) err-unauthorized)
    (asserts! (is-eq current-status property-status-verified) err-unauthorized)
    (asserts! (> lock-duration u0) err-invalid-parameters)
    
    ;; Set property as locked
    (map-set properties property-id
      (merge property-data {
        status: property-status-locked,
        lock-expiry: (+ burn-block-height lock-duration),
        locked-by: (some locker)
      })
    )
    
    (ok true)
  )
)

;; Unlock property (release collateral)
(define-public (unlock-property (property-id uint))
  (let (
    (caller tx-sender)
    (property-data (unwrap! (map-get? properties property-id) err-not-found))
    (owner (get owner property-data))
    (locked-by (get locked-by property-data))
    (lock-expiry (get lock-expiry property-data))
  )
    ;; Only owner, locker, or after expiry can unlock
    (asserts! (or 
                (is-eq caller owner)
                (is-eq (some caller) locked-by)
                (> burn-block-height lock-expiry)
              ) err-unauthorized)
    
    ;; Release the lock
    (map-set properties property-id
      (merge property-data {
        status: property-status-verified,
        lock-expiry: u0,
        locked-by: none
      })
    )
    
    (ok true)
  )
)

;; Transfer property ownership
(define-public (transfer-property 
  (property-id uint)
  (new-owner principal)
  (transfer-price uint)
  (transfer-reason (string-ascii 100))
)
  (let (
    (caller tx-sender)
    (property-data (unwrap! (map-get? properties property-id) err-not-found))
    (current-owner (get owner property-data))
    (transfer-id burn-block-height)
  )
    ;; Only current owner can transfer (unless liquidation)
    (asserts! (is-eq caller current-owner) err-unauthorized)
    (asserts! (not (is-eq (get status property-data) property-status-locked)) err-property-locked)
    
    ;; Record ownership transfer
    (map-set ownership-history
      { property-id: property-id, transfer-id: transfer-id }
      {
        previous-owner: current-owner,
        new-owner: new-owner,
        transfer-date: burn-block-height,
        transfer-price: transfer-price,
        transfer-reason: transfer-reason
      }
    )
    
    ;; Update property owner
    (map-set properties property-id
      (merge property-data {
        owner: new-owner
      })
    )
    
    ;; Add to new owner's portfolio
    (add-property-to-owner new-owner property-id)
    
    (ok true)
  )
)

;; Read-only functions

;; Get property details
(define-read-only (get-property-details (property-id uint))
  (map-get? properties property-id)
)

;; Get user profile
(define-read-only (get-user-profile (user principal))
  (map-get? user-profiles user)
)

;; Get user's properties
(define-read-only (get-user-properties (owner principal))
  (map-get? owner-properties owner)
)

;; Get property verification status
(define-read-only (get-property-verification (property-id uint))
  (map-get? property-verifications property-id)
)

;; Check if property is available for collateral
(define-read-only (is-property-available-for-collateral (property-id uint))
  (let (
    (property-data (map-get? properties property-id))
  )
    (match property-data
      property-info
        (and 
          (is-eq (get status property-info) property-status-verified)
          (is-valuation-current property-id)
          (> (get current-valuation property-info) (var-get min-property-value))
        )
      false
    )
  )
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-properties: (var-get total-registered-properties),
    total-land-value: (var-get total-land-value),
    next-property-id: (var-get next-property-id),
    min-property-value: (var-get min-property-value),
    platform-fee-rate: (var-get platform-fee-rate)
  }
)

;; Get valuation history
(define-read-only (get-valuation-history (property-id uint) (valuation-id uint))
  (map-get? valuation-history { property-id: property-id, valuation-id: valuation-id })
)

;; Calculate loan-to-value for a property
(define-read-only (calculate-property-ltv (property-id uint) (loan-amount uint))
  (let (
    (property-data (map-get? properties property-id))
  )
    (match property-data
      property-info
        (some (calculate-ltv loan-amount (get current-valuation property-info)))
      none
    )
  )
)
