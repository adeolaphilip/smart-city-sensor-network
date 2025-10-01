;; title: city-monitor
;; version: 1.0.0
;; summary: IoT sensor network for smart cities with token rewards
;; description: Register IoT sensors, collect environmental data, verify sensor authenticity and data quality, reward sensor operators, and provide city analytics for urban planning

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_SENSOR_EXISTS (err u101))
(define-constant ERR_SENSOR_NOT_FOUND (err u102))
(define-constant ERR_INVALID_DATA (err u103))
(define-constant ERR_INSUFFICIENT_BALANCE (err u104))
(define-constant ERR_INVALID_LOCATION (err u105))
(define-constant ERR_SENSOR_INACTIVE (err u106))
(define-constant ERR_REWARD_CALCULATION (err u107))

(define-constant REWARD_PER_DATA_POINT u10)
(define-constant MAX_SENSORS_PER_USER u50)
(define-constant MIN_DATA_QUALITY_SCORE u70)
(define-constant LOCATION_BONUS_MULTIPLIER u2)

;; data vars
(define-data-var total-sensors uint u0)
(define-data-var total-data-points uint u0)
(define-data-var reward-pool uint u1000000)
(define-data-var next-sensor-id uint u1)

;; data maps
(define-map sensors
    { sensor-id: uint }
    {
        owner: principal,
        sensor-type: (string-ascii 20),
        location-lat: int,
        location-lng: int,
        is-active: bool,
        registration-block: uint,
        total-data-points: uint,
        quality-score: uint,
        last-data-timestamp: uint
    }
)

(define-map sensor-data
    { sensor-id: uint, data-id: uint }
    {
        timestamp: uint,
        data-type: (string-ascii 20),
        value: uint,
        quality-score: uint,
        verified: bool
    }
)

(define-map user-sensors
    { user: principal }
    { sensor-count: uint, total-rewards: uint, reputation-score: uint }
)

(define-map data-counters
    { sensor-id: uint }
    { next-data-id: uint }
)

(define-map location-coverage
    { lat-zone: int, lng-zone: int }
    { sensor-count: uint, coverage-bonus: uint }
)

;; public functions

;; Register a new IoT sensor
(define-public (register-sensor (sensor-type (string-ascii 20)) (location-lat int) (location-lng int))
    (let
        (
            (sensor-id (var-get next-sensor-id))
            (user-data (default-to { sensor-count: u0, total-rewards: u0, reputation-score: u100 } 
                                    (map-get? user-sensors { user: tx-sender })))
        )
        (asserts! (<= (get sensor-count user-data) MAX_SENSORS_PER_USER) ERR_UNAUTHORIZED)
        (asserts! (and (>= location-lat -90000000) (<= location-lat 90000000)) ERR_INVALID_LOCATION)
        (asserts! (and (>= location-lng -180000000) (<= location-lng 180000000)) ERR_INVALID_LOCATION)
        
        ;; Register sensor
        (map-set sensors
            { sensor-id: sensor-id }
            {
                owner: tx-sender,
                sensor-type: sensor-type,
                location-lat: location-lat,
                location-lng: location-lng,
                is-active: true,
                registration-block: stacks-block-height,
                total-data-points: u0,
                quality-score: u100,
                last-data-timestamp: u0
            }
        )
        
        ;; Initialize data counter
        (map-set data-counters
            { sensor-id: sensor-id }
            { next-data-id: u1 }
        )
        
        ;; Update user sensors count
        (map-set user-sensors
            { user: tx-sender }
            (merge user-data { sensor-count: (+ (get sensor-count user-data) u1) })
        )
        
        ;; Update location coverage
        (update-location-coverage location-lat location-lng)
        
        ;; Update global counters
        (var-set total-sensors (+ (var-get total-sensors) u1))
        (var-set next-sensor-id (+ sensor-id u1))
        
        (ok sensor-id)
    )
)

;; Submit sensor data
(define-public (submit-data (sensor-id uint) (data-type (string-ascii 20)) (value uint))
    (let
        (
            (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) ERR_SENSOR_NOT_FOUND))
            (counter-data (unwrap! (map-get? data-counters { sensor-id: sensor-id }) ERR_SENSOR_NOT_FOUND))
            (data-id (get next-data-id counter-data))
            (quality-score (calculate-data-quality value data-type))
        )
        (asserts! (is-eq (get owner sensor) tx-sender) ERR_UNAUTHORIZED)
        (asserts! (get is-active sensor) ERR_SENSOR_INACTIVE)
        (asserts! (>= quality-score MIN_DATA_QUALITY_SCORE) ERR_INVALID_DATA)
        
        ;; Store sensor data
        (map-set sensor-data
            { sensor-id: sensor-id, data-id: data-id }
            {
                timestamp: stacks-block-height,
                data-type: data-type,
                value: value,
                quality-score: quality-score,
                verified: true
            }
        )
        
        ;; Update sensor statistics
        (map-set sensors
            { sensor-id: sensor-id }
            (merge sensor {
                total-data-points: (+ (get total-data-points sensor) u1),
                quality-score: (update-sensor-quality-score (get quality-score sensor) quality-score),
                last-data-timestamp: stacks-block-height
            })
        )
        
        ;; Update data counter
        (map-set data-counters
            { sensor-id: sensor-id }
            { next-data-id: (+ data-id u1) }
        )
        
        ;; Update global counter
        (var-set total-data-points (+ (var-get total-data-points) u1))
        
        ;; Calculate and distribute rewards
        (distribute-rewards sensor-id quality-score)
    )
)

