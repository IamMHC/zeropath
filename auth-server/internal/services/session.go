package services

import (
	"database/sql"
	"errors"
	"time"

	"github.com/google/uuid"
)

var ErrSessionNotFound = errors.New("SESSION_NOT_FOUND")

type SessionService struct {
	db   *sql.DB
	auth *AuthService
}

func NewSessionService(db *sql.DB, auth *AuthService) *SessionService {
	return &SessionService{db: db, auth: auth}
}

// KickExistingSessions revokes all active JTIs for a user and marks sessions as kicked.
// Called before issuing a new token to enforce single-session on trial accounts.
func (s *SessionService) KickExistingSessions(userID, reason string) error {
	rows, err := s.db.Query(
		"SELECT jwt_jti FROM sessions WHERE user_id=? AND is_active=1",
		userID,
	)
	if err != nil {
		return err
	}
	defer rows.Close()

	var jtis []string
	for rows.Next() {
		var jti string
		if err := rows.Scan(&jti); err != nil {
			continue
		}
		jtis = append(jtis, jti)
	}

	for _, jti := range jtis {
		s.auth.RevokeJTI(jti, reason)
	}

	_, err = s.db.Exec(
		"UPDATE sessions SET is_active=0, disconnected_at=CURRENT_TIMESTAMP, disconnect_reason=? WHERE user_id=? AND is_active=1",
		reason, userID,
	)
	return err
}

// RegisterSession records a new login session.
func (s *SessionService) RegisterSession(userID, jti, hwidHash, clientIP string) error {
	_, err := s.db.Exec(
		"INSERT INTO sessions(user_id, jwt_jti, hwid_hash, client_ip) VALUES(?,?,?,?)",
		userID, jti, hwidHash, clientIP,
	)
	return err
}

// ActivateVPNSession links a session to a relay server.
func (s *SessionService) ActivateVPNSession(userID, jti, relayServerID, clientVersion string) error {
	_, err := s.db.Exec(
		`UPDATE sessions SET relay_server_id=?, client_version=?, connected_at=CURRENT_TIMESTAMP
		 WHERE user_id=? AND jwt_jti=? AND is_active=1`,
		relayServerID, clientVersion, userID, jti,
	)
	return err
}

// DeactivateSession marks a session disconnected.
func (s *SessionService) DeactivateSession(userID, jti, reason string) error {
	_, err := s.db.Exec(
		`UPDATE sessions SET is_active=0, disconnected_at=CURRENT_TIMESTAMP, disconnect_reason=?
		 WHERE user_id=? AND jwt_jti=?`,
		reason, userID, jti,
	)
	return err
}

// CreateRelayToken generates a single-use relay_token for connecting to a relay.
func (s *SessionService) CreateRelayToken(userID, hwidHash, serverID string) (string, time.Time, error) {
	token, err := GenerateRelayToken()
	if err != nil {
		return "", time.Time{}, err
	}
	expires := time.Now().Add(5 * time.Minute)
	_, err = s.db.Exec(
		"INSERT INTO relay_tokens(token, user_id, hwid_hash, server_id, expires_at) VALUES(?,?,?,?,?)",
		token, userID, hwidHash, serverID, expires,
	)
	return token, expires, err
}

// ConsumeRelayToken validates and marks a relay_token as used.
// Returns (userID, hwidHash, planType) or error.
func (s *SessionService) ConsumeRelayToken(token, relayID string) (userID, hwidHash, planType string, err error) {
	var serverID string
	var expiresAt time.Time
	var isUsed bool

	err = s.db.QueryRow(
		"SELECT user_id, hwid_hash, server_id, expires_at, is_used FROM relay_tokens WHERE token=?",
		token,
	).Scan(&userID, &hwidHash, &serverID, &expiresAt, &isUsed)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", "", errors.New("TOKEN_INVALID")
	}
	if err != nil {
		return "", "", "", err
	}
	if isUsed {
		return "", "", "", errors.New("TOKEN_USED")
	}
	if time.Now().After(expiresAt) {
		return "", "", "", errors.New("TOKEN_EXPIRED")
	}

	// mark used
	s.db.Exec("UPDATE relay_tokens SET is_used=1, used_at=CURRENT_TIMESTAMP WHERE token=?", token)

	// get plan type
	planType = s.getUserPlanType(userID)
	return userID, hwidHash, planType, nil
}

func (s *SessionService) getUserPlanType(userID string) string {
	var planID string
	err := s.db.QueryRow(
		`SELECT plan_id FROM subscriptions
		 WHERE user_id=? AND status='active' AND expires_at > CURRENT_TIMESTAMP
		 ORDER BY is_trial ASC LIMIT 1`,
		userID,
	).Scan(&planID)
	if errors.Is(err, sql.ErrNoRows) {
		return "none"
	}
	if planID == "plan_trial" {
		return "trial"
	}
	return "pro"
}

// IsSessionValid checks if a session is still active (for relay heartbeat).
func (s *SessionService) IsSessionValid(sessionID string) (bool, string, error) {
	var isActive bool
	var reason string
	err := s.db.QueryRow(
		"SELECT is_active, COALESCE(disconnect_reason,'') FROM sessions WHERE id=?",
		sessionID,
	).Scan(&isActive, &reason)
	if errors.Is(err, sql.ErrNoRows) {
		return false, "SESSION_NOT_FOUND", nil
	}
	return isActive, reason, err
}

// RecordRelaySessionID updates session with a relay-side session ID.
func (s *SessionService) RecordRelaySessionID(userID, relayServerID string) (string, error) {
	sessionID := uuid.New().String()
	_, err := s.db.Exec(
		`UPDATE sessions SET relay_server_id=?, id=?
		 WHERE user_id=? AND is_active=1 ORDER BY connected_at DESC LIMIT 1`,
		relayServerID, sessionID, userID,
	)
	return sessionID, err
}
