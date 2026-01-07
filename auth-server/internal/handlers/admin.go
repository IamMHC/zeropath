package handlers

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/zeropath/auth-server/internal/services"
)

type AdminHandler struct {
	db   *sql.DB
	auth *services.AuthService
}

func NewAdminHandler(db *sql.DB, auth *services.AuthService) *AdminHandler {
	return &AdminHandler{db: db, auth: auth}
}

func (h *AdminHandler) Stats(w http.ResponseWriter, r *http.Request) {
	var totalUsers, activeSubs, activeConns, trialActive int
	var monthlyRevenue float64

	h.db.QueryRow("SELECT COUNT(*) FROM users").Scan(&totalUsers)
	h.db.QueryRow(
		"SELECT COUNT(*) FROM subscriptions WHERE status='active' AND expires_at>CURRENT_TIMESTAMP AND is_trial=0",
	).Scan(&activeSubs)
	h.db.QueryRow("SELECT COUNT(*) FROM sessions WHERE is_active=1").Scan(&activeConns)
	h.db.QueryRow(
		"SELECT COUNT(*) FROM subscriptions WHERE status='active' AND is_trial=1 AND expires_at>CURRENT_TIMESTAMP",
	).Scan(&trialActive)

	// rough monthly revenue from subscriptions started this month
	h.db.QueryRow(
		`SELECT COALESCE(SUM(p.price_usd),0) FROM subscriptions s
		 JOIN plans p ON s.plan_id=p.id
		 WHERE s.is_trial=0 AND s.created_at>date('now','start of month')`,
	).Scan(&monthlyRevenue)

	writeJSON(w, http.StatusOK, map[string]any{
		"total_users":          totalUsers,
		"active_subscriptions": activeSubs,
		"active_connections":   activeConns,
		"monthly_revenue_usd":  monthlyRevenue,
		"trials_active":        trialActive,
	})
}