;; Claim accumulated rewards
(define-public (claim-rewards)
    (let
        (
            (user-data (unwrap! (map-get? user-sensors { user: tx-sender }) ERR_UNAUTHORIZED))
            (reward-amount (get total-rewards user-data))
        )
        (asserts! (> reward-amount u0) ERR_INSUFFICIENT_BALANCE)
        (asserts! (<= reward-amount (var-get reward-pool)) ERR_INSUFFICIENT_BALANCE)
        
        ;; Reset user rewards
        (map-set user-sensors
            { user: tx-sender }
            (merge user-data { total-rewards: u0 })
        )
        
        ;; Update reward pool
        (var-set reward-pool (- (var-get reward-pool) reward-amount))
        
        (ok reward-amount)
    )
)

;; Deactivate sensor
(define-public (deactivate-sensor (sensor-id uint))
    (let
        (
            (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) ERR_SENSOR_NOT_FOUND))
        )
        (asserts! (is-eq (get owner sensor) tx-sender) ERR_UNAUTHORIZED)
        
        (map-set sensors
            { sensor-id: sensor-id }
            (merge sensor { is-active: false })
        )
        
        (ok true)
    )
)

;; Reactivate sensor
(define-public (reactivate-sensor (sensor-id uint))
    (let
        (
            (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) ERR_SENSOR_NOT_FOUND))
        )
        (asserts! (is-eq (get owner sensor) tx-sender) ERR_UNAUTHORIZED)
        
        (map-set sensors
            { sensor-id: sensor-id }
            (merge sensor { is-active: true })
        )
        
        (ok true)
    )
)

;; read only functions

;; Get sensor information
(define-read-only (get-sensor (sensor-id uint))
    (map-get? sensors { sensor-id: sensor-id })
)

;; Get sensor data
(define-read-only (get-sensor-data (sensor-id uint) (data-id uint))
    (map-get? sensor-data { sensor-id: sensor-id, data-id: data-id })
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
    (map-get? user-sensors { user: user })
)

;; Get network statistics
(define-read-only (get-network-stats)
    {
        total-sensors: (var-get total-sensors),
        total-data-points: (var-get total-data-points),
        reward-pool: (var-get reward-pool)
    }
)

;; Get location coverage
(define-read-only (get-location-coverage (lat-zone int) (lng-zone int))
    (map-get? location-coverage { lat-zone: lat-zone, lng-zone: lng-zone })
)

;; Get sensors by owner
(define-read-only (get-sensors-by-owner (owner principal))
    (match (map-get? user-sensors { user: owner })
        user-data (get sensor-count user-data)
        u0
    )
)

;; Check if sensor is active
(define-read-only (is-sensor-active (sensor-id uint))
    (match (map-get? sensors { sensor-id: sensor-id })
        sensor (get is-active sensor)
        false
    )
)

;; private functions

;; Calculate data quality score based on value and type
(define-private (calculate-data-quality (value uint) (data-type (string-ascii 20)))
    (if (is-eq data-type "air-quality")
        (if (and (>= value u0) (<= value u500))
            u100
            u50
        )
        (if (is-eq data-type "noise-level")
            (if (and (>= value u30) (<= value u120))
                u100
                u60
            )
            (if (is-eq data-type "traffic-count")
                (if (>= value u0)
                    u100
                    u40
                )
                u80
            )
        )
    )
)

;; Update sensor quality score with exponential moving average
(define-private (update-sensor-quality-score (current-score uint) (new-score uint))
    (+ (/ (* current-score u8) u10) (/ (* new-score u2) u10))
)

;; Update location coverage
(define-private (update-location-coverage (lat int) (lng int))
    (let
        (
            (lat-zone (/ lat 1000000))
            (lng-zone (/ lng 1000000))
            (current-coverage (default-to { sensor-count: u0, coverage-bonus: u1 }
                                         (map-get? location-coverage { lat-zone: lat-zone, lng-zone: lng-zone })))
        )
        (map-set location-coverage
            { lat-zone: lat-zone, lng-zone: lng-zone }
            {
                sensor-count: (+ (get sensor-count current-coverage) u1),
                coverage-bonus: (if (< (get sensor-count current-coverage) u5) LOCATION_BONUS_MULTIPLIER u1)
            }
        )
    )
)

;; Distribute rewards based on data quality and location
(define-private (distribute-rewards (sensor-id uint) (quality-score uint))
    (let
        (
            (sensor (unwrap-panic (map-get? sensors { sensor-id: sensor-id })))
            (lat-zone (/ (get location-lat sensor) 1000000))
            (lng-zone (/ (get location-lng sensor) 1000000))
            (location-data (default-to { sensor-count: u0, coverage-bonus: u1 }
                                       (map-get? location-coverage { lat-zone: lat-zone, lng-zone: lng-zone })))
            (base-reward (* REWARD_PER_DATA_POINT (/ quality-score u100)))
            (location-bonus (get coverage-bonus location-data))
            (final-reward (* base-reward location-bonus))
            (user-data (default-to { sensor-count: u0, total-rewards: u0, reputation-score: u100 }
                                   (map-get? user-sensors { user: (get owner sensor) })))
        )
        (map-set user-sensors
            { user: (get owner sensor) }
            (merge user-data {
                total-rewards: (+ (get total-rewards user-data) final-reward),
                reputation-score: (update-sensor-quality-score (get reputation-score user-data) quality-score)
            })
        )
        (ok final-reward)
    )
)
