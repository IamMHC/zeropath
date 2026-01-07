package services

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
	"golang.org/x/crypto/bcrypt"
)

var (
	ErrInvalidCredentials = errors.New("INVALID_CREDENTIALS")
	ErrAccountBanned      = errors.New("ACCOUNT_BANNED")
	ErrHWIDMismatch       = errors.New("HWID_MISMATCH")
	ErrSubscriptionExpired = errors.New("SUBSCRIPTION_EXPIRED")
	ErrTrialAlreadyUsed   = errors.New("TRIAL_ALREADY_USED")
	ErrTokenRevoked       = errors.New("TOKEN_REVOKED")
)

type Claims struct {
	jwt.RegisteredClaims
	Role string `json:"role"`
	Plan string `json:"plan"`
}

type AuthService struct {
	db         *sql.DB
	jwtSecret  []byte
	accessTTL  time.Duration
	refreshTTL time.Duration
}

func NewAuthService(db *sql.DB, jwtSecret string) *AuthService {
	return &AuthService{
		db:         db,
		jwtSecret:  []byte(jwtSecret),
		accessTTL:  24 * time.Hour,
		refreshTTL: 30 * 24 * time.Hour,
	}
}

func (s *AuthService) HashPassword(password string) (string, error) {
	b, err := bcrypt.GenerateFromPassword([]byte(password), 12)
	return string(b), err
}

func (s *AuthService) CheckPassword(hash, password string) bool {
	return bcrypt.CompareHashAndPassword([]byte(hash), []byte(password)) == nil
}

func (s *AuthService) IssueAccessToken(userID, role, plan string) (string, string, error) {
	jti := uuid.New().String()
	claims := Claims{
		RegisteredClaims: jwt.RegisteredClaims{
			Subject:   userID,
			ID:        jti,
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(s.accessTTL)),
		},
		Role: role,
		Plan: plan,
	}
	token := jwt.NewWithClaims(jwt.SigningMethodHS256, claims)
	signed, err := token.SignedString(s.jwtSecret)
	return signed, jti, err
}

func (s *AuthService) IssueRefreshToken(userID string) (string, error) {
	claims := Claims{
		RegisteredClaims: jwt.RegisteredClaims{
			Subject:   userID,
			ID:        uuid.New().String(),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(s.refreshTTL)),
		},
		Role: "refresh",
	}
	token := jwt.NewWithClaims(jwt.SigningMethodHS256, claims)
	return token.SignedString(s.jwtSecret)
}

func (s *AuthService) ValidateToken(tokenStr string) (*Claims, error) {
	token, err := jwt.ParseWithClaims(tokenStr, &Claims{}, func(t *jwt.Token) (interface{}, error) {
		if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
			return nil, fmt.Errorf("unexpected signing method")
		}
		return s.jwtSecret, nil
	})
	if err != nil {
		return nil, err
	}
	claims, ok := token.Claims.(*Claims)
	if !ok || !token.Valid {
		return nil, ErrInvalidCredentials
	}

	// check revocation
	var cnt int
	s.db.QueryRow("SELECT COUNT(*) FROM revoked_jtis WHERE jti=?", claims.ID).Scan(&cnt)
	if cnt > 0 {
		return nil, ErrTokenRevoked
	}
	return claims, nil
}

func (s *AuthService) RevokeJTI(jti, reason string) error {
	_, err := s.db.Exec("INSERT OR IGNORE INTO revoked_jtis(jti,reason) VALUES(?,?)", jti, reason)
	return err
}

func (s *AuthService) IsJTIRevoked(jti string) bool {
	var cnt int
	s.db.QueryRow("SELECT COUNT(*) FROM revoked_jtis WHERE jti=?", jti).Scan(&cnt)
	return cnt > 0
}

func GenerateRelayToken() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}
