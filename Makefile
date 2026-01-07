.PHONY: all build build-auth build-relay build-core build-client \
        run-auth run-relay run-core dev \
        test test-auth test-relay test-core \
        deps deps-auth deps-relay deps-core deps-client \
        clean clean-auth clean-relay clean-core clean-client \
        build-linux deploy deploy-auth deploy-relays \
        setup help

# ── Config ────────────────────────────────────────────────────────────────────
JWT_SECRET   ?= dev-secret-change-in-production
AUTH_PORT    ?= 8080
AUTH_DB      ?= auth-server/zeropath.db
RELAY_CONFIG ?= relay/relay.dev.json
ZIG_OPT      ?= Debug

# ── Default ───────────────────────────────────────────────────────────────────
all: build

help:
	@echo ""
	@echo "  ZeroPath — Gaming VPN"
	@echo ""
	@echo "  Build:"
	@echo "    make build          Build all components"
	@echo "    make build-auth     Build auth server (Go)"
	@echo "    make build-relay    Build relay node (Zig)"
	@echo "    make build-core     Build VPN daemon (Zig)"
	@echo "    make build-client   Build Tauri client"
	@echo ""
	@echo "  Run (dev):"
	@echo "    make run-auth       Start auth server  (port $(AUTH_PORT))"
	@echo "    make run-relay      Start relay node   (reads $(RELAY_CONFIG))"
	@echo "    make run-core       Start VPN daemon   (requires sudo)"
	@echo "    make dev            Auth + client dev server together"
	@echo ""
	@echo "  Test:"
	@echo "    make test           Run all tests"
	@echo "    make test-auth      Go tests"
	@echo "    make test-relay     Zig relay tests"
	@echo "    make test-core      Zig daemon tests"
	@echo ""
	@echo "  Deploy (Linode):"
	@echo "    make deploy         Build for Linux + deploy all to Linode"
	@echo "    make deploy-auth    Deploy only the auth server"
	@echo "    make deploy-relays  Deploy only the relay nodes"
	@echo "    make build-linux    Cross-compile binaries for Linux (no deploy)"
	@echo ""
	@echo "    First: cp deploy/config.env.example deploy/config.env"
	@echo "           fill in LINODE_TOKEN, SSH_PUBKEY, ROOT_PASS, ADMIN_*"
	@echo ""
	@echo "  Setup:"
	@echo "    make deps           Install all dependencies"
	@echo "    make setup          First-time setup (deps + dev relay config)"
	@echo "    make clean          Remove all build artifacts"
	@echo ""
	@echo "  Vars (override on CLI):"
	@echo "    JWT_SECRET=xxx      JWT signing secret (required for auth)"
	@echo "    AUTH_PORT=8080      Auth server port"
	@echo "    ZIG_OPT=ReleaseFast Zig optimization (Debug|ReleaseFast|ReleaseSmall)"
	@echo ""

# ── Build ─────────────────────────────────────────────────────────────────────
build: build-auth build-relay build-core
	@echo "✓ All components built"

build-auth:
	@echo "→ Building auth server..."
	cd auth-server && go build -o ../bin/zeropath-auth ./cmd/server
	@echo "✓ bin/zeropath-auth"

build-relay:
	@echo "→ Building relay node..."
	cd relay && zig build -Doptimize=$(ZIG_OPT)
	@mkdir -p bin
	cp relay/zig-out/bin/zeropath-relay bin/zeropath-relay
	@echo "✓ bin/zeropath-relay"

build-core:
	@echo "→ Building VPN daemon..."
	cd core && zig build -Doptimize=$(ZIG_OPT)
	@mkdir -p bin
	cp core/zig-out/bin/zeropath-daemon bin/zeropath-daemon
	@echo "✓ bin/zeropath-daemon"

build-client:
	@echo "→ Building Tauri client..."
	cd client && PATH="$$HOME/.cargo/bin:$$PATH" pnpm tauri build
	@echo "✓ client/src-tauri/target/release/bundle/"

# ── Run ───────────────────────────────────────────────────────────────────────
run-auth: _ensure-auth-bin _ensure-relay-config-sample
	@echo "→ Starting auth server on :$(AUTH_PORT) (db: $(AUTH_DB))"
	JWT_SECRET=$(JWT_SECRET) ./bin/zeropath-auth \
		--db $(AUTH_DB) \
		--port $(AUTH_PORT)

run-relay: _ensure-relay-bin _ensure-relay-config
	@echo "→ Starting relay node (config: $(RELAY_CONFIG))"
	./bin/zeropath-relay --config $(RELAY_CONFIG)

run-core: _ensure-core-bin
	@echo "→ Starting VPN daemon (requires elevated privileges)"
	@if [ "$$(id -u)" != "0" ]; then \
		echo "  Note: daemon needs root for TUN device. Running with sudo..."; \
		sudo ./bin/zeropath-daemon; \
	else \
		./bin/zeropath-daemon; \
	fi

dev: _ensure-auth-bin
	@echo "→ Starting dev environment (auth server + client)"
	@JWT_SECRET=$(JWT_SECRET) ./bin/zeropath-auth --db $(AUTH_DB) --port $(AUTH_PORT) & \
	AUTH_PID=$$!; \
	sleep 1; \
	echo "→ Starting client dev server (auth PID=$$AUTH_PID)..."; \
	cd client && PATH="$$HOME/.cargo/bin:$$PATH" pnpm tauri dev; \
	kill $$AUTH_PID 2>/dev/null || true

