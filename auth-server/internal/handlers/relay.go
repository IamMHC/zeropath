package handlers

import (
	"database/sql"
	"net/http"

	"github.com/zeropath/auth-server/internal/services"
)

type RelayHandler struct {
	db      *sql.DB
	session *services.SessionService
}

func NewRelayHandler(db *sql.DB, session *services.SessionService) *RelayHandler {
	return &RelayHandler{db: db, session: session}
}

func (h *RelayHandler) ListServers(w http.ResponseWriter, r *http.Request) {
	rows, err := h.db.Query(
		`SELECT rs.id, rs.name, rs.ip, rs.port, rs.region, rs.city, rs.country, rs.lat, rs.lng,
		        COALESCE(m.avg_latency_ms,0), COALESCE(m.packet_loss_pct,0),
		        COALESCE(m.active_conns,0), COALESCE(m.bandwidth_mbps,0), COALESCE(m.cpu_pct,0)
		 FROM relay_servers rs
		 LEFT JOIN relay_metrics m ON m.relay_server_id=rs.id
		   AND m.recorded_at=(SELECT MAX(recorded_at) FROM relay_metrics WHERE relay_server_id=rs.id)
		 WHERE rs.is_active=1
		 ORDER BY rs.region`,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var servers []map[string]any
	for rows.Next() {
		var id, name, ip, region, city, country string
		var port, latency, activeConns int
		var lat, lng, loss, bw, cpu *float64
		rows.Scan(&id, &name, &ip, &port, &region, &city, &country, &lat, &lng,
			&latency, &loss, &activeConns, &bw, &cpu)

		servers = append(servers, map[string]any{
			"id": id, "name": name, "ip": ip, "port": port,
			"region": region, "city": city, "country": country,
			"lat": lat, "lng": lng,
			"metrics": map[string]any{
				"avg_latency_ms":     latency,
				"packet_loss_pct":    loss,
				"active_connections": activeConns,
				"bandwidth_mbps":     bw,
				"cpu_pct":            cpu,
				"load_pct":           activeConns / 100,
			},
		})
	}
	if servers == nil {
		servers = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, servers)
}

// VerifySession is the internal endpoint called by relay nodes during HANDSHAKE.
func (h *RelayHandler) VerifySession(w http.ResponseWriter, r *http.Request) {
	// verify relay secret
	relayID := r.Header.Get("X-Relay-Id")
	secret := r.Header.Get("X-Relay-Secret")
	if relayID == "" || secret == "" {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "missing relay credentials")
		return
	}

	var storedSecret string
	err := h.db.QueryRow("SELECT secret_key FROM relay_servers WHERE id=? AND is_active=1", relayID).Scan(&storedSecret)
	if err != nil || storedSecret != secret {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "invalid relay credentials")
		return
	}

	var req struct {
		RelayToken string `json:"relay_token"`
		HWIDHash   string `json:"hwid"`
		RelayID    string `json:"relay_id"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}

	userID, hwidHash, planType, err := h.session.ConsumeRelayToken(req.RelayToken, req.RelayID)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"valid": false, "reason": err.Error()})
		return
	}

	// HWID check for trial
	if planType == "trial" && req.HWIDHash != "" && hwidHash != "" && req.HWIDHash != hwidHash {
		writeJSON(w, http.StatusOK, map[string]any{"valid": false, "reason": "HWID_MISMATCH"})
		return
	}

	sessionID, _ := h.session.RecordRelaySessionID(userID, relayID)
	writeJSON(w, http.StatusOK, map[string]any{
		"valid":      true,
		"user_id":    userID,
		"plan_type":  planType,
		"session_id": sessionID,
	})
}

// Heartbeat is called by relay every 60s to confirm session validity.
func (h *RelayHandler) Heartbeat(w http.ResponseWriter, r *http.Request) {
	relayID := r.Header.Get("X-Relay-Id")
	secret := r.Header.Get("X-Relay-Secret")
	var storedSecret string
	h.db.QueryRow("SELECT secret_key FROM relay_servers WHERE id=?", relayID).Scan(&storedSecret)
	if storedSecret == "" || storedSecret != secret {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "invalid relay credentials")
		return
	}

	var req struct {
		SessionID string `json:"session_id"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}

	valid, reason, err := h.session.IsSessionValid(req.SessionID)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"valid": false, "reason": "SERVER_ERROR"})
		return
	}
	resp := map[string]any{"valid": valid}
	if !valid {
		resp["reason"] = reason
	}
	writeJSON(w, http.StatusOK, resp)
}

