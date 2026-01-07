package models

import "time"

type User struct {
	ID        string    `json:"id"`
	Email     string    `json:"email"`
	Password  string    `json:"-"`
	Role      string    `json:"role"`
	IsBanned  bool      `json:"is_banned"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

type HWIDBind struct {
	ID       string    `json:"id"`
	UserID   string    `json:"user_id"`
	HWIDHash string    `json:"hwid_hash"`
	BoundAt  time.Time `json:"bound_at"`
	IsTrial  bool      `json:"is_trial"`
}

type Plan struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	PriceUSD     float64   `json:"price_usd"`
	DurationDays int       `json:"duration_days"`
	MaxDevices   int       `json:"max_devices"`
	Features     string    `json:"features"` // JSON array string
	IsActive     bool      `json:"is_active"`
	IsTrial      bool      `json:"is_trial"`
	SortOrder    int       `json:"sort_order"`
	CreatedAt    time.Time `json:"created_at"`
}

type Subscription struct {
	ID             string    `json:"id"`
	UserID         string    `json:"user_id"`
	PlanID         string    `json:"plan_id"`
	Plan           *Plan     `json:"plan,omitempty"`
	Status         string    `json:"status"` // active | expired | cancelled
	StartsAt       time.Time `json:"starts_at"`
	ExpiresAt      time.Time `json:"expires_at"`
	IsTrial        bool      `json:"is_trial"`
	DiscountCodeID *string   `json:"discount_code_id,omitempty"`
	AffiliateID    *string   `json:"affiliate_id,omitempty"`
	CreatedAt      time.Time `json:"created_at"`
}

type RelayToken struct {
	Token     string    `json:"token"`
	UserID    string    `json:"user_id"`
	HWIDHash  string    `json:"hwid_hash"`
	ServerID  string    `json:"server_id"`
	CreatedAt time.Time `json:"created_at"`
	ExpiresAt time.Time `json:"expires_at"`
	UsedAt    *time.Time `json:"used_at,omitempty"`
	IsUsed    bool      `json:"is_used"`
}

type Session struct {
	ID               string     `json:"id"`
	UserID           string     `json:"user_id"`
	JTI              string     `json:"jwt_jti"`
	HWIDHash         *string    `json:"hwid_hash,omitempty"`
	RelayServerID    *string    `json:"relay_server_id,omitempty"`
	ClientIP         *string    `json:"client_ip,omitempty"`
	ClientVersion    *string    `json:"client_version,omitempty"`
	ConnectedAt      time.Time  `json:"connected_at"`
	LastSeenAt       time.Time  `json:"last_seen_at"`
	DisconnectedAt   *time.Time `json:"disconnected_at,omitempty"`
	IsActive         bool       `json:"is_active"`
	DisconnectReason *string    `json:"disconnect_reason,omitempty"`
}

type RelayServer struct {
	ID        string    `json:"id"`
	Name      string    `json:"name"`
	IP        string    `json:"ip"`
	Port      int       `json:"port"`
	Region    string    `json:"region"`
	City      string    `json:"city"`
	Country   string    `json:"country"`
	Lat       *float64  `json:"lat,omitempty"`
	Lng       *float64  `json:"lng,omitempty"`
	SecretKey string    `json:"-"`
	IsActive  bool      `json:"is_active"`
	CreatedAt time.Time `json:"created_at"`

	// populated from relay_metrics (latest)
	Metrics *RelayMetricsSummary `json:"metrics,omitempty"`
}

type RelayMetricsSummary struct {
	AvgLatencyMS  int     `json:"avg_latency_ms"`
	PacketLossPct float64 `json:"packet_loss_pct"`
	ActiveConns   int     `json:"active_connections"`
	BandwidthMbps float64 `json:"bandwidth_mbps"`
	CPUPct        float64 `json:"cpu_pct"`
	LoadPct       int     `json:"load_pct"`
}

type Game struct {
	ID                 string    `json:"id"`
	Name               string    `json:"name"`
	Slug               string    `json:"slug"`
	IconURL            *string   `json:"icon_url,omitempty"`
	Category           *string   `json:"category,omitempty"`
	ServerIPRanges     string    `json:"server_ip_ranges"` // JSON
	RecommendedRegions string    `json:"recommended_regions"` // JSON
	IsActive           bool      `json:"is_active"`
	CreatedAt          time.Time `json:"created_at"`
}

type DiscountCode struct {
	ID        string     `json:"id"`
	Code      string     `json:"code"`
	Type      string     `json:"type"` // percentage | fixed
	Value     float64    `json:"value"`
	MaxUses   *int       `json:"max_uses,omitempty"`
	UsedCount int        `json:"used_count"`
	PlanIDs   *string    `json:"plan_ids,omitempty"` // JSON
	ExpiresAt *time.Time `json:"expires_at,omitempty"`
	IsActive  bool       `json:"is_active"`
	CreatedAt time.Time  `json:"created_at"`
}

type Affiliate struct {
	ID            string    `json:"id"`
	UserID        string    `json:"user_id"`
	ReferralCode  string    `json:"referral_code"`
	CommissionPct float64   `json:"commission_pct"`
	TotalEarned   float64   `json:"total_earned"`
	TotalPaid     float64   `json:"total_paid"`
	IsActive      bool      `json:"is_active"`
	CreatedAt     time.Time `json:"created_at"`
}

type Referral struct {
	ID             string     `json:"id"`
	AffiliateID    string     `json:"affiliate_id"`
	ReferredUserID string     `json:"referred_user_id"`
	SubscriptionID *string    `json:"subscription_id,omitempty"`
	CommissionAmt  *float64   `json:"commission_amt,omitempty"`
	Status         string     `json:"status"` // pending | paid
	CreatedAt      time.Time  `json:"created_at"`
}
