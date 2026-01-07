# ZeroPath — Database Schema (SQLite)

File: `auth-server/zeropath.db`

---

## Tables

### users
Core user accounts.
```sql
CREATE TABLE users (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  email       TEXT UNIQUE NOT NULL,
  password    TEXT NOT NULL,                -- bcrypt hash (cost 12)
  role        TEXT NOT NULL DEFAULT 'user', -- 'user' | 'admin'
  is_banned   BOOLEAN DEFAULT false,
  created_at  DATETIME DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_users_email ON users(email);
```

### hwid_bindings
Hardware ID bindings. Trial accounts get one locked binding; paid don't use this.
```sql
CREATE TABLE hwid_bindings (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  hwid_hash   TEXT NOT NULL,               -- SHA-256 hex of hardware fingerprint
  bound_at    DATETIME DEFAULT CURRENT_TIMESTAMP,
  is_trial    BOOLEAN DEFAULT false,
  UNIQUE(user_id, is_trial)                -- max one trial HWID per user
);
CREATE INDEX idx_hwid_user ON hwid_bindings(user_id);
```

### plans
Subscription plans (admin managed).
```sql
CREATE TABLE plans (
  id            TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  name          TEXT NOT NULL,
  price_usd     REAL NOT NULL,
  duration_days INTEGER NOT NULL,
  max_devices   INTEGER DEFAULT 1,          -- ignored for paid plans (unlimited)
  features      TEXT DEFAULT '[]',          -- JSON array of strings
  is_active     BOOLEAN DEFAULT true,
  is_trial      BOOLEAN DEFAULT false,
  sort_order    INTEGER DEFAULT 0,
  created_at    DATETIME DEFAULT CURRENT_TIMESTAMP
);
```

Seed data:
```sql
INSERT INTO plans VALUES
  ('plan_trial',        '7-Day Trial',    0.00,  7, 1, '["2 paths","all regions","full tunnel"]', true, true,  0, CURRENT_TIMESTAMP),
  ('plan_pro_monthly',  'Pro Monthly',    9.99, 30, 0, '["4 paths","all regions","full tunnel","app tunnel","priority routing"]', true, false, 1, CURRENT_TIMESTAMP),
  ('plan_pro_quarterly','Pro Quarterly', 24.99, 90, 0, '["4 paths","all regions","full tunnel","app tunnel","priority routing"]', true, false, 2, CURRENT_TIMESTAMP),
  ('plan_pro_annual',   'Pro Annual',    79.99,365, 0, '["4 paths","all regions","full tunnel","app tunnel","priority routing","dedicated support"]', true, false, 3, CURRENT_TIMESTAMP);
```

### subscriptions
User subscription records.
```sql
CREATE TABLE subscriptions (
  id               TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  user_id          TEXT NOT NULL REFERENCES users(id),
  plan_id          TEXT NOT NULL REFERENCES plans(id),
  status           TEXT NOT NULL DEFAULT 'active',  -- 'active' | 'expired' | 'cancelled'
  starts_at        DATETIME NOT NULL,
  expires_at       DATETIME NOT NULL,
  is_trial         BOOLEAN DEFAULT false,
  discount_code_id TEXT REFERENCES discount_codes(id),
  affiliate_id     TEXT REFERENCES affiliates(id),
  created_at       DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_sub_user ON subscriptions(user_id, status);
CREATE INDEX idx_sub_expires ON subscriptions(expires_at, status);
```

### relay_tokens
Short-lived single-use tokens for connecting to relay nodes.
```sql
CREATE TABLE relay_tokens (
  token       TEXT PRIMARY KEY,              -- random opaque string
  user_id     TEXT NOT NULL REFERENCES users(id),
  hwid_hash   TEXT NOT NULL,
  server_id   TEXT NOT NULL REFERENCES relay_servers(id),
  created_at  DATETIME DEFAULT CURRENT_TIMESTAMP,
  expires_at  DATETIME NOT NULL,
  used_at     DATETIME,
  is_used     BOOLEAN DEFAULT false
);
CREATE INDEX idx_relay_token_exp ON relay_tokens(expires_at, is_used);
```

### sessions
Active and historical VPN sessions.
```sql
CREATE TABLE sessions (
  id              TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  user_id         TEXT NOT NULL REFERENCES users(id),
  jwt_jti         TEXT NOT NULL UNIQUE,      -- JWT ID for revocation lookup
  hwid_hash       TEXT,
  relay_server_id TEXT REFERENCES relay_servers(id),
  client_ip       TEXT,
  client_version  TEXT,
  connected_at    DATETIME DEFAULT CURRENT_TIMESTAMP,
  last_seen_at    DATETIME DEFAULT CURRENT_TIMESTAMP,
  disconnected_at DATETIME,
  is_active       BOOLEAN DEFAULT true,
  disconnect_reason TEXT
);
CREATE INDEX idx_sess_user ON sessions(user_id, is_active);
CREATE INDEX idx_sess_jti  ON sessions(jwt_jti);
```