// IngestMetrics receives performance metrics from relay nodes.
func (h *RelayHandler) IngestMetrics(w http.ResponseWriter, r *http.Request) {
	relayID := r.Header.Get("X-Relay-Id")
	secret := r.Header.Get("X-Relay-Secret")
	var storedSecret string
	h.db.QueryRow("SELECT secret_key FROM relay_servers WHERE id=?", relayID).Scan(&storedSecret)
	if storedSecret == "" || storedSecret != secret {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "invalid relay credentials")
		return
	}

	var req struct {
		AvgLatencyMS  int     `json:"avg_latency_ms"`
		PacketLossPct float64 `json:"packet_loss_pct"`
		ActiveConns   int     `json:"active_connections"`
		BandwidthMbps float64 `json:"bandwidth_mbps"`
		CPUPct        float64 `json:"cpu_pct"`
	}
	if err := decode(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}

	h.db.Exec(
		`INSERT INTO relay_metrics(relay_server_id, avg_latency_ms, packet_loss_pct, active_conns, bandwidth_mbps, cpu_pct)
		 VALUES(?,?,?,?,?,?)`,
		relayID, req.AvgLatencyMS, req.PacketLossPct, req.ActiveConns, req.BandwidthMbps, req.CPUPct,
	)

	// prune old metrics (keep 24h)
	h.db.Exec(
		"DELETE FROM relay_metrics WHERE recorded_at < datetime('now','-24 hours')",
	)

	w.WriteHeader(http.StatusOK)
}

// SessionEnd is called by relay when a client disconnects.
func (h *RelayHandler) SessionEnd(w http.ResponseWriter, r *http.Request) {
	relayID := r.Header.Get("X-Relay-Id")
	secret := r.Header.Get("X-Relay-Secret")
	var storedSecret string
	h.db.QueryRow("SELECT secret_key FROM relay_servers WHERE id=?", relayID).Scan(&storedSecret)
	if storedSecret == "" || storedSecret != secret {
		writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "invalid relay credentials")
		return
	}

	var req struct {
		SessionID string `json:"session_id"`
		Reason    string `json:"reason"`
	}
	decode(r, &req)

	h.db.Exec(
		"UPDATE sessions SET is_active=0, disconnected_at=CURRENT_TIMESTAMP, disconnect_reason=? WHERE id=?",
		req.Reason, req.SessionID,
	)
	w.WriteHeader(http.StatusOK)
}

func (h *RelayHandler) ListGames(w http.ResponseWriter, r *http.Request) {
	rows, err := h.db.Query(
		"SELECT id, name, slug, COALESCE(icon_url,''), COALESCE(category,''), recommended_regions FROM games WHERE is_active=1 ORDER BY name",
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		return
	}
	defer rows.Close()

	var games []map[string]any
	for rows.Next() {
		var id, name, slug, iconURL, category, regions string
		rows.Scan(&id, &name, &slug, &iconURL, &category, &regions)
		games = append(games, map[string]any{
			"id": id, "name": name, "slug": slug,
			"icon_url": iconURL, "category": category,
			"recommended_regions": regions,
		})
	}
	if games == nil {
		games = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, games)
}

func (h *RelayHandler) GameServers(w http.ResponseWriter, r *http.Request, gameID string) {
	var regions string
	err := h.db.QueryRow("SELECT recommended_regions FROM games WHERE id=? AND is_active=1", gameID).Scan(&regions)
	if err != nil {
		if err == sql.ErrNoRows {
			writeError(w, http.StatusNotFound, "NOT_FOUND", "game not found")
		} else {
			writeError(w, http.StatusInternalServerError, "SERVER_ERROR", err.Error())
		}
		return
	}
	// return servers in recommended regions
	rows, _ := h.db.Query(
		`SELECT id, name, region FROM relay_servers
		 WHERE is_active=1 AND region IN (
		   SELECT value FROM json_each(?)
		 )`,
		regions,
	)
	defer rows.Close()

	var servers []map[string]any
	for rows.Next() {
		var id, name, region string
		rows.Scan(&id, &name, &region)
		servers = append(servers, map[string]any{
			"server_id": id, "server_name": name,
			"recommended_reason": "Optimized for this game region",
		})
	}
	if servers == nil {
		servers = []map[string]any{}
	}
	writeJSON(w, http.StatusOK, servers)
}
