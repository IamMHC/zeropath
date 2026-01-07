# Auth Server API Reference

Base URL: `https://auth.zeropath.gg` (production) | `http://localhost:8080` (dev)

All request/response bodies are JSON. All timestamps are ISO 8601 strings.
Authentication: `Authorization: Bearer <access_token>` header.

---

## Auth Endpoints

### POST /auth/register
Create a new user account.

**Request:**
```json
{"email": "user@example.com", "password": "min8chars"}
```
**Response 201:**
```json
{"user_id": "abc123..."}
```
**Errors:** 400 (validation), 409 (email taken)

---

### POST /auth/login
Authenticate and get tokens. HWID required for trial enforcement.

**Request:**
```json
{"email": "user@example.com", "password": "secret", "hwid": "sha256hex64chars"}
```
**Response 200:**
```json
{
  "access_token": "eyJ...",
  "refresh_token": "eyJ...",
  "user": {
    "id": "abc123",
    "email": "user@example.com",
    "role": "user",
    "subscription": {
      "plan": "trial",
      "expires_at": "2026-05-18T00:00:00Z",
      "days_left": 7
    }
  }
}
```
**Errors:**
- 401 `{error: "INVALID_CREDENTIALS"}`
- 403 `{error: "ACCOUNT_BANNED"}`
- 403 `{error: "HWID_MISMATCH"}` — trial account, different device
- 403 `{error: "SUBSCRIPTION_EXPIRED"}`

---

### POST /auth/refresh
Get new access token using refresh token.

**Request:**
```json
{"refresh_token": "eyJ..."}
```
**Response 200:**
```json
{"access_token": "eyJ..."}
```

---

### POST /auth/logout
Revoke current session.

**Headers:** `Authorization: Bearer <token>`
**Response:** 200

---

### GET /auth/me
Get current user info + subscription status.

**Headers:** `Authorization: Bearer <token>`
**Response 200:**
```json
{
  "id": "abc123",
  "email": "user@example.com",
  "role": "user",
  "is_banned": false,
  "subscription": {
    "id": "sub_xyz",
    "plan": {"id": "...", "name": "Pro Monthly", "price_usd": 9.99},
    "status": "active",
    "expires_at": "2026-06-11T00:00:00Z",
    "is_trial": false
  },
  "affiliate": null
}
```

---

## VPN Session Endpoints

### POST /session/connect
Exchange JWT for a single-use relay_token. Call this immediately before connecting.

**Headers:** `Authorization: Bearer <token>`
**Request:**
```json
{"server_id": "relay_id_xyz", "hwid": "sha256hex64chars", "client_version": "1.0.0"}
```
**Response 200:**
```json
{
  "relay_token": "opaque_short_lived_token",
  "server_ip": "1.2.3.4",
  "port": 7777,
  "expires_at": "2026-05-11T18:05:00Z"
}
```
**Errors:** 403 (no active subscription), 404 (server not found/inactive)

---

### POST /session/disconnect
Mark session as disconnected.

**Headers:** `Authorization: Bearer <token>`
**Response:** 200

---

### GET /session/status
Check if user has an active VPN session.

**Headers:** `Authorization: Bearer <token>`
**Response 200:**
```json
{
  "connected": true,
  "server": {"id": "...", "name": "US East", "city": "New York"},
  "connected_at": "2026-05-11T17:00:00Z",
  "uptime_s": 3600,
  "paths": [
    {"path_id": 0, "rtt_ms": 12, "loss_pct": 0.0},
    {"path_id": 1, "rtt_ms": 15, "loss_pct": 0.1}
  ]
}
```

---

## Servers & Games

### GET /servers
List active relay servers with current metrics.

**Response 200:**
```json
[
  {
    "id": "relay_us_east",
    "name": "US East",
    "city": "New York",
    "country": "US",
    "region": "us-east",
    "ip": "1.2.3.4",
    "port": 7777,
    "lat": 40.71,
    "lng": -74.00,
    "metrics": {
      "avg_latency_ms": 8,
      "packet_loss_pct": 0.01,
      "active_connections": 142,
      "load_pct": 14
    }
  }
]
```

---

### GET /games
List all games.

**Response 200:**
```json
[
  {
    "id": "game_valorant",
    "name": "Valorant",
    "slug": "valorant",
    "icon_url": "https://cdn.zeropath.gg/games/valorant.png",
    "category": "fps",
    "recommended_regions": ["us-east", "eu-west"]
  }
]
```

---

### GET /games/:id/servers
Get server recommendations for a specific game.

**Response 200:**
```json
[
  {
    "server_id": "relay_us_east",
    "server_name": "US East",
    "recommended_reason": "Closest to Valorant NA servers",
    "avg_improvement_ms": 23
  }
]
```

---

## Subscriptions

### GET /plans
List available subscription plans.

**Response 200:**
```json
[
  {
    "id": "plan_trial",
    "name": "7-Day Trial",
    "price_usd": 0,
    "duration_days": 7,
    "is_trial": true,
    "features": ["2 paths", "all regions", "full tunnel"]
  },
  {
    "id": "plan_pro_monthly",
    "name": "Pro Monthly",
    "price_usd": 9.99,
    "duration_days": 30,
    "features": ["4 paths", "all regions", "full tunnel", "app tunnel", "priority routing"]
  }
]
```

---

### POST /subscriptions
Start a subscription (after payment).

