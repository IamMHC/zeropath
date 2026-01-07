package handlers

import (
	"database/sql"
	"errors"
	"net/http"

	"github.com/zeropath/auth-server/internal/services"
)

type SessionHandler struct {
	db      *sql.DB
	session *services.SessionService
}

func NewSessionHandler(db *sql.DB, session *services.SessionService) *SessionHandler {
	return &SessionHandler{db: db, session: session}
}

func (h *SessionHandler) Connect(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	var req struct {
		ServerID      string `json:"server_id"`
		HWID          string `json:"hwid"`
		ClientVersion string `json:"client_version"`
	}
	if err := decode(r, &req); err != nil || req.ServerID == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "server_id required")
		return
	}

	// verify server exists and is active
	var serverIP string
	var serverPort int
	err := h.db.QueryRow(
		"SELECT ip, port FROM relay_servers WHERE id=? AND is_active=1",
		req.ServerID,
	).Scan(&serverIP, &serverPort)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "SERVER_NOT_FOUND", "relay server not found or inactive")
		return
	}

	// verify active subscription (admins bypass)
	if claims.Role != "admin" && (claims.Plan == "none" || claims.Plan == "") {
		writeError(w, http.StatusForbidden, "NO_SUBSCRIPTION", "active subscription required")
		return
	}

	token, expiresAt, err := h.session.CreateRelayToken(claims.Subject, req.HWID, req.ServerID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}

	h.session.ActivateVPNSession(claims.Subject, claims.ID, req.ServerID, req.ClientVersion)

	writeJSON(w, http.StatusOK, map[string]any{
		"relay_token": token,
		"server_ip":   serverIP,
		"port":        serverPort,
		"expires_at":  expiresAt,
	})
}

func (h *SessionHandler) Disconnect(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	h.session.DeactivateSession(claims.Subject, claims.ID, "client_disconnect")
	w.WriteHeader(http.StatusOK)
}

func (h *SessionHandler) Status(w http.ResponseWriter, r *http.Request) {
	claims := claimsFromCtx(r)
	var serverID, serverName, serverCity string
	var connectedAt string
	var isActive bool

	err := h.db.QueryRow(
		`SELECT s.is_active, s.connected_at, COALESCE(r.id,''), COALESCE(r.name,''), COALESCE(r.city,'')
		 FROM sessions s LEFT JOIN relay_servers r ON s.relay_server_id=r.id
		 WHERE s.user_id=? AND s.jwt_jti=?`,
		claims.Subject, claims.ID,
	).Scan(&isActive, &connectedAt, &serverID, &serverName, &serverCity)
	if errors.Is(err, sql.ErrNoRows) {
		writeJSON(w, http.StatusOK, map[string]any{"connected": false})
		return
	}

	resp := map[string]any{"connected": isActive}
	if isActive && serverID != "" {
		resp["server"] = map[string]string{"id": serverID, "name": serverName, "city": serverCity}
		resp["connected_at"] = connectedAt
	}
	writeJSON(w, http.StatusOK, resp)
}
