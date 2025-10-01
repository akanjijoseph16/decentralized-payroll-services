;; title: global-payroll
;; version: 1.0.0
;; summary: Decentralized global payroll processing platform
;; description: Enable companies to pay remote workers globally using stablecoins with automated tax compliance and currency conversion

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-COMPANY-NOT-FOUND (err u404))
(define-constant ERR-EMPLOYEE-NOT-FOUND (err u405))
(define-constant ERR-INVALID-AMOUNT (err u400))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-PAYROLL-NOT-FOUND (err u406))
(define-constant ERR-INVALID-TAX-RATE (err u407))
(define-constant ERR-PAYMENT-ALREADY-PROCESSED (err u408))
(define-constant ERR-JURISDICTION-NOT-SUPPORTED (err u409))

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-SALARY-AMOUNT u1000000) ;; 1 STX minimum monthly salary
(define-constant MAX-TAX-RATE u5000) ;; 50% maximum tax rate (basis points)
(define-constant PLATFORM-FEE-RATE u50) ;; 0.5% platform fee
(define-constant MAX-EMPLOYEES-PER-COMPANY u10000)

;; Data variables
(define-data-var next-company-id uint u1)
(define-data-var next-employee-id uint u1)
(define-data-var next-payroll-id uint u1)
(define-data-var platform-fees-collected uint u0)
(define-data-var platform-active bool true)

;; Company registration and management
(define-map companies
  uint
  {
    name: (string-utf8 100),
    admin: principal,
    country: (string-ascii 2), ;; ISO country code
    registration-number: (string-ascii 50),
    tax-id: (string-ascii 50),
    employee-count: uint,
    total-payroll: uint,
    created-at: uint,
    active: bool
  }
)

;; Employee profiles and information
(define-map employees
  uint
  {
    company-id: uint,
    wallet-address: principal,
    full-name: (string-utf8 100),
    employee-id: (string-ascii 20),
    position: (string-utf8 50),
    department: (string-utf8 50),
    country: (string-ascii 2),
    tax-jurisdiction: (string-ascii 2),
    salary-currency: (string-ascii 3), ;; USD, EUR, etc.
    monthly-salary: uint,
    tax-rate: uint, ;; basis points
    payment-preference: (string-ascii 10), ;; "stablecoin", "fiat", "crypto"
    hire-date: uint,
    active: bool
  }
)

;; Tax jurisdiction configurations
(define-map tax-jurisdictions
  (string-ascii 2) ;; country code
  {
    country-name: (string-utf8 50),
    default-tax-rate: uint, ;; basis points
    withholding-required: bool,
    social-security-rate: uint,
    minimum-wage: uint,
    currency: (string-ascii 3),
    compliance-requirements: (string-utf8 200),
    supported: bool
  }
)

;; Payroll processing records
(define-map payroll-runs
  uint
  {
    company-id: uint,
    pay-period-start: uint,
    pay-period-end: uint,
    total-gross: uint,
    total-tax-withheld: uint,
    total-net: uint,
    employee-count: uint,
    processed-at: uint,
    processed-by: principal,
    status: (string-ascii 15) ;; "pending", "processing", "completed", "failed"
  }
)

;; Individual employee payments
(define-map employee-payments
  { payroll-id: uint, employee-id: uint }
  {
    gross-amount: uint,
    tax-withheld: uint,
    net-amount: uint,
    currency: (string-ascii 3),
    exchange-rate: uint, ;; if currency conversion applied
    payment-method: (string-ascii 10),
    transaction-hash: (optional (string-ascii 64)),
    paid-at: uint,
    status: (string-ascii 10) ;; "pending", "paid", "failed"
  }
)

;; Currency exchange rates (simplified oracle)
(define-map exchange-rates
  { from-currency: (string-ascii 3), to-currency: (string-ascii 3) }
  {
    rate: uint, ;; rate with 8 decimals precision
    last-updated: uint,
    oracle-source: (string-ascii 50)
  }
)

;; Company compliance records
(define-map compliance-records
  { company-id: uint, period: uint }
  {
    total-wages-paid: uint,
    total-taxes-withheld: uint,
    employee-count: uint,
    jurisdictions: (list 10 (string-ascii 2)),
    filing-status: (string-ascii 15),
    due-date: uint
  }
)

;; Private functions

(define-private (calculate-tax-withholding (gross-salary uint) (tax-rate uint))
  (/ (* gross-salary tax-rate) u10000)
)

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM-FEE-RATE) u10000)
)

