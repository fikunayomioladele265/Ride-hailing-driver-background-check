;; title: driver-screening-monitor
;; version: 1.0.0
;; summary: Continuous background monitoring platform for rideshare driver safety
;; description: Conducts background checks, monitors driving records, verifies insurance, detects violations, and suspends non-compliant drivers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-invalid-value (err u105))
(define-constant err-suspended (err u106))
(define-constant err-not-cleared (err u107))

;; Data Variables
(define-data-var total-drivers uint u0)
(define-data-var total-checks uint u0)
(define-data-var total-violations uint u0)
(define-data-var total-suspensions uint u0)
(define-data-var administrator principal contract-owner)

;; Data Maps

;; Driver profiles
(define-map drivers
  { driver-id: principal }
  {
    name: (string-ascii 100),
    license-number: (string-ascii 50),
    registered-at: uint,
    status: (string-ascii 20),
    last-check: uint,
    next-check-due: uint,
    platform: principal,
    approval-date: (optional uint)
  }
)

;; Background check records
(define-map background-checks
  { check-id: uint }
  {
    driver: principal,
    check-type: (string-ascii 50),
    conducted-by: principal,
    conducted-at: uint,
    result: (string-ascii 20),
    criminal-history: bool,
    driving-history-clean: bool,
    valid-until: uint,
    notes: (optional (string-ascii 200))
  }
)

;; Driving record violations
(define-map violations
  { violation-id: uint }
  {
    driver: principal,
    violation-type: (string-ascii 50),
    severity: (string-ascii 20),
    date: uint,
    jurisdiction: (string-ascii 50),
    points: uint,
    reported-by: principal,
    resolved: bool
  }
)

;; Insurance verification
(define-map insurance-records
  { insurance-id: uint }
  {
    driver: principal,
    policy-number: (string-ascii 50),
    provider: (string-ascii 100),
    verified-at: uint,
    expires-at: uint,
    coverage-amount: uint,
    verified-by: principal,
    active: bool
  }
)

;; Driver suspensions
(define-map suspensions
  { suspension-id: uint }
  {
    driver: principal,
    reason: (string-ascii 200),
    suspended-at: uint,
    suspended-by: principal,
    reinstatement-date: (optional uint),
    active: bool
  }
)

;; Authorized screening agencies
(define-map authorized-agencies
  { agency: principal }
  { authorized: bool, agency-name: (string-ascii 100) }
)

;; Authorized rideshare platforms
(define-map authorized-platforms
  { platform: principal }
  { authorized: bool, platform-name: (string-ascii 100) }
)

(define-data-var check-nonce uint u0)
(define-data-var violation-nonce uint u0)
(define-data-var insurance-nonce uint u0)
(define-data-var suspension-nonce uint u0)

;; Public Functions

;; Register driver
(define-public (register-driver (name (string-ascii 100)) (license-number (string-ascii 50)))
  (let
    (
      (driver-id tx-sender)
    )
    (asserts! (is-authorized-platform contract-caller) err-unauthorized)
    (asserts! (is-none (map-get? drivers { driver-id: driver-id })) err-already-exists)
    
    (map-set drivers
      { driver-id: driver-id }
      {
        name: name,
        license-number: license-number,
        registered-at: block-height,
        status: "pending-check",
        last-check: u0,
        next-check-due: (+ block-height u26280),
        platform: contract-caller,
        approval-date: none
      }
    )
    
    (var-set total-drivers (+ (var-get total-drivers) u1))
    (ok driver-id)
  )
)

;; Conduct background check
(define-public (conduct-background-check (driver-id principal) (check-type (string-ascii 50)) (result (string-ascii 20)) (criminal-history bool) (driving-history-clean bool) (validity-period uint) (notes (string-ascii 200)))
  (let
    (
      (driver (unwrap! (map-get? drivers { driver-id: driver-id }) err-not-found))
      (check-id (var-get check-nonce))
      (valid-until (+ block-height validity-period))
    )
    (asserts! (is-authorized-agency tx-sender) err-unauthorized)
    
    (map-set background-checks
      { check-id: check-id }
      {
        driver: driver-id,
        check-type: check-type,
        conducted-by: tx-sender,
        conducted-at: block-height,
        result: result,
        criminal-history: criminal-history,
        driving-history-clean: driving-history-clean,
        valid-until: valid-until,
        notes: (some notes)
      }
    )
    
    ;; Update driver status
    (map-set drivers
      { driver-id: driver-id }
      (merge driver {
        last-check: block-height,
        next-check-due: valid-until,
        status: (if (is-eq result "passed") "approved" "disqualified"),
        approval-date: (if (is-eq result "passed") (some block-height) none)
      })
    )
    
    (var-set check-nonce (+ check-id u1))
    (var-set total-checks (+ (var-get total-checks) u1))
    (ok check-id)
  )
)

