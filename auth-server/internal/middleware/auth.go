package middleware

import (
	"context"
	"net/http"
	"strings"

	"github.com/zeropath/auth-server/internal/services"
)

type contextKey string

const ClaimsKey contextKey = "claims"

func Auth(authSvc *services.AuthService) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			bearer := r.Header.Get("Authorization")
			if !strings.HasPrefix(bearer, "Bearer ") {
				writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "UNAUTHORIZED", "message": "missing token"})
				return
			}
			claims, err := authSvc.ValidateToken(strings.TrimPrefix(bearer, "Bearer "))
			if err != nil {
				writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "UNAUTHORIZED", "message": err.Error()})
				return
			}
			if claims.Role == "refresh" {
				writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "UNAUTHORIZED", "message": "use access token"})
				return
			}
			ctx := context.WithValue(r.Context(), ClaimsKey, claims)
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}

func AdminOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		claims, ok := r.Context().Value(ClaimsKey).(*services.Claims)
		if !ok || claims.Role != "admin" {
			writeJSON(w, http.StatusForbidden, map[string]string{"error": "FORBIDDEN", "message": "admin role required"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

func RelayAuth(db interface{ QueryRow(string, ...any) interface{ Scan(...any) error } }) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			next.ServeHTTP(w, r)
		})
	}
}