### revoked_jtis
JWT IDs that have been revoked (kicked sessions).
```sql
CREATE TABLE revoked_jtis (
  jti         TEXT PRIMARY KEY,
  revoked_at  DATETIME DEFAULT CURRENT_TIMESTAMP,
  reason      TEXT
);
```

### relay_servers
Registry of relay nodes.
```sql
CREATE TABLE relay_servers (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  name        TEXT NOT NULL,
  ip          TEXT NOT NULL,
  port        INTEGER NOT NULL DEFAULT 7777,
  region      TEXT NOT NULL,  -- 'us-east'|'us-west'|'eu-west'|'ap-sg'|'ap-jp'|'sa-br'
  city        TEXT NOT NULL,
  country     TEXT NOT NULL,  -- ISO 3166-1 alpha-2
  lat         REAL,
  lng         REAL,
  secret_key  TEXT NOT NULL,  -- per-relay HMAC secret for /internal/* auth
  is_active   BOOLEAN DEFAULT true,
  created_at  DATETIME DEFAULT CURRENT_TIMESTAMP
);
```

### relay_metrics
Time-series metrics from relay nodes (kept 24h, then pruned).
```sql
CREATE TABLE relay_metrics (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  relay_server_id TEXT NOT NULL REFERENCES relay_servers(id),
  recorded_at     DATETIME DEFAULT CURRENT_TIMESTAMP,
  avg_latency_ms  INTEGER,
  packet_loss_pct REAL,
  active_conns    INTEGER,
  bandwidth_mbps  REAL,
  cpu_pct         REAL
);
CREATE INDEX idx_metrics_server_time ON relay_metrics(relay_server_id, recorded_at DESC);
```

### games
Game catalog (admin managed).
```sql
CREATE TABLE games (
  id                  TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  name                TEXT NOT NULL,
  slug                TEXT UNIQUE NOT NULL,
  icon_url            TEXT,
  category            TEXT,  -- 'fps'|'moba'|'mmorpg'|'battle-royale'|'sports'|'other'
  server_ip_ranges    TEXT DEFAULT '[]',   -- JSON: ["1.2.3.0/24"]
  recommended_regions TEXT DEFAULT '[]',   -- JSON: ["us-east","eu-west"]
  is_active           BOOLEAN DEFAULT true,
  created_at          DATETIME DEFAULT CURRENT_TIMESTAMP
);
```

### discount_codes
Promotional discount codes.
```sql
CREATE TABLE discount_codes (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  code        TEXT UNIQUE NOT NULL COLLATE NOCASE,
  type        TEXT NOT NULL,    -- 'percentage' | 'fixed'
  value       REAL NOT NULL,    -- 20.0 = 20% or $20 off
  max_uses    INTEGER,          -- NULL = unlimited
  used_count  INTEGER DEFAULT 0,
  plan_ids    TEXT,             -- JSON array of plan IDs, NULL = all plans
  expires_at  DATETIME,
  is_active   BOOLEAN DEFAULT true,
  created_at  DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_code_lookup ON discount_codes(code, is_active);
```

### affiliates
Affiliate partner accounts.
```sql
CREATE TABLE affiliates (
  id              TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  user_id         TEXT NOT NULL UNIQUE REFERENCES users(id),
  referral_code   TEXT UNIQUE NOT NULL COLLATE NOCASE,
  commission_pct  REAL DEFAULT 20.0,
  total_earned    REAL DEFAULT 0.0,
  total_paid      REAL DEFAULT 0.0,
  is_active       BOOLEAN DEFAULT true,
  created_at      DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_aff_code ON affiliates(referral_code);
```

### referrals
Tracks who was referred by which affiliate.
```sql
CREATE TABLE referrals (
  id               TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))),
  affiliate_id     TEXT NOT NULL REFERENCES affiliates(id),
  referred_user_id TEXT NOT NULL UNIQUE REFERENCES users(id),
  subscription_id  TEXT REFERENCES subscriptions(id),
  commission_amt   REAL,
  status           TEXT DEFAULT 'pending',  -- 'pending' | 'paid'
  created_at       DATETIME DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_ref_affiliate ON referrals(affiliate_id, status);
```

---

## Migration Strategy
Migrations are embedded Go strings in `auth-server/internal/db/migrations.go`, applied in order at startup. Each migration is idempotent (CREATE TABLE IF NOT EXISTS, etc.). SQLite WAL mode enabled for concurrent reads.

## Maintenance
- `relay_metrics`: pruned to last 24h by a background goroutine every hour
- `relay_tokens`: pruned to remove expired tokens every 5 minutes
- `revoked_jtis`: pruned after JWT max TTL (30 days) every day