func (h *AdminHandler) ListUsers(w http.ResponseWriter, r *http.Request) {
	page, _ := strconv.Atoi(r.URL.Query().Get("page"))
	if page < 1 {
		page = 1
	}
	limit := 50
	search := r.URL.Query().Get("search")

	var rows *sql.Rows
	var err error
	offset := (page - 1) * limit

	if search != "" {
		rows, err = h.db.Query(
			"SELECT id, email, role, is_banned, created_at FROM users WHERE email LIKE ? ORDER BY created_at DESC LIMIT ? OFFSET ?",
			"%"+search+"%", limit, offset,
		)
	} else {
		rows, err = h.db.Query(
			"SELECT id, email, role, is_banned, created_at FROM users ORDER BY created_at DESC LIMIT ? OFFSET ?",
			limit, offset,
		)
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var users []map[string]any
	for rows.Next() {
		var id, email, role string
		var createdAt time.Time
		var isBanned bool
		rows.Scan(&id, &email, &role, &isBanned, &createdAt)
		users = append(users, map[string]any{
			"id": id, "email": email, "role": role,
			"is_banned": isBanned, "created_at": createdAt,
		})
	}
	if users == nil {
		users = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, users)
}

func (h *AdminHandler) UpdateUser(w http.ResponseWriter, r *http.Request) {
	userID := chi.URLParam(r, "id")
	var req struct {
		Role        *string `json:"role"`
		IsBanned    *bool   `json:"is_banned"`
		ResetHWID   bool    `json:"reset_hwid"`
		NewPassword *string `json:"new_password"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}

	if req.Role != nil {
		h.db.Exec("UPDATE users SET role=?, updated_at=CURRENT_TIMESTAMP WHERE id=?", *req.Role, userID)
	}
	if req.IsBanned != nil {
		h.db.Exec("UPDATE users SET is_banned=?, updated_at=CURRENT_TIMESTAMP WHERE id=?", *req.IsBanned, userID)
	}
	if req.ResetHWID {
		h.db.Exec("DELETE FROM hwid_bindings WHERE user_id=? AND is_trial=1", userID)
	}
	if req.NewPassword != nil && len(*req.NewPassword) >= 8 {
		hash, err := h.auth.HashPassword(*req.NewPassword)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "SERVER_ERROR", "hash failed")
			return
		}
		h.db.Exec("UPDATE users SET password=?, updated_at=CURRENT_TIMESTAMP WHERE id=?", hash, userID)
	}
	w.WriteHeader(http.StatusOK)
}

func (h *AdminHandler) DeleteUser(w http.ResponseWriter, r *http.Request) {
	userID := chi.URLParam(r, "id")
	h.db.Exec("DELETE FROM users WHERE id=?", userID)
	w.WriteHeader(http.StatusOK)
}

func (h *AdminHandler) AddServer(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name      string   `json:"name"`
		IP        string   `json:"ip"`
		Port      int      `json:"port"`
		Region    string   `json:"region"`
		City      string   `json:"city"`
		Country   string   `json:"country"`
		Lat       *float64 `json:"lat"`
		Lng       *float64 `json:"lng"`
		SecretKey string   `json:"secret_key"`
	}
	if err := decode(r, &req); err != nil || req.Name == "" || req.IP == "" || req.SecretKey == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "name, ip, secret_key required")
		return
	}
	if req.Port == 0 {
		req.Port = 7777
	}

	var id string
	err := h.db.QueryRow(
		`INSERT INTO relay_servers(name,ip,port,region,city,country,lat,lng,secret_key)
		 VALUES(?,?,?,?,?,?,?,?,?) RETURNING id`,
		req.Name, req.IP, req.Port, req.Region, req.City, req.Country, req.Lat, req.Lng, req.SecretKey,
	).Scan(&id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	writeJSON(w, http.StatusCreated, map[string]string{"id": id})
}

func (h *AdminHandler) UpdateServer(w http.ResponseWriter, r *http.Request) {
	serverID := chi.URLParam(r, "id")
	var req struct {
		IsActive *bool `json:"is_active"`
	}
	decode(r, &req)
	if req.IsActive != nil {
		h.db.Exec("UPDATE relay_servers SET is_active=? WHERE id=?", *req.IsActive, serverID)
	}
	w.WriteHeader(http.StatusOK)
}

func (h *AdminHandler) CreateDiscountCode(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Code      string     `json:"code"`
		Type      string     `json:"type"`
		Value     float64    `json:"value"`
		MaxUses   *int       `json:"max_uses"`
		PlanIDs   *string    `json:"plan_ids"`
		ExpiresAt *time.Time `json:"expires_at"`
	}
	if err := decode(r, &req); err != nil || req.Code == "" || req.Type == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "code and type required")
		return
	}

	var id string
	err := h.db.QueryRow(
		`INSERT INTO discount_codes(code,type,value,max_uses,plan_ids,expires_at)
		 VALUES(?,?,?,?,?,?) RETURNING id`,
		req.Code, req.Type, req.Value, req.MaxUses, req.PlanIDs, req.ExpiresAt,
	).Scan(&id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	writeJSON(w, http.StatusCreated, map[string]string{"id": id})
}

func (h *AdminHandler) ListDiscountCodes(w http.ResponseWriter, r *http.Request) {
	rows, err := h.db.Query(
		"SELECT id, code, type, value, COALESCE(max_uses,-1), used_count, is_active FROM discount_codes ORDER BY created_at DESC",
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var codes []map[string]any
	for rows.Next() {
		var id, code, dtype string
		var value float64
		var maxUses, usedCount int
		var isActive bool
		rows.Scan(&id, &code, &dtype, &value, &maxUses, &usedCount, &isActive)
		codes = append(codes, map[string]any{
			"id": id, "code": code, "type": dtype, "value": value,
			"max_uses": maxUses, "used_count": usedCount, "is_active": isActive,
		})
	}
	if codes == nil {
		codes = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, codes)
}

func (h *AdminHandler) DeleteDiscountCode(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	h.db.Exec("UPDATE discount_codes SET is_active=0 WHERE id=?", id)
	w.WriteHeader(http.StatusOK)
}

func (h *AdminHandler) AddGame(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name               string  `json:"name"`
		Slug               string  `json:"slug"`
		IconURL            *string `json:"icon_url"`
		Category           *string `json:"category"`
		ServerIPRanges     string  `json:"server_ip_ranges"`
		RecommendedRegions string  `json:"recommended_regions"`
	}
	if err := decode(r, &req); err != nil || req.Name == "" || req.Slug == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "name and slug required")
		return
	}

	var id string
	err := h.db.QueryRow(
		`INSERT INTO games(name,slug,icon_url,category,server_ip_ranges,recommended_regions)
		 VALUES(?,?,?,?,?,?) RETURNING id`,
		req.Name, req.Slug, req.IconURL, req.Category,
		req.ServerIPRanges, req.RecommendedRegions,
	).Scan(&id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	writeJSON(w, http.StatusCreated, map[string]string{"id": id})
}

func (h *AdminHandler) UpdateGame(w http.ResponseWriter, r *http.Request) {
	gameID := chi.URLParam(r, "id")
	var req struct {
		IsActive *bool `json:"is_active"`
		Name     *string `json:"name"`
	}
	decode(r, &req)
	if req.IsActive != nil {
		h.db.Exec("UPDATE games SET is_active=? WHERE id=?", *req.IsActive, gameID)
	}
	if req.Name != nil {
		h.db.Exec("UPDATE games SET name=? WHERE id=?", *req.Name, gameID)
	}
	w.WriteHeader(http.StatusOK)
}

func (h *AdminHandler) ListAffiliates(w http.ResponseWriter, r *http.Request) {
	rows, err := h.db.Query(
		`SELECT a.id, a.user_id, u.email, a.referral_code, a.commission_pct,
		        a.total_earned, a.total_paid, a.is_active
		 FROM affiliates a JOIN users u ON a.user_id=u.id
		 ORDER BY a.total_earned DESC`,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var affs []map[string]any
	for rows.Next() {
		var id, userID, email, code string
		var commPct, earned, paid float64
		var isActive bool
		rows.Scan(&id, &userID, &email, &code, &commPct, &earned, &paid, &isActive)
		affs = append(affs, map[string]any{
			"id": id, "user_id": userID, "email": email,
			"referral_code": code, "commission_pct": commPct,
			"total_earned": earned, "total_paid": paid, "is_active": isActive,
		})
	}
	if affs == nil {
		affs = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, affs)
}

func (h *AdminHandler) UpdateAffiliate(w http.ResponseWriter, r *http.Request) {
	affID := chi.URLParam(r, "id")
	var req struct {
		CommissionPct *float64 `json:"commission_pct"`
		IsActive      *bool    `json:"is_active"`
		ApprovePayout bool     `json:"approve_payout"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}
	if req.CommissionPct != nil {
		h.db.Exec("UPDATE affiliates SET commission_pct=? WHERE id=?", *req.CommissionPct, affID)
	}
	if req.IsActive != nil {
		h.db.Exec("UPDATE affiliates SET is_active=? WHERE id=?", *req.IsActive, affID)
	}
	if req.ApprovePayout {
		var pending float64
		h.db.QueryRow("SELECT total_earned-total_paid FROM affiliates WHERE id=?", affID).Scan(&pending)
		if pending > 0 {
			h.db.Exec("UPDATE affiliates SET total_paid=total_earned WHERE id=?", affID)
			h.db.Exec("UPDATE referrals SET status='paid' WHERE affiliate_id=? AND status='pending'", affID)
		}
	}
	w.WriteHeader(http.StatusOK)
}

func (h *AdminHandler) AdminMetrics(w http.ResponseWriter, r *http.Request) {
	rows, err := h.db.Query(
		`SELECT m.relay_server_id, rs.name, m.avg_latency_ms, m.packet_loss_pct,
		        m.active_conns, m.bandwidth_mbps, m.cpu_pct, m.recorded_at
		 FROM relay_metrics m JOIN relay_servers rs ON m.relay_server_id=rs.id
		 WHERE m.recorded_at >= datetime('now','-1 hour')
		 ORDER BY m.relay_server_id, m.recorded_at DESC`,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	metrics := map[string][]map[string]any{}
	for rows.Next() {
		var serverID, name, recordedAt string
		var latency, activeConns int
		var loss, bw, cpu float64
		rows.Scan(&serverID, &name, &latency, &loss, &activeConns, &bw, &cpu, &recordedAt)
		metrics[serverID] = append(metrics[serverID], map[string]any{
			"server_name": name, "avg_latency_ms": latency, "packet_loss_pct": loss,
			"active_conns": activeConns, "bandwidth_mbps": bw, "cpu_pct": cpu,
			"recorded_at": recordedAt,
		})
	}

	var result []map[string]any
	for serverID, data := range metrics {
		result = append(result, map[string]any{
			"server_id": serverID,
			"data":      data,
		})
	}
	if result == nil {
		result = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, result)
}

func notImplemented(w http.ResponseWriter, r *http.Request) {
	writeError(w, http.StatusNotImplemented, "NOT_IMPLEMENTED", "not yet implemented")
}

var _ = errors.New // silence unused import
