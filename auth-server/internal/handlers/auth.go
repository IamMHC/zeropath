package handlers

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/zeropath/auth-server/internal/models"
	"github.com/zeropath/auth-server/internal/services"
)

type AuthHandler struct {
	db      *sql.DB
	auth    *services.AuthService
	hwid    *services.HWIDService
	session *services.SessionService
}

func NewAuthHandler(db *sql.DB, auth *services.AuthService, hwid *services.HWIDService, session *services.SessionService) *AuthHandler {
	return &AuthHandler{db: db, auth: auth, hwid: hwid, session: session}
}

func (h *AuthHandler) Register(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Email    string `json:"email"`
		Password string `json:"password"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "invalid JSON")
		return
	}
	req.Email = strings.ToLower(strings.TrimSpace(req.Email))
	if req.Email == "" || len(req.Password) < 8 {
		writeError(w, http.StatusBadRequest, "VALIDATION", "email required, password min 8 chars")
		return
	}

	hash, err := h.auth.HashPassword(req.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", "password hash failed")
		return
	}

	var userID string
	err = h.db.QueryRow(
		"INSERT INTO users(email, password) VALUES(?,?) RETURNING id",
		req.Email, hash,
	).Scan(&userID)
	if err != nil {
		if strings.Contains(err.Error(), "UNIQUE") {
			writeError(w, http.StatusConflict, "EMAIL_TAKEN", "email already registered")
			return
		}
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}

	writeJSON(w, http.StatusCreated, map[string]string{"user_id": userID})
}

func (h *AuthHandler) Login(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Email    string `json:"email"`
		Password string `json:"password"`
		HWID     string `json:"hwid"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "invalid JSON")
		return
	}

	var user models.User
	var passwordHash string
	err := h.db.QueryRow(
		"SELECT id, email, password, role, is_banned FROM users WHERE email=?",
		strings.ToLower(strings.TrimSpace(req.Email)),
	).Scan(&user.ID, &user.Email, &passwordHash, &user.Role, &user.IsBanned)
	if errors.Is(err, sql.ErrNoRows) || !h.auth.CheckPassword(passwordHash, req.Password) {
		writeError(w, http.StatusUnauthorized, "INVALID_CREDENTIALS", "invalid email or password")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	if user.IsBanned {
		writeError(w, http.StatusForbidden, "ACCOUNT_BANNED", "account is banned")
		return
	}

	// get active subscription for plan type (admins bypass subscription check)
	planType, isTrial := h.getActivePlanInfo(user.ID)
	if planType == "" {
		if user.Role == "admin" {
			planType = "admin"
		} else {
			writeError(w, http.StatusForbidden, "SUBSCRIPTION_EXPIRED", "no active subscription")
			return
		}
	}

	// HWID check for trial users
	if isTrial && req.HWID != "" {
		ok, err := h.hwid.VerifyTrialHWID(user.ID, req.HWID)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
			return
		}
		if !ok {
			writeError(w, http.StatusForbidden, "HWID_MISMATCH", "this trial is bound to a different device")
			return
		}
		// bind if not yet bound
		h.hwid.BindTrial(user.ID, req.HWID)
	}

	// single-session enforcement: kick existing sessions
	h.session.KickExistingSessions(user.ID, "new_login")

	// issue tokens
	accessToken, jti, err := h.auth.IssueAccessToken(user.ID, user.Role, planType)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", "token issue failed")
		return
	}
	refreshToken, err := h.auth.IssueRefreshToken(user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", "token issue failed")
		return
	}

	// register session
	clientIP := r.Header.Get("X-Forwarded-For")
	if clientIP == "" {
		clientIP = r.RemoteAddr
	}
	h.session.RegisterSession(user.ID, jti, req.HWID, clientIP)

	// get subscription details
	sub := h.getSubscriptionDetails(user.ID)

	writeJSON(w, http.StatusOK, map[string]any{
		"access_token":  accessToken,
		"refresh_token": refreshToken,
		"user": map[string]any{
			"id":           user.ID,
			"email":        user.Email,
			"role":         user.Role,
			"subscription": sub,
		},
	})
}

func (h *AuthHandler) Refresh(w http.ResponseWriter, r *http.Request) {
	var req struct {
		RefreshToken string `json:"refresh_token"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "invalid JSON")
		return
	}
	claims, err := h.auth.ValidateToken(req.RefreshToken)
	if err != nil || claims.Role != "refresh" {
		writeError(w, http.StatusUnauthorized, "INVALID_TOKEN", "invalid refresh token")
		return
	}

	var role string
	h.db.QueryRow("SELECT role FROM users WHERE id=?", claims.Subject).Scan(&role)
	planType, _ := h.getActivePlanInfo(claims.Subject)
	if planType == "" {
		planType = "none"
	}

	accessToken, _, err := h.auth.IssueAccessToken(claims.Subject, role, planType)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"access_token": accessToken})
}

func (h *AuthHandler) Logout(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	h.auth.RevokeJTI(claims.ID, "logout")
	h.session.DeactivateSession(claims.Subject, claims.ID, "logout")
	w.WriteHeader(http.StatusOK)
}

func (h *AuthHandler) Me(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	var user models.User
	err := h.db.QueryRow(
		"SELECT id, email, role, is_banned, created_at FROM users WHERE id=?",
		claims.Subject,
	).Scan(&user.ID, &user.Email, &user.Role, &user.IsBanned, &user.CreatedAt)
	if err != nil {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "user not found")
		return
	}

	sub := h.getSubscriptionDetails(user.ID)
	writeJSON(w, http.StatusOK, map[string]any{
		"id":           user.ID,
		"email":        user.Email,
		"role":         user.Role,
		"is_banned":    user.IsBanned,
		"subscription": sub,
	})
}

func (h *AuthHandler) getActivePlanInfo(userID string) (planType string, isTrial bool) {
	var planID string
	var trial bool
	err := h.db.QueryRow(
		`SELECT plan_id, is_trial FROM subscriptions
		 WHERE user_id=? AND status='active' AND expires_at > CURRENT_TIMESTAMP
		 ORDER BY is_trial ASC LIMIT 1`,
		userID,
	).Scan(&planID, &trial)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false
	}
	if trial {
		return "trial", true
	}
	return "pro", false
}

func (h *AuthHandler) getSubscriptionDetails(userID string) any {
	var id, planID, planName, status string
	var expiresAt time.Time
	var isTrial bool
	var priceUSD float64
	var durationDays int

	err := h.db.QueryRow(
		`SELECT s.id, s.plan_id, p.name, s.status, s.expires_at, s.is_trial, p.price_usd, p.duration_days
		 FROM subscriptions s JOIN plans p ON s.plan_id=p.id
		 WHERE s.user_id=? AND s.status='active' AND s.expires_at > CURRENT_TIMESTAMP
		 ORDER BY s.is_trial ASC LIMIT 1`,
		userID,
	).Scan(&id, &planID, &planName, &status, &expiresAt, &isTrial, &priceUSD, &durationDays)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	daysLeft := int(time.Until(expiresAt).Hours() / 24)
	return map[string]any{
		"id":     id,
		"plan":   map[string]any{"id": planID, "name": planName, "price_usd": priceUSD, "duration_days": durationDays},
		"status": status, "expires_at": expiresAt, "is_trial": isTrial, "days_left": daysLeft,
	}
}