;; Report violation
(define-public (report-violation (driver-id principal) (violation-type (string-ascii 50)) (severity (string-ascii 20)) (jurisdiction (string-ascii 50)) (points uint))
  (let
    (
      (driver (unwrap! (map-get? drivers { driver-id: driver-id }) err-not-found))
      (violation-id (var-get violation-nonce))
    )
    (asserts! (is-authorized-agency tx-sender) err-unauthorized)
    
    (map-set violations
      { violation-id: violation-id }
      {
        driver: driver-id,
        violation-type: violation-type,
        severity: severity,
        date: block-height,
        jurisdiction: jurisdiction,
        points: points,
        reported-by: tx-sender,
        resolved: false
      }
    )
    
    ;; Auto-suspend for serious violations
    (if (or (is-eq severity "critical") (> points u5))
      (begin
        (try! (suspend-driver-internal driver-id "Serious violation detected" tx-sender))
        true
      )
      true
    )
    
    (var-set violation-nonce (+ violation-id u1))
    (var-set total-violations (+ (var-get total-violations) u1))
    (ok violation-id)
  )
)

;; Verify insurance
(define-public (verify-insurance (driver-id principal) (policy-number (string-ascii 50)) (provider (string-ascii 100)) (expires-at uint) (coverage-amount uint))
  (let
    (
      (driver (unwrap! (map-get? drivers { driver-id: driver-id }) err-not-found))
      (insurance-id (var-get insurance-nonce))
    )
    (asserts! (is-authorized-agency tx-sender) err-unauthorized)
    (asserts! (> expires-at block-height) err-invalid-value)
    
    (map-set insurance-records
      { insurance-id: insurance-id }
      {
        driver: driver-id,
        policy-number: policy-number,
        provider: provider,
        verified-at: block-height,
        expires-at: expires-at,
        coverage-amount: coverage-amount,
        verified-by: tx-sender,
        active: true
      }
    )
    
    (var-set insurance-nonce (+ insurance-id u1))
    (ok insurance-id)
  )
)

;; Suspend driver
(define-public (suspend-driver (driver-id principal) (reason (string-ascii 200)))
  (let
    (
      (driver (unwrap! (map-get? drivers { driver-id: driver-id }) err-not-found))
    )
    (asserts! (is-authorized-platform tx-sender) err-unauthorized)
    (suspend-driver-internal driver-id reason tx-sender)
  )
)

;; Reinstate driver
(define-public (reinstate-driver (suspension-id uint))
  (let
    (
      (suspension (unwrap! (map-get? suspensions { suspension-id: suspension-id }) err-not-found))
      (driver (unwrap! (map-get? drivers { driver-id: (get driver suspension) }) err-not-found))
    )
    (asserts! (is-authorized-platform tx-sender) err-unauthorized)
    (asserts! (get active suspension) err-invalid-status)
    
    (map-set suspensions
      { suspension-id: suspension-id }
      (merge suspension {
        active: false,
        reinstatement-date: (some block-height)
      })
    )
    
    (map-set drivers
      { driver-id: (get driver suspension) }
      (merge driver { status: "approved" })
    )
    
    (ok true)
  )
)

;; Authorize agency
(define-public (authorize-agency (agency principal) (agency-name (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender (var-get administrator)) err-owner-only)
    (ok (map-set authorized-agencies
      { agency: agency }
      { authorized: true, agency-name: agency-name }
    ))
  )
)

;; Authorize platform
(define-public (authorize-platform (platform principal) (platform-name (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender (var-get administrator)) err-owner-only)
    (ok (map-set authorized-platforms
      { platform: platform }
      { authorized: true, platform-name: platform-name }
    ))
  )
)

;; Read-only Functions

(define-read-only (get-driver (driver-id principal))
  (map-get? drivers { driver-id: driver-id })
)

(define-read-only (get-background-check (check-id uint))
  (map-get? background-checks { check-id: check-id })
)

(define-read-only (get-violation (violation-id uint))
  (map-get? violations { violation-id: violation-id })
)

(define-read-only (get-insurance (insurance-id uint))
  (map-get? insurance-records { insurance-id: insurance-id })
)

(define-read-only (get-suspension (suspension-id uint))
  (map-get? suspensions { suspension-id: suspension-id })
)

(define-read-only (get-total-drivers)
  (ok (var-get total-drivers))
)

(define-read-only (get-total-checks)
  (ok (var-get total-checks))
)

(define-read-only (get-total-violations)
  (ok (var-get total-violations))
)

(define-read-only (is-driver-approved (driver-id principal))
  (match (map-get? drivers { driver-id: driver-id })
    driver (ok (is-eq (get status driver) "approved"))
    (ok false)
  )
)

;; Private Functions

(define-private (is-authorized-agency (agency principal))
  (default-to false (get authorized (map-get? authorized-agencies { agency: agency })))
)

(define-private (is-authorized-platform (platform principal))
  (default-to false (get authorized (map-get? authorized-platforms { platform: platform })))
)

(define-private (suspend-driver-internal (driver-id principal) (reason (string-ascii 200)) (suspended-by principal))
  (let
    (
      (driver (unwrap! (map-get? drivers { driver-id: driver-id }) err-not-found))
      (suspension-id (var-get suspension-nonce))
    )
    (map-set suspensions
      { suspension-id: suspension-id }
      {
        driver: driver-id,
        reason: reason,
        suspended-at: block-height,
        suspended-by: suspended-by,
        reinstatement-date: none,
        active: true
      }
    )
    
    (map-set drivers
      { driver-id: driver-id }
      (merge driver { status: "suspended" })
    )
    
    (var-set suspension-nonce (+ suspension-id u1))
    (var-set total-suspensions (+ (var-get total-suspensions) u1))
    (ok suspension-id)
  )
)