# Short aliases
auth: run-auth
relay: run-relay
daemon: run-core

# ── Test ──────────────────────────────────────────────────────────────────────
test: test-auth test-relay test-core
	@echo "✓ All tests passed"

test-auth:
	@echo "→ Running Go tests..."
	cd auth-server && go test ./...

test-relay:
	@echo "→ Running relay Zig tests..."
	cd relay && zig build test

test-core:
	@echo "→ Running daemon Zig tests..."
	cd core && zig build test

# ── Dependencies ──────────────────────────────────────────────────────────────
deps: deps-auth deps-relay deps-core deps-client
	@echo "✓ All dependencies installed"

deps-auth:
	@echo "→ Go mod tidy..."
	cd auth-server && go mod tidy

deps-relay:
	@echo "→ Zig relay (no external deps)"

deps-core:
	@echo "→ Zig daemon (no external deps)"

deps-client:
	@echo "→ pnpm install..."
	cd client && pnpm install

# ── Setup (first time) ────────────────────────────────────────────────────────
setup: deps _ensure-relay-config _ensure-dirs
	@echo ""
	@echo "✓ Setup complete!"
	@echo ""
	@echo "  Next steps:"
	@echo "    1. make build              Build all components"
	@echo "    2. make run-auth           Start auth server"
	@echo "    3. make run-relay          Start relay node"
	@echo "    4. make dev                Full dev environment"
	@echo ""

# ── Deploy (Linode) ───────────────────────────────────────────────────────────
build-linux: _ensure-dirs
	@echo "→ Cross-compiling for Linux (x86_64-linux-musl)..."
	@mkdir -p bin/linux
	cd auth-server && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 \
		go build -ldflags="-s -w" -o ../bin/linux/zeropath-auth ./cmd/server
	@echo "✓ bin/linux/zeropath-auth"
	cd relay && zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast
	cp relay/zig-out/bin/zeropath-relay bin/linux/zeropath-relay
	@echo "✓ bin/linux/zeropath-relay"
	@echo "✓ Linux binaries ready in bin/linux/"

deploy: _ensure-deploy-config
	@echo "→ Deploying all components to Linode..."
	bash deploy/deploy.sh all

deploy-auth: _ensure-deploy-config
	@echo "→ Deploying auth server to Linode..."
	bash deploy/deploy.sh auth

deploy-relays: _ensure-deploy-config
	@echo "→ Deploying relay nodes to Linode..."
	bash deploy/deploy.sh relays

# Deploy a single relay: make deploy-relay REGION=ap-sg
deploy-relay: _ensure-deploy-config
	@[ -n "$(REGION)" ] || (echo "Usage: make deploy-relay REGION=ap-sg"; exit 1)
	@echo "→ Deploying relay $(REGION) to Linode..."
	bash deploy/deploy.sh relay $(REGION)

_ensure-deploy-config:
	@if [ ! -f deploy/config.env ]; then \
		echo ""; \
		echo "  ✗ Missing deploy/config.env"; \
		echo "  Copy the example and fill in your Linode token + SSH key:"; \
		echo ""; \
		echo "    cp deploy/config.env.example deploy/config.env"; \
		echo "    \$$EDITOR deploy/config.env"; \
		echo ""; \
		exit 1; \
	fi

# ── Clean ─────────────────────────────────────────────────────────────────────
clean: clean-auth clean-relay clean-core clean-client
	rm -rf bin/
	@echo "✓ Cleaned"

clean-auth:
	rm -f auth-server/zeropath.db auth-server/zeropath.db-wal auth-server/zeropath.db-shm

clean-relay:
	rm -rf relay/zig-out/ relay/.zig-cache/

clean-core:
	rm -rf core/zig-out/ core/.zig-cache/

clean-client:
	rm -rf client/dist/ client/node_modules/ client/src-tauri/target/

# ── Internal helpers ──────────────────────────────────────────────────────────
_ensure-dirs:
	@mkdir -p bin

_ensure-auth-bin:
	@if [ ! -f bin/zeropath-auth ]; then \
		echo "Auth server not built — running make build-auth..."; \
		$(MAKE) build-auth; \
	fi

_ensure-relay-bin:
	@if [ ! -f bin/zeropath-relay ]; then \
		echo "Relay not built — running make build-relay..."; \
		$(MAKE) build-relay; \
	fi

_ensure-core-bin:
	@if [ ! -f bin/zeropath-daemon ]; then \
		echo "Daemon not built — running make build-core..."; \
		$(MAKE) build-core; \
	fi

_ensure-relay-config:
	@if [ ! -f $(RELAY_CONFIG) ]; then \
		$(MAKE) _create-relay-config; \
	fi

_ensure-relay-config-sample:
	@true

_create-relay-config:
	@echo "→ Creating dev relay config at $(RELAY_CONFIG)..."
	@printf '{\n  "relay_id": "relay-dev-local",\n  "auth_server_url": "http://localhost:$(AUTH_PORT)",\n  "relay_secret": "dev-relay-secret",\n  "listen_port": 7777,\n  "fallback_port": 7778,\n  "worker_threads": 2,\n  "max_sessions": 100,\n  "heartbeat_interval_s": 60,\n  "metrics_interval_s": 10,\n  "session_timeout_s": 120\n}\n' > $(RELAY_CONFIG)
	@echo "✓ Created $(RELAY_CONFIG)"