(define-private (convert-currency (amount uint) (from-currency (string-ascii 3)) (to-currency (string-ascii 3)))
  (match (map-get? exchange-rates { from-currency: from-currency, to-currency: to-currency })
    rate-info
      (let (
        (rate (get rate rate-info))
        (converted-amount (/ (* amount rate) u100000000)) ;; 8 decimal precision
      )
        (ok converted-amount)
      )
    (err ERR-INVALID-AMOUNT)
  )
)

(define-private (validate-tax-rate (rate uint))
  (and (>= rate u0) (<= rate MAX-TAX-RATE))
)

(define-private (is-company-admin (company-id uint) (user principal))
  (match (map-get? companies company-id)
    company
      (is-eq (get admin company) user)
    false
  )
)

;; Public functions

;; Register a new company
(define-public (register-company
    (name (string-utf8 100))
    (country (string-ascii 2))
    (registration-number (string-ascii 50))
    (tax-id (string-ascii 50))
  )
  (let (
    (company-id (var-get next-company-id))
  )
    (asserts! (var-get platform-active) ERR-NOT-AUTHORIZED)
    
    (map-set companies company-id
      {
        name: name,
        admin: tx-sender,
        country: country,
        registration-number: registration-number,
        tax-id: tax-id,
        employee-count: u0,
        total-payroll: u0,
        created-at: stacks-block-height,
        active: true
      }
    )
    
    (var-set next-company-id (+ company-id u1))
    (ok company-id)
  )
)

