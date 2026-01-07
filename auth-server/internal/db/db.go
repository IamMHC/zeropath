package db

import (
	"database/sql"
	"fmt"

	_ "modernc.org/sqlite"
)

func Open(path string) (*sql.DB, error) {
	db, err := sql.Open("sqlite", path+"?_journal_mode=WAL&_foreign_keys=on&_busy_timeout=5000")
	if err != nil {
		return nil, fmt.Errorf("open db: %w", err)
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)
	if err := migrate(db); err != nil {
		return nil, fmt.Errorf("migrate: %w", err)
	}
	return db, nil
}

func migrate(db *sql.DB) error {
	for i, m := range migrations {
		if _, err := db.Exec(m); err != nil {
			return fmt.Errorf("migration %d: %w", i, err)
		}
	}
	return nil
}

var migrations = []string{
	`CREATE TABLE IF NOT EXISTS users (
		id         TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		email      TEXT UNIQUE NOT NULL,
		password   TEXT NOT NULL,
		role       TEXT NOT NULL DEFAULT 'user',
		is_banned  INTEGER DEFAULT 0,
		created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
		updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,
	`CREATE INDEX IF NOT EXISTS idx_users_email ON users(email)`,

	`CREATE TABLE IF NOT EXISTS hwid_bindings (
		id         TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		user_id    TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
		hwid_hash  TEXT NOT NULL,
		bound_at   DATETIME DEFAULT CURRENT_TIMESTAMP,
		is_trial   INTEGER DEFAULT 0,
		UNIQUE(user_id, is_trial)
	)`,

	`CREATE TABLE IF NOT EXISTS plans (
		id            TEXT PRIMARY KEY,
		name          TEXT NOT NULL,
		price_usd     REAL NOT NULL,
		duration_days INTEGER NOT NULL,
		max_devices   INTEGER DEFAULT 1,
		features      TEXT DEFAULT '[]',
		is_active     INTEGER DEFAULT 1,
		is_trial      INTEGER DEFAULT 0,
		sort_order    INTEGER DEFAULT 0,
		created_at    DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,

	`INSERT OR IGNORE INTO plans VALUES
		('plan_trial',         '7-Day Trial',     0.00,   7, 1, '["2 paths","all regions","full tunnel"]',                                                             1, 1, 0, CURRENT_TIMESTAMP),
		('plan_pro_monthly',   'Pro Monthly',      9.99,  30, 0, '["4 paths","all regions","full tunnel","app tunnel","priority routing"]',                            1, 0, 1, CURRENT_TIMESTAMP),
		('plan_pro_quarterly', 'Pro Quarterly',   24.99,  90, 0, '["4 paths","all regions","full tunnel","app tunnel","priority routing"]',                            1, 0, 2, CURRENT_TIMESTAMP),
		('plan_pro_annual',    'Pro Annual',      79.99, 365, 0, '["4 paths","all regions","full tunnel","app tunnel","priority routing","dedicated support"]',        1, 0, 3, CURRENT_TIMESTAMP)`,

	`CREATE TABLE IF NOT EXISTS subscriptions (
		id               TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		user_id          TEXT NOT NULL REFERENCES users(id),
		plan_id          TEXT NOT NULL REFERENCES plans(id),
		status           TEXT NOT NULL DEFAULT 'active',
		starts_at        DATETIME NOT NULL,
		expires_at       DATETIME NOT NULL,
		is_trial         INTEGER DEFAULT 0,
		discount_code_id TEXT REFERENCES discount_codes(id),
		affiliate_id     TEXT REFERENCES affiliates(id),
		created_at       DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,
	`CREATE INDEX IF NOT EXISTS idx_sub_user    ON subscriptions(user_id, status)`,
	`CREATE INDEX IF NOT EXISTS idx_sub_expires ON subscriptions(expires_at, status)`,

	`CREATE TABLE IF NOT EXISTS relay_tokens (
		token      TEXT PRIMARY KEY,
		user_id    TEXT NOT NULL REFERENCES users(id),
		hwid_hash  TEXT NOT NULL,
		server_id  TEXT NOT NULL REFERENCES relay_servers(id),
		created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
		expires_at DATETIME NOT NULL,
		used_at    DATETIME,
		is_used    INTEGER DEFAULT 0
	)`,
	`CREATE INDEX IF NOT EXISTS idx_relay_token_exp ON relay_tokens(expires_at, is_used)`,

	`CREATE TABLE IF NOT EXISTS sessions (
		id               TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		user_id          TEXT NOT NULL REFERENCES users(id),
		jwt_jti          TEXT NOT NULL UNIQUE,
		hwid_hash        TEXT,
		relay_server_id  TEXT REFERENCES relay_servers(id),
		client_ip        TEXT,
		client_version   TEXT,
		connected_at     DATETIME DEFAULT CURRENT_TIMESTAMP,
		last_seen_at     DATETIME DEFAULT CURRENT_TIMESTAMP,
		disconnected_at  DATETIME,
		is_active        INTEGER DEFAULT 1,
		disconnect_reason TEXT
	)`,
	`CREATE INDEX IF NOT EXISTS idx_sess_user ON sessions(user_id, is_active)`,
	`CREATE INDEX IF NOT EXISTS idx_sess_jti  ON sessions(jwt_jti)`,

	`CREATE TABLE IF NOT EXISTS revoked_jtis (
		jti        TEXT PRIMARY KEY,
		revoked_at DATETIME DEFAULT CURRENT_TIMESTAMP,
		reason     TEXT
	)`,

	`CREATE TABLE IF NOT EXISTS relay_servers (
		id         TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		name       TEXT NOT NULL,
		ip         TEXT NOT NULL,
		port       INTEGER NOT NULL DEFAULT 7777,
		region     TEXT NOT NULL,
		city       TEXT NOT NULL,
		country    TEXT NOT NULL,
		lat        REAL,
		lng        REAL,
		secret_key TEXT NOT NULL,
		is_active  INTEGER DEFAULT 1,
		created_at DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,

	`CREATE TABLE IF NOT EXISTS relay_metrics (
		id              INTEGER PRIMARY KEY AUTOINCREMENT,
		relay_server_id TEXT NOT NULL REFERENCES relay_servers(id),
		recorded_at     DATETIME DEFAULT CURRENT_TIMESTAMP,
		avg_latency_ms  INTEGER,
		packet_loss_pct REAL,
		active_conns    INTEGER,
		bandwidth_mbps  REAL,
		cpu_pct         REAL
	)`,
	`CREATE INDEX IF NOT EXISTS idx_metrics_server_time ON relay_metrics(relay_server_id, recorded_at DESC)`,

	`CREATE TABLE IF NOT EXISTS games (
		id                  TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		name                TEXT NOT NULL,
		slug                TEXT UNIQUE NOT NULL,
		icon_url            TEXT,
		category            TEXT,
		server_ip_ranges    TEXT DEFAULT '[]',
		recommended_regions TEXT DEFAULT '[]',
		is_active           INTEGER DEFAULT 1,
		created_at          DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,

	`CREATE TABLE IF NOT EXISTS discount_codes (
		id         TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		code       TEXT UNIQUE NOT NULL COLLATE NOCASE,
		type       TEXT NOT NULL,
		value      REAL NOT NULL,
		max_uses   INTEGER,
		used_count INTEGER DEFAULT 0,
		plan_ids   TEXT,
		expires_at DATETIME,
		is_active  INTEGER DEFAULT 1,
		created_at DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,
	`CREATE INDEX IF NOT EXISTS idx_code_lookup ON discount_codes(code, is_active)`,

	`CREATE TABLE IF NOT EXISTS affiliates (
		id            TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		user_id       TEXT NOT NULL UNIQUE REFERENCES users(id),
		referral_code TEXT UNIQUE NOT NULL COLLATE NOCASE,
		commission_pct REAL DEFAULT 20.0,
		total_earned  REAL DEFAULT 0.0,
		total_paid    REAL DEFAULT 0.0,
		is_active     INTEGER DEFAULT 1,
		created_at    DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,
	`CREATE INDEX IF NOT EXISTS idx_aff_code ON affiliates(referral_code)`,

	`CREATE TABLE IF NOT EXISTS referrals (
		id               TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
		affiliate_id     TEXT NOT NULL REFERENCES affiliates(id),
		referred_user_id TEXT NOT NULL UNIQUE REFERENCES users(id),
		subscription_id  TEXT REFERENCES subscriptions(id),
		commission_amt   REAL,
		status           TEXT DEFAULT 'pending',
		created_at       DATETIME DEFAULT CURRENT_TIMESTAMP
	)`,
	`CREATE INDEX IF NOT EXISTS idx_ref_affiliate ON referrals(affiliate_id, status)`,
}