**Headers:** `Authorization: Bearer <token>`
**Request:**
```json
{"plan_id": "plan_pro_monthly", "discount_code": "SAVE20", "affiliate_code": "REF123"}
```
**Response 201:**
```json
{
  "subscription_id": "sub_xyz",
  "payment_url": "https://payment.provider.com/...",
  "final_price_usd": 7.99,
  "discount_applied": 2.00
}
```

---

### POST /trial/activate
Activate trial period. Binds HWID to account.

**Headers:** `Authorization: Bearer <token>`
**Request:**
```json
{"hwid": "sha256hex64chars"}
```
**Response 200:**
```json
{"trial_expires_at": "2026-05-18T00:00:00Z", "days": 7}
```
**Errors:** 409 (trial already activated), 403 (already had trial)

---

### GET /trial/status
**Headers:** `Authorization: Bearer <token>`
**Response 200:**
```json
{"active": true, "expires_at": "2026-05-18T00:00:00Z", "days_left": 7}
```

---

## Affiliate

### POST /affiliate/register
**Headers:** `Authorization: Bearer <token>`
**Response 201:**
```json
{"affiliate_id": "aff_xyz", "referral_code": "HASHIR20", "commission_pct": 20.0}
```

---

### GET /affiliate/stats
**Headers:** `Authorization: Bearer <token>`
**Response 200:**
```json
{
  "referral_code": "HASHIR20",
  "total_referrals": 42,
  "active_subscriptions": 38,
  "total_earned_usd": 760.00,
  "pending_payout_usd": 120.00
}
```

---

### GET /affiliate/referrals
**Headers:** `Authorization: Bearer <token>`
**Response 200:**
```json
[
  {
    "user_id": "user_abc",
    "joined_at": "2026-04-01T00:00:00Z",
    "plan": "Pro Monthly",
    "commission_usd": 2.00,
    "status": "paid"
  }
]
```

---

## Admin Endpoints (role: admin required)

### GET /admin/users?page=1&limit=50&search=email
### PUT /admin/users/:id
```json
{"role": "admin", "is_banned": false, "reset_hwid": true}
```
### DELETE /admin/users/:id

### GET /admin/stats
```json
{
  "total_users": 1250,
  "active_subscriptions": 830,
  "active_connections": 142,
  "monthly_revenue_usd": 8267.30,
  "trials_active": 88
}
```

### POST /admin/servers
```json
{
  "name": "US East", "ip": "1.2.3.4", "port": 7777,
  "region": "us-east", "city": "New York", "country": "US",
  "lat": 40.71, "lng": -74.00, "secret_key": "strong_random_secret"
}
```

### GET/PUT/DELETE /admin/servers/:id

### GET /admin/metrics
All relay server metrics (last 100 data points per server).

### POST /admin/discount-codes
```json
{
  "code": "SAVE20", "type": "percentage", "value": 20,
  "max_uses": 100, "expires_at": "2026-12-31T00:00:00Z",
  "plan_ids": null
}
```
### GET /admin/discount-codes
### DELETE /admin/discount-codes/:id

### POST /admin/games
```json
{
  "name": "Valorant", "slug": "valorant", "icon_url": "...",
  "category": "fps",
  "server_ip_ranges": ["103.14.0.0/20"],
  "recommended_regions": ["us-east", "eu-west"]
}
```
### GET/PUT/DELETE /admin/games/:id

### GET /admin/affiliates
### PUT /admin/affiliates/:id (update commission, approve payout)

---

## Internal Endpoints (relay → auth server, authenticated with X-Relay-Secret header)

### POST /internal/verify-session
Called by relay when receiving HANDSHAKE.

**Headers:** `X-Relay-Secret: <relay secret_key>`
**Request:**
```json
{"relay_token": "opaque_token", "hwid": "sha256hex", "relay_id": "relay_us_east"}
```
**Response 200:**
```json
{"valid": true, "user_id": "abc123", "plan_type": "pro", "session_id": "sess_xyz"}
```
**Response 200 (invalid):**
```json
{"valid": false, "reason": "TOKEN_EXPIRED"}
```

---

### POST /internal/heartbeat
Called every 60s by relay to confirm session is still valid.

**Headers:** `X-Relay-Secret: <relay secret_key>`
**Request:**
```json
{"session_id": "sess_xyz", "relay_id": "relay_us_east"}
```
**Response 200:**
```json
{"valid": true}
```
or
```json
{"valid": false, "reason": "KICKED"}
```

---

### POST /internal/metrics
Relay pushes performance metrics every 10s.

**Headers:** `X-Relay-Secret: <relay secret_key>`
**Request:**
```json
{
  "relay_id": "relay_us_east",
  "avg_latency_ms": 8,
  "packet_loss_pct": 0.01,
  "active_connections": 142,
  "bandwidth_mbps": 340.5,
  "cpu_pct": 12.3
}
```
**Response:** 200

---

### POST /internal/session-end
Relay notifies auth server when a session disconnects.

**Headers:** `X-Relay-Secret: <relay secret_key>`
**Request:**
```json
{"session_id": "sess_xyz", "reason": "client_disconnect"}
```
**Response:** 200

---

## Error Response Format
All errors:
```json
{"error": "ERROR_CODE", "message": "Human readable description"}
```

## JWT Claims
```json
{
  "sub": "user_id",
  "jti": "unique_token_id",
  "role": "user",
  "plan": "pro",
  "exp": 1234567890,
  "iat": 1234567890
}
```
Access token TTL: 24h. Refresh token TTL: 30 days.
