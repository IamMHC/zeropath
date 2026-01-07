package handlers

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"

	"github.com/google/uuid"
)

type AffiliateHandler struct {
	db *sql.DB
}

func NewAffiliateHandler(db *sql.DB) *AffiliateHandler {
	return &AffiliateHandler{db: db}
}

func (h *AffiliateHandler) Register(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)

	var cnt int
	h.db.QueryRow("SELECT COUNT(*) FROM affiliates WHERE user_id=?", claims.Subject).Scan(&cnt)
	if cnt > 0 {
		writeError(w, http.StatusConflict, "ALREADY_AFFILIATE", "already registered as affiliate")
		return
	}

	// generate unique referral code from user ID prefix + random
	code := strings.ToUpper(uuid.New().String()[:8])
	var affID string
	err := h.db.QueryRow(
		"INSERT INTO affiliates(user_id, referral_code) VALUES(?,?) RETURNING id",
		claims.Subject, code,
	).Scan(&affID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}

	writeJSON(w, http.StatusCreated, map[string]any{
		"affiliate_id":   affID,
		"referral_code":  code,
		"commission_pct": 20.0,
	})
}

func (h *AffiliateHandler) Stats(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)

	var affID, code string
	var commissionPct, totalEarned, totalPaid float64
	err := h.db.QueryRow(
		"SELECT id, referral_code, commission_pct, total_earned, total_paid FROM affiliates WHERE user_id=?",
		claims.Subject,
	).Scan(&affID, &code, &commissionPct, &totalEarned, &totalPaid)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "NOT_AFFILIATE", "not registered as affiliate")
		return
	}

	var totalReferrals, activeSubs int
	h.db.QueryRow("SELECT COUNT(*) FROM referrals WHERE affiliate_id=?", affID).Scan(&totalReferrals)
	h.db.QueryRow(
		`SELECT COUNT(*) FROM referrals r
		 JOIN subscriptions s ON r.subscription_id=s.id
		 WHERE r.affiliate_id=? AND s.status='active'`,
		affID,
	).Scan(&activeSubs)

	writeJSON(w, http.StatusOK, map[string]any{
		"referral_code":        code,
		"total_referrals":      totalReferrals,
		"active_subscriptions": activeSubs,
		"total_earned_usd":     totalEarned,
		"pending_payout_usd":   totalEarned - totalPaid,
	})
}

func (h *AffiliateHandler) Referrals(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)

	var affID string
	err := h.db.QueryRow("SELECT id FROM affiliates WHERE user_id=?", claims.Subject).Scan(&affID)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "NOT_AFFILIATE", "not registered as affiliate")
		return
	}

	rows, err := h.db.Query(
		`SELECT r.referred_user_id, r.created_at, COALESCE(p.name,''), COALESCE(r.commission_amt,0), r.status
		 FROM referrals r
		 LEFT JOIN subscriptions s ON r.subscription_id=s.id
		 LEFT JOIN plans p ON s.plan_id=p.id
		 WHERE r.affiliate_id=?
		 ORDER BY r.created_at DESC`,
		affID,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var refs []map[string]any
	for rows.Next() {
		var userID, joinedAt, plan, status string
		var commission float64
		rows.Scan(&userID, &joinedAt, &plan, &commission, &status)
		refs = append(refs, map[string]any{
			"user_id": userID, "joined_at": joinedAt,
			"plan": plan, "commission_usd": commission, "status": status,
		})
	}
	if refs == nil {
		refs = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, refs)
}
