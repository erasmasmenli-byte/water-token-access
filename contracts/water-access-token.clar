;; Water Access Token System for Rural Communities
;; A prepaid water token system for community boreholes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-borehole-not-found (err u104))
(define-constant err-borehole-inactive (err u105))
(define-constant err-transfer-failed (err u106))
(define-constant err-contract-paused (err u107))
(define-constant err-invalid-price (err u108))
(define-constant err-purchase-limit-exceeded (err u109))
(define-constant err-borehole-already-exists (err u110))
(define-constant err-invalid-operator (err u111))

;; Configuration constants
(define-constant max-tokens-per-purchase u1000)
(define-constant min-token-price u1)
(define-constant water-per-token u10) ;; 10 liters per token

;; Data Variables
(define-data-var token-price uint u10) ;; Price in STX per token
(define-data-var total-tokens-issued uint u0)
(define-data-var total-tokens-redeemed uint u0)
(define-data-var contract-paused bool false)
(define-data-var borehole-count uint u0)
(define-data-var total-water-dispensed uint u0)

;; Data Maps
(define-map token-balances principal uint)
(define-map purchase-history principal uint)
(define-map redemption-history principal uint)

;; Borehole data structure
(define-map boreholes
    uint
    {
        location: (string-ascii 100),
        operator: principal,
        is-active: bool,
        water-dispensed: uint,
        tokens-redeemed: uint,
        registration-height: uint
    }
)

(define-map borehole-operators principal bool)
(define-map user-redemptions
    { user: principal, borehole-id: uint }
    uint
)

;; Private Functions

(define-private (is-contract-owner)
    (is-eq tx-sender contract-owner)
)

(define-private (is-authorized-operator (operator principal))
    (default-to false (map-get? borehole-operators operator))
)

(define-private (is-contract-active)
    (not (var-get contract-paused))
)

(define-private (get-balance-or-default (account principal))
    (default-to u0 (map-get? token-balances account))
)

(define-private (update-balance (account principal) (amount uint))
    (map-set token-balances account amount)
)

(define-private (increment-purchase-history (account principal) (amount uint))
    (let
        (
            (current-total (default-to u0 (map-get? purchase-history account)))
        )
        (map-set purchase-history account (+ current-total amount))
    )
)

(define-private (increment-redemption-history (account principal) (amount uint))
    (let
        (
            (current-total (default-to u0 (map-get? redemption-history account)))
        )
        (map-set redemption-history account (+ current-total amount))
    )
)

;; Public Functions - User Operations

(define-public (purchase-tokens (amount uint))
    (let
        (
            (buyer tx-sender)
            (price (var-get token-price))
            (total-cost (* amount price))
            (current-balance (get-balance-or-default buyer))
        )
        (asserts! (is-contract-active) err-contract-paused)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (<= amount max-tokens-per-purchase) err-purchase-limit-exceeded)
        
        ;; Transfer STX from buyer to contract
        (try! (stx-transfer? total-cost buyer (as-contract tx-sender)))
        
        ;; Update buyer's token balance
        (update-balance buyer (+ current-balance amount))
        
        ;; Update statistics
        (var-set total-tokens-issued (+ (var-get total-tokens-issued) amount))
        (increment-purchase-history buyer amount)
        
        (ok amount)
    )
)

(define-public (transfer-tokens (amount uint) (recipient principal))
    (let
        (
            (sender tx-sender)
            (sender-balance (get-balance-or-default sender))
            (recipient-balance (get-balance-or-default recipient))
        )
        (asserts! (is-contract-active) err-contract-paused)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= sender-balance amount) err-insufficient-balance)
        (asserts! (not (is-eq sender recipient)) err-invalid-amount)
        
        ;; Update balances
        (update-balance sender (- sender-balance amount))
        (update-balance recipient (+ recipient-balance amount))
        
        (ok true)
    )
)

(define-public (redeem-tokens (borehole-id uint) (amount uint))
    (let
        (
            (user tx-sender)
            (user-balance (get-balance-or-default user))
            (borehole-info (unwrap! (map-get? boreholes borehole-id) err-borehole-not-found))
            (water-amount (* amount water-per-token))
            (user-redemptions-key { user: user, borehole-id: borehole-id })
            (previous-redemptions (default-to u0 (map-get? user-redemptions user-redemptions-key)))
        )
        (asserts! (is-contract-active) err-contract-paused)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= user-balance amount) err-insufficient-balance)
        (asserts! (get is-active borehole-info) err-borehole-inactive)
        
        ;; Only authorized operators can process redemptions
        (asserts! (or 
            (is-eq tx-sender (get operator borehole-info))
            (is-authorized-operator tx-sender)
        ) err-not-authorized)
        
        ;; Update user balance
        (update-balance user (- user-balance amount))
        
        ;; Update borehole statistics
        (map-set boreholes borehole-id
            (merge borehole-info {
                water-dispensed: (+ (get water-dispensed borehole-info) water-amount),
                tokens-redeemed: (+ (get tokens-redeemed borehole-info) amount)
            })
        )
        
        ;; Update global statistics
        (var-set total-tokens-redeemed (+ (var-get total-tokens-redeemed) amount))
        (var-set total-water-dispensed (+ (var-get total-water-dispensed) water-amount))
        
        ;; Update user redemption history
        (increment-redemption-history user amount)
        (map-set user-redemptions user-redemptions-key (+ previous-redemptions amount))
        
        (ok water-amount)
    )
)

