package handlers

import (
	"encoding/json"
	"net/http"

	"github.com/zeropath/auth-server/internal/middleware"
	"github.com/zeropath/auth-server/internal/services"
)

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, code, msg string) {
	writeJSON(w, status, map[string]string{"error": code, "message": msg})
}

func decode(r *http.Request, v any) error {
	return json.NewDecoder(r.Body).Decode(v)
}

func claimsFromCtx(r *http.Request) *services.Claims {
	c, _ := r.Context().Value(middleware.ClaimsKey).(*services.Claims)
	return c
}
