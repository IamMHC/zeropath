# ZeroPath — Client Design

## Overview
Tauri v2 desktop application. Tauri backend (Rust) manages the vpn-daemon process and bridges IPC commands. React frontend renders the UI. The vpn-daemon (Zig) is bundled as a sidecar binary.

## Source Structure
```
client/
├── src-tauri/
│   ├── src/
│   │   ├── main.rs          # Tauri app setup, window config
│   │   ├── commands.rs      # #[tauri::command] handlers (IPC bridge)
│   │   ├── daemon.rs        # Start/stop vpn-daemon sidecar process
│   │   └── auth.rs          # HTTP client for auth server calls
│   ├── Cargo.toml
│   └── tauri.conf.json
└── src/
    ├── App.tsx
    ├── components/
    │   ├── Sidebar.tsx          # Navigation sidebar
    │   ├── ServerList.tsx       # Relay server cards with live metrics
    │   ├── ConnectionOrb.tsx    # Animated connect/disconnect button
    │   ├── MetricsChart.tsx     # Recharts latency/loss graph
    │   ├── PathVisualizer.tsx   # N paths with RTT per path
    │   ├── GameSelector.tsx     # Game grid → auto-select server
    │   └── ProtocolSelector.tsx # Full tunnel / App tunnel toggle
    ├── pages/
    │   ├── Login.tsx
    │   ├── Dashboard.tsx
    │   ├── Servers.tsx
    │   ├── Games.tsx
    │   ├── Settings.tsx
    │   └── Profile.tsx
    ├── stores/
    │   ├── auth.ts          # Zustand: user, tokens, login/logout actions
    │   ├── connection.ts    # Zustand: VPN state, selected server, metrics
    │   └── servers.ts       # Zustand: server list cache, game list
    └── styles/
        └── theme.ts         # Design tokens
```

## Gaming Theme

### Color Tokens
```typescript
export const theme = {
  bg:       '#07090f',   // page background — near-black navy
  surface:  '#0d1117',   // card background
  surface2: '#111827',   // elevated card / modal
  border:   '#1e2a3a',   // subtle borders
  accent:   '#00d4ff',   // cyan neon — primary action
  accent2:  '#7c3aed',   // purple — secondary
  success:  '#00ff88',   // green — connected state
  warning:  '#fbbf24',   // amber — degraded
  danger:   '#ff4444',   // red — error / disconnect
  text:     '#e2e8f0',   // primary text
  muted:    '#64748b',   // secondary text / labels
  glow:     'rgba(0, 212, 255, 0.15)',  // cyan glow for shadows
}
```

### Typography
- Font: `JetBrains Mono` (monospace) for ping values, IPs, stats
- Font: `Inter` for UI text
- All numbers showing latency/stats: monospace, tabular-nums

### Key Animations
- Connection orb: idle = pulsing gray; connecting = spinning cyan ring; connected = glowing green pulse
- Ping bars: color interpolated green→yellow→red by value
- Server list rows: hover lifts with border glow
- Path lines: animated dashes flowing toward server when connected

## Component Specs

### Sidebar (left, 64px wide when collapsed / 200px expanded)
Icons for: Dashboard, Servers, Games, Settings, Profile
Bottom: connection status dot + account email + plan badge

### Dashboard Page
```
┌─────────────────────────────────────────────────────────┐
│  [Connection Orb - center]                              │
│  "US East — New York"  ●  12ms                          │
│                                                         │
│  ┌─ Paths ──────────────────────────────────────┐      │
│  │  Path 0 ────────────────── 12ms  0.0% loss   │      │
│  │  Path 1 ─────────────────── 15ms  0.1% loss  │      │
│  │  Path 2 ──────────────────── 18ms  0.0% loss │      │
│  └───────────────────────────────────────────────┘      │
│                                                         │
│  ┌─ Latency (60s) ──────────────────────────────┐      │
│  │  [Recharts LineChart — cyan line, grid]       │      │
│  └───────────────────────────────────────────────┘      │
│                                                         │
│  [Full Tunnel ●] [App Tunnel ○]                        │
└─────────────────────────────────────────────────────────┘
```

### Server List
Each server card:
```
┌──────────────────────────────────────────────┐
│  🇺🇸  US East — New York          ★          │
│  ████████░░  14% load              12ms  ●   │
└──────────────────────────────────────────────┘
```
Ping color: green ≤30ms, yellow ≤80ms, red >80ms

### Game Selector
Grid of game logos (3 columns). Clicking a game:
1. Highlights selected game
2. Auth server `/games/:id/servers` called
3. Best server auto-selected in server list
4. Dashboard shows "Optimized for [Game]" badge

## Tauri Commands (src-tauri/src/commands.rs)

```rust
#[tauri::command]
async fn get_hwid() -> Result<String, String>
// Calls daemon IPC: GET_HWID → returns hwid string

#[tauri::command]
async fn connect(server_ip: String, port: u16, relay_token: String) -> Result<(), String>
// Calls daemon IPC: CONNECT

#[tauri::command]
async fn disconnect() -> Result<(), String>
// Calls daemon IPC: DISCONNECT

#[tauri::command]
async fn get_status() -> Result<ConnectionStatus, String>
// Calls daemon IPC: GET_STATUS → returns JSON

#[tauri::command]
async fn set_mode(mode: String) -> Result<(), String>
// Calls daemon IPC: SET_MODE

#[tauri::command]
async fn set_apps(apps: Vec<String>) -> Result<(), String>
// Calls daemon IPC: SET_APPS
```

## IPC Transport (Rust side)
```rust
// Windows: \\.\pipe\zeropath-daemon
// macOS/Linux: /tmp/zeropath.sock
// Protocol: newline-delimited JSON
// {"cmd": "GET_HWID"} → {"hwid": "abc..."}
// {"cmd": "CONNECT", "server_ip": "...", "port": 7777, "relay_token": "..."} → {"ok": true}
```

## Auth Flow (React)
1. On app load: `useEffect` → `invoke('get_hwid')` → store in auth store
2. Login form: POST `/auth/login` with hwid → store access_token + refresh_token in secure storage (Tauri `tauri-plugin-store`, OS keychain)
3. Connect button: POST `/session/connect` → get relay_token → `invoke('connect', ...)`
4. Token refresh: axios interceptor, auto-refresh 5min before expiry

## State (Zustand stores)

### auth.ts
```typescript
interface AuthState {
  user: User | null
  accessToken: string | null
  refreshToken: string | null
  hwid: string | null
  login: (email: string, password: string) => Promise<void>
  logout: () => void
  refresh: () => Promise<void>
}
```

### connection.ts
```typescript
interface ConnectionState {
  state: 'idle' | 'connecting' | 'tunneling' | 'disconnecting'
  selectedServer: Server | null
  selectedGame: Game | null
  tunnelMode: 'full' | 'app'
  appList: string[]
  metrics: {
    paths: PathMetric[]
    latencyHistory: number[]   // last 60 values (1/s)
    lossHistory: number[]
  }
  connect: (server: Server) => Promise<void>
  disconnect: () => Promise<void>
  pollStatus: () => void
}
```

## Build
```bash
cd client
pnpm install
pnpm tauri dev     # dev mode
pnpm tauri build   # production — creates installers in src-tauri/target/release/bundle/
```

Targets: Windows (.msi + .exe), macOS (.dmg + .app)