;; Add employee to company
(define-public (add-employee
    (company-id uint)
    (wallet-address principal)
    (full-name (string-utf8 100))
    (employee-id (string-ascii 20))
    (position (string-utf8 50))
    (department (string-utf8 50))
    (country (string-ascii 2))
    (monthly-salary uint)
    (payment-preference (string-ascii 10))
  )
  (let (
    (emp-id (var-get next-employee-id))
    (company (unwrap! (map-get? companies company-id) ERR-COMPANY-NOT-FOUND))
    (jurisdiction (unwrap! (map-get? tax-jurisdictions country) ERR-JURISDICTION-NOT-SUPPORTED))
  )
    (asserts! (is-company-admin company-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (< (get employee-count company) MAX-EMPLOYEES-PER-COMPANY) ERR-INVALID-AMOUNT)
    (asserts! (>= monthly-salary MIN-SALARY-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (get supported jurisdiction) ERR-JURISDICTION-NOT-SUPPORTED)
    
    (map-set employees emp-id
      {
        company-id: company-id,
        wallet-address: wallet-address,
        full-name: full-name,
        employee-id: employee-id,
        position: position,
        department: department,
        country: country,
        tax-jurisdiction: country,
        salary-currency: (get currency jurisdiction),
        monthly-salary: monthly-salary,
        tax-rate: (get default-tax-rate jurisdiction),
        payment-preference: payment-preference,
        hire-date: stacks-block-height,
        active: true
      }
    )
    
    ;; Update company employee count
    (map-set companies company-id
      (merge company {
        employee-count: (+ (get employee-count company) u1)
      })
    )
    
    (var-set next-employee-id (+ emp-id u1))
    (ok emp-id)
  )
)

;; Process payroll for company
(define-public (process-payroll
    (company-id uint)
    (pay-period-start uint)
    (pay-period-end uint)
    (employee-ids (list 100 uint))
  )
  (let (
    (payroll-id (var-get next-payroll-id))
    (company (unwrap! (map-get? companies company-id) ERR-COMPANY-NOT-FOUND))
  )
    (asserts! (is-company-admin company-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (< pay-period-start pay-period-end) ERR-INVALID-AMOUNT)
    
    ;; Initialize payroll run
    (map-set payroll-runs payroll-id
      {
        company-id: company-id,
        pay-period-start: pay-period-start,
        pay-period-end: pay-period-end,
        total-gross: u0,
        total-tax-withheld: u0,
        total-net: u0,
        employee-count: (len employee-ids),
        processed-at: stacks-block-height,
        processed-by: tx-sender,
        status: "processing"
      }
    )
    
    (var-set next-payroll-id (+ payroll-id u1))
    (ok payroll-id)
  )
)

;; Pay individual employee
(define-public (pay-employee
    (payroll-id uint)
    (employee-id uint)
  )
  (let (
    (payroll (unwrap! (map-get? payroll-runs payroll-id) ERR-PAYROLL-NOT-FOUND))
    (employee (unwrap! (map-get? employees employee-id) ERR-EMPLOYEE-NOT-FOUND))
    (payment-key { payroll-id: payroll-id, employee-id: employee-id })
    (gross-salary (get monthly-salary employee))
    (tax-withheld (calculate-tax-withholding gross-salary (get tax-rate employee)))
    (platform-fee (calculate-platform-fee gross-salary))
    (net-amount (- (- gross-salary tax-withheld) platform-fee))
  )
    (asserts! (is-company-admin (get company-id payroll) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get company-id employee) (get company-id payroll)) ERR-NOT-AUTHORIZED)
    
    ;; Transfer net amount to employee
    (try! (stx-transfer? net-amount tx-sender (get wallet-address employee)))
    
    ;; Transfer platform fee
    (try! (stx-transfer? platform-fee tx-sender CONTRACT-OWNER))
    
    ;; Update platform fees collected
    (var-set platform-fees-collected (+ (var-get platform-fees-collected) platform-fee))
    
    ;; Record payment
    (map-set employee-payments payment-key
      {
        gross-amount: gross-salary,
        tax-withheld: tax-withheld,
        net-amount: net-amount,
        currency: (get salary-currency employee),
        exchange-rate: u100000000, ;; 1:1 rate for same currency
        payment-method: (get payment-preference employee),
        transaction-hash: none,
        paid-at: stacks-block-height,
        status: "paid"
      }
    )
    
    (ok true)
  )
)

;; Add or update tax jurisdiction
(define-public (configure-tax-jurisdiction
    (country-code (string-ascii 2))
    (country-name (string-utf8 50))
    (default-tax-rate uint)
    (social-security-rate uint)
    (minimum-wage uint)
    (currency (string-ascii 3))
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (validate-tax-rate default-tax-rate) ERR-INVALID-TAX-RATE)
    (asserts! (validate-tax-rate social-security-rate) ERR-INVALID-TAX-RATE)
    
    (map-set tax-jurisdictions country-code
      {
        country-name: country-name,
        default-tax-rate: default-tax-rate,
        withholding-required: (> default-tax-rate u0),
        social-security-rate: social-security-rate,
        minimum-wage: minimum-wage,
        currency: currency,
        compliance-requirements: u"Standard tax withholding and reporting required",
        supported: true
      }
    )
    
    (ok true)
  )
)

;; Update exchange rates
(define-public (update-exchange-rate
    (from-currency (string-ascii 3))
    (to-currency (string-ascii 3))
    (rate uint)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> rate u0) ERR-INVALID-AMOUNT)
    
    (map-set exchange-rates { from-currency: from-currency, to-currency: to-currency }
      {
        rate: rate,
        last-updated: stacks-block-height,
        oracle-source: "manual-update"
      }
    )
    
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-company-info (company-id uint))
  (map-get? companies company-id)
)

(define-read-only (get-employee-info (employee-id uint))
  (map-get? employees employee-id)
)

(define-read-only (get-payroll-run (payroll-id uint))
  (map-get? payroll-runs payroll-id)
)

(define-read-only (get-employee-payment (payroll-id uint) (employee-id uint))
  (map-get? employee-payments { payroll-id: payroll-id, employee-id: employee-id })
)

(define-read-only (get-tax-jurisdiction (country-code (string-ascii 2)))
  (map-get? tax-jurisdictions country-code)
)

(define-read-only (get-exchange-rate (from-currency (string-ascii 3)) (to-currency (string-ascii 3)))
  (map-get? exchange-rates { from-currency: from-currency, to-currency: to-currency })
)

(define-read-only (calculate-net-salary (gross-salary uint) (tax-rate uint))
  (let (
    (tax-withheld (calculate-tax-withholding gross-salary tax-rate))
    (platform-fee (calculate-platform-fee gross-salary))
  )
    {
      gross: gross-salary,
      tax-withheld: tax-withheld,
      platform-fee: platform-fee,
      net: (- (- gross-salary tax-withheld) platform-fee)
    }
  )
)

(define-read-only (get-platform-stats)
  {
    total-companies: (var-get next-company-id),
    total-employees: (var-get next-employee-id),
    total-payrolls: (var-get next-payroll-id),
    platform-fees-collected: (var-get platform-fees-collected),
    platform-active: (var-get platform-active)
  }
)

