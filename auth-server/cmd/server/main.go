package main

import (
	"flag"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/go-chi/chi/v5"
	chimiddleware "github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/cors"

	zpdb "github.com/zeropath/auth-server/internal/db"
	"github.com/zeropath/auth-server/internal/handlers"
	"github.com/zeropath/auth-server/internal/middleware"
	"github.com/zeropath/auth-server/internal/services"
)

func main() {
	dbPath := flag.String("db", "zeropath.db", "SQLite database path")
	port := flag.String("port", "8080", "HTTP listen port")
	jwtSecret := flag.String("jwt-secret", os.Getenv("JWT_SECRET"), "JWT signing secret")
	flag.Parse()

	if *jwtSecret == "" {
		log.Fatal("JWT_SECRET environment variable or --jwt-secret flag required")
	}

	db, err := zpdb.Open(*dbPath)
	if err != nil {
		log.Fatalf("open database: %v", err)
	}
	defer db.Close()

	// services
	authSvc := services.NewAuthService(db, *jwtSecret)
	hwidSvc := services.NewHWIDService(db)
	sessSvc := services.NewSessionService(db, authSvc)

	// handlers
	authH := handlers.NewAuthHandler(db, authSvc, hwidSvc, sessSvc)
	sessH := handlers.NewSessionHandler(db, sessSvc)
	relayH := handlers.NewRelayHandler(db, sessSvc)
	subH := handlers.NewSubscriptionHandler(db)
	affH := handlers.NewAffiliateHandler(db)
	adminH := handlers.NewAdminHandler(db, authSvc)

	r := chi.NewRouter()
	r.Use(chimiddleware.Logger)
	r.Use(chimiddleware.Recoverer)
	r.Use(chimiddleware.Timeout(30 * time.Second))
	r.Use(cors.Handler(cors.Options{
		AllowedOrigins:   []string{"tauri://localhost", "http://localhost:*"},
		AllowedMethods:   []string{"GET", "POST", "PUT", "DELETE", "OPTIONS"},
		AllowedHeaders:   []string{"Accept", "Authorization", "Content-Type"},
		AllowCredentials: true,
	}))

	r.Get("/health", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte(`{"status":"ok"}`))
	})

	// auth
	r.Post("/auth/register", authH.Register)
	r.Post("/auth/login", authH.Login)
	r.Post("/auth/refresh", authH.Refresh)
	r.With(middleware.Auth(authSvc)).Post("/auth/logout", authH.Logout)
	r.With(middleware.Auth(authSvc)).Get("/auth/me", authH.Me)

	// session
	r.With(middleware.Auth(authSvc)).Post("/session/connect", sessH.Connect)
	r.With(middleware.Auth(authSvc)).Post("/session/disconnect", sessH.Disconnect)
	r.With(middleware.Auth(authSvc)).Get("/session/status", sessH.Status)

	// servers + games (public)
	r.Get("/servers", relayH.ListServers)
	r.Get("/games", relayH.ListGames)
	r.Get("/games/{id}/servers", func(w http.ResponseWriter, r *http.Request) {
		relayH.GameServers(w, r, chi.URLParam(r, "id"))
	})

	// subscriptions
	r.Get("/plans", subH.ListPlans)
	r.With(middleware.Auth(authSvc)).Post("/subscriptions", subH.Subscribe)
	r.With(middleware.Auth(authSvc)).Post("/trial/activate", subH.ActivateTrial)
	r.With(middleware.Auth(authSvc)).Get("/trial/status", subH.TrialStatus)

	// affiliate
	r.With(middleware.Auth(authSvc)).Post("/affiliate/register", affH.Register)
	r.With(middleware.Auth(authSvc)).Get("/affiliate/stats", affH.Stats)
	r.With(middleware.Auth(authSvc)).Get("/affiliate/referrals", affH.Referrals)

	// admin
	r.With(middleware.Auth(authSvc), middleware.AdminOnly).Group(func(r chi.Router) {
		r.Get("/admin/users", adminH.ListUsers)
		r.Put("/admin/users/{id}", adminH.UpdateUser)
		r.Delete("/admin/users/{id}", adminH.DeleteUser)
		r.Get("/admin/stats", adminH.Stats)

		r.Post("/admin/servers", adminH.AddServer)
		r.Put("/admin/servers/{id}", adminH.UpdateServer)

		r.Get("/admin/metrics", adminH.AdminMetrics)

		r.Post("/admin/discount-codes", adminH.CreateDiscountCode)
		r.Get("/admin/discount-codes", adminH.ListDiscountCodes)
		r.Delete("/admin/discount-codes/{id}", adminH.DeleteDiscountCode)

		r.Post("/admin/games", adminH.AddGame)
		r.Put("/admin/games/{id}", adminH.UpdateGame)

		r.Get("/admin/affiliates", adminH.ListAffiliates)
		r.Put("/admin/affiliates/{id}", adminH.UpdateAffiliate)
	})

	// internal (relay → auth)
	r.Post("/internal/verify-session", relayH.VerifySession)
	r.Post("/internal/heartbeat", relayH.Heartbeat)
	r.Post("/internal/metrics", relayH.IngestMetrics)
	r.Post("/internal/session-end", relayH.SessionEnd)

	log.Printf("ZeroPath Auth Server listening on :%s", *port)
	if err := http.ListenAndServe(":"+*port, r); err != nil {
		log.Fatal(err)
	}
}
