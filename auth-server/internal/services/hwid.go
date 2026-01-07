package services

import (
	"database/sql"
	"errors"
)

var ErrHWIDBound = errors.New("HWID_ALREADY_BOUND")

type HWIDService struct {
	db *sql.DB
}

func NewHWIDService(db *sql.DB) *HWIDService {
	return &HWIDService{db: db}
}

// GetTrialBinding returns the bound HWID hash for a trial user, or "" if none.
func (s *HWIDService) GetTrialBinding(userID string) (string, error) {
	var hash string
	err := s.db.QueryRow(
		"SELECT hwid_hash FROM hwid_bindings WHERE user_id=? AND is_trial=1",
		userID,
	).Scan(&hash)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return hash, err
}

// BindTrial binds a HWID to a trial user. Returns ErrHWIDBound if already bound.
func (s *HWIDService) BindTrial(userID, hwidHash string) error {
	existing, err := s.GetTrialBinding(userID)
	if err != nil {
		return err
	}
	if existing != "" {
		if existing == hwidHash {
			return nil // already bound to same device, ok
		}
		return ErrHWIDBound
	}
	_, err = s.db.Exec(
		"INSERT INTO hwid_bindings(user_id, hwid_hash, is_trial) VALUES(?,?,1)",
		userID, hwidHash,
	)
	return err
}

// ResetTrialBinding removes the trial HWID binding (admin action).
func (s *HWIDService) ResetTrialBinding(userID string) error {
	_, err := s.db.Exec(
		"DELETE FROM hwid_bindings WHERE user_id=? AND is_trial=1",
		userID,
	)
	return err
}

// VerifyTrialHWID checks if a HWID matches the bound trial HWID.
// Returns (true, nil) if matches or no binding yet.
// Returns (false, nil) if mismatch.
func (s *HWIDService) VerifyTrialHWID(userID, hwidHash string) (bool, error) {
	bound, err := s.GetTrialBinding(userID)
	if err != nil {
		return false, err
	}
	if bound == "" {
		return true, nil // not bound yet — will be bound on login
	}
	return bound == hwidHash, nil
}
