package handlers

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"
	"time"
)

type SubscriptionHandler struct {
	db *sql.DB
}

func NewSubscriptionHandler(db *sql.DB) *SubscriptionHandler {
	return &SubscriptionHandler{db: db}
}

func (h *SubscriptionHandler) ListPlans(w http.ResponseWriter, r *http.Request) {
	rows, err := h.db.Query(
		"SELECT id, name, price_usd, duration_days, features, is_trial FROM plans WHERE is_active=1 ORDER BY sort_order",
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var plans []map[string]any
	for rows.Next() {
		var id, name, features string
		var price float64
		var days int
		var isTrial bool
		rows.Scan(&id, &name, &price, &days, &features, &isTrial)
		plans = append(plans, map[string]any{
			"id": id, "name": name, "price_usd": price,
			"duration_days": days, "features": features, "is_trial": isTrial,
		})
	}
	if plans == nil {
		plans = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, plans)
}

func (h *SubscriptionHandler) Subscribe(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	var req struct {
		PlanID        string `json:"plan_id"`
		DiscountCode  string `json:"discount_code"`
		AffiliateCode string `json:"affiliate_code"`
	}
	if err := decode(r, &req); err != nil || req.PlanID == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "plan_id required")
		return
	}

	var planPrice float64
	var planDays int
	err := h.db.QueryRow(
		"SELECT price_usd, duration_days FROM plans WHERE id=? AND is_active=1 AND is_trial=0",
		req.PlanID,
	).Scan(&planPrice, &planDays)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "PLAN_NOT_FOUND", "plan not found")
		return
	}

	finalPrice := planPrice
	var discountCodeID *string
	var affiliateID *string

	// apply discount
	if req.DiscountCode != "" {
		dc, discount, codeID, err := h.applyDiscount(req.DiscountCode, req.PlanID, planPrice)
		if err == nil {
			finalPrice = planPrice - discount
			if finalPrice < 0 {
				finalPrice = 0
			}
			_ = dc
			discountCodeID = &codeID
			h.db.Exec("UPDATE discount_codes SET used_count=used_count+1 WHERE id=?", codeID)
		}
	}

	// affiliate lookup
	if req.AffiliateCode != "" {
		var affID string
		err := h.db.QueryRow(
			"SELECT id FROM affiliates WHERE referral_code=? AND is_active=1",
			strings.ToUpper(req.AffiliateCode),
		).Scan(&affID)
		if err == nil {
			affiliateID = &affID
		}
	}

	now := time.Now()
	expires := now.AddDate(0, 0, planDays)

	var subID string
	err = h.db.QueryRow(
		`INSERT INTO subscriptions(user_id, plan_id, starts_at, expires_at, is_trial, discount_code_id, affiliate_id)
		 VALUES(?,?,?,?,0,?,?) RETURNING id`,
		claims.Subject, req.PlanID, now, expires, discountCodeID, affiliateID,
	).Scan(&subID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}

	// record referral if affiliated
	if affiliateID != nil {
		h.db.Exec(
			`INSERT OR IGNORE INTO referrals(affiliate_id, referred_user_id, subscription_id)
			 VALUES(?,?,?)`,
			*affiliateID, claims.Subject, subID,
		)
	}

	writeJSON(w, http.StatusCreated, map[string]any{
		"subscription_id":    subID,
		"final_price_usd":    finalPrice,
		"discount_applied":   planPrice - finalPrice,
		"payment_url":        "https://pay.zeropath.gg/checkout?sub=" + subID,
	})
}

func (h *SubscriptionHandler) ActivateTrial(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	var req struct {
		HWID string `json:"hwid"`
	}
	decode(r, &req)

	// check if trial already used
	var cnt int
	h.db.QueryRow(
		"SELECT COUNT(*) FROM subscriptions WHERE user_id=? AND is_trial=1",
		claims.Subject,
	).Scan(&cnt)
	if cnt > 0 {
		writeError(w, http.StatusConflict, "TRIAL_ALREADY_USED", "trial period already used")
		return
	}

	now := time.Now()
	expires := now.AddDate(0, 0, 7)

	var subID string
	err := h.db.QueryRow(
		`INSERT INTO subscriptions(user_id, plan_id, starts_at, expires_at, is_trial)
		 VALUES(?,?,?,?,1) RETURNING id`,
		claims.Subject, "plan_trial", now, expires,
	).Scan(&subID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"trial_expires_at": expires,
		"days":             7,
	})
}

func (h *SubscriptionHandler) TrialStatus(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	var expiresAt time.Time
	var status string
	err := h.db.QueryRow(
		"SELECT expires_at, status FROM subscriptions WHERE user_id=? AND is_trial=1 ORDER BY created_at DESC LIMIT 1",
		claims.Subject,
	).Scan(&expiresAt, &status)
	if errors.Is(err, sql.ErrNoRows) {
		writeJSON(w, http.StatusOK, map[string]any{"active": false})
		return
	}
	active := status == "active" && time.Now().Before(expiresAt)
	daysLeft := int(time.Until(expiresAt).Hours() / 24)
	writeJSON(w, http.StatusOK, map[string]any{
		"active":     active,
		"expires_at": expiresAt,
		"days_left":  daysLeft,
	})
}

func (h *SubscriptionHandler) applyDiscount(code, planID string, price float64) (string, float64, string, error) {
	var id, dtype string
	var value float64
	var maxUses *int
	var usedCount int
	var planIDs *string

	err := h.db.QueryRow(
		`SELECT id, type, value, max_uses, used_count, plan_ids FROM discount_codes
		 WHERE code=? AND is_active=1 AND (expires_at IS NULL OR expires_at > CURRENT_TIMESTAMP)`,
		strings.ToUpper(code),
	).Scan(&id, &dtype, &value, &maxUses, &usedCount, &planIDs)
	if errors.Is(err, sql.ErrNoRows) {
		return "", 0, "", errors.New("CODE_NOT_FOUND")
	}
	if maxUses != nil && usedCount >= *maxUses {
		return "", 0, "", errors.New("CODE_EXHAUSTED")
	}

	var discount float64
	if dtype == "percentage" {
		discount = price * value / 100
	} else {
		discount = value
	}
	return code, discount, id, nil
}