;; Public Functions - Administrative Operations

(define-public (set-token-price (new-price uint))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (asserts! (>= new-price min-token-price) err-invalid-price)
        (var-set token-price new-price)
        (ok true)
    )
)

(define-public (register-borehole (location (string-ascii 100)) (operator principal))
    (let
        (
            (new-id (+ (var-get borehole-count) u1))
        )
        (asserts! (is-contract-owner) err-owner-only)
        (asserts! (is-none (map-get? boreholes new-id)) err-borehole-already-exists)
        
        (map-set boreholes new-id {
            location: location,
            operator: operator,
            is-active: true,
            water-dispensed: u0,
            tokens-redeemed: u0,
            registration-height: stacks-block-height
        })
        
        (var-set borehole-count new-id)
        (map-set borehole-operators operator true)
        
        (ok new-id)
    )
)

(define-public (update-borehole-status (borehole-id uint) (is-active bool))
    (let
        (
            (borehole-info (unwrap! (map-get? boreholes borehole-id) err-borehole-not-found))
        )
        (asserts! (is-contract-owner) err-owner-only)
        
        (map-set boreholes borehole-id
            (merge borehole-info { is-active: is-active })
        )
        
        (ok true)
    )
)

(define-public (set-borehole-operator (borehole-id uint) (new-operator principal))
    (let
        (
            (borehole-info (unwrap! (map-get? boreholes borehole-id) err-borehole-not-found))
        )
        (asserts! (is-contract-owner) err-owner-only)
        (asserts! (not (is-eq new-operator contract-owner)) err-invalid-operator)
        
        ;; Remove old operator authorization if different
        (if (not (is-eq (get operator borehole-info) new-operator))
            (map-delete borehole-operators (get operator borehole-info))
            true
        )
        
        ;; Update borehole operator
        (map-set boreholes borehole-id
            (merge borehole-info { operator: new-operator })
        )
        
        ;; Authorize new operator
        (map-set borehole-operators new-operator true)
        
        (ok true)
    )
)

(define-public (pause-contract)
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

(define-public (resume-contract)
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)

(define-public (add-operator (operator principal))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (map-set borehole-operators operator true)
        (ok true)
    )
)

(define-public (remove-operator (operator principal))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (map-delete borehole-operators operator)
        (ok true)
    )
)

;; Read-only Functions

(define-read-only (get-token-balance (account principal))
    (ok (get-balance-or-default account))
)

(define-read-only (get-token-price)
    (ok (var-get token-price))
)

(define-read-only (get-borehole-info (borehole-id uint))
    (ok (map-get? boreholes borehole-id))
)

(define-read-only (get-total-boreholes)
    (ok (var-get borehole-count))
)

(define-read-only (get-contract-status)
    (ok {
        is-paused: (var-get contract-paused),
        total-tokens-issued: (var-get total-tokens-issued),
        total-tokens-redeemed: (var-get total-tokens-redeemed),
        total-water-dispensed: (var-get total-water-dispensed),
        token-price: (var-get token-price),
        borehole-count: (var-get borehole-count)
    })
)

(define-read-only (get-user-purchase-history (account principal))
    (ok (default-to u0 (map-get? purchase-history account)))
)

(define-read-only (get-user-redemption-history (account principal))
    (ok (default-to u0 (map-get? redemption-history account)))
)

(define-read-only (get-user-borehole-redemptions (user principal) (borehole-id uint))
    (ok (default-to u0 (map-get? user-redemptions { user: user, borehole-id: borehole-id })))
)

(define-read-only (is-operator (operator principal))
    (ok (is-authorized-operator operator))
)

(define-read-only (calculate-purchase-cost (amount uint))
    (ok (* amount (var-get token-price)))
)

(define-read-only (calculate-water-amount (tokens uint))
    (ok (* tokens water-per-token))
)

(define-read-only (get-contract-owner)
    (ok contract-owner)
)

(define-read-only (get-total-water-dispensed)
    (ok (var-get total-water-dispensed))
)

(define-read-only (get-water-per-token)
    (ok water-per-token)
)

;; title: water-access-token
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

