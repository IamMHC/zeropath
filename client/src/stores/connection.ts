import { create } from 'zustand';
import axios from 'axios';
import { invoke } from '@tauri-apps/api/core';

const AUTH_BASE = import.meta.env.VITE_AUTH_URL ?? 'http://localhost:8080';

export interface Server {
  id: string;
  name: string;
  city: string;
  country: string;
  region: string;
  ip: string;
  port: number;
  lat?: number;
  lng?: number;
  metrics?: {
    avg_latency_ms: number;
    packet_loss_pct: number;
    active_connections: number;
    load_pct: number;
  };
}

export interface PathMetric {
  path_id: number;
  rtt_ms: number;
  loss_pct: number;
}

export type VpnState = 'idle' | 'connecting' | 'tunneling' | 'disconnecting';
export type TunnelMode = 'full' | 'app';

interface ConnectionState {
  vpnState: VpnState;
  selectedServer: Server | null;
  selectedGame: string | null;
  tunnelMode: TunnelMode;
  appList: string[];
  paths: PathMetric[];
  latencyHistory: number[];    // last 60 readings (1/s)
  lossHistory: number[];
  connectedAt: number | null;
  error: string | null;

  servers: Server[];
  loadServers: (token: string) => Promise<void>;
  selectServer: (server: Server) => void;
  selectGame: (gameId: string) => void;
  connect: (token: string) => Promise<void>;
  disconnect: () => Promise<void>;
  setTunnelMode: (mode: TunnelMode) => Promise<void>;
  setAppList: (apps: string[]) => Promise<void>;
  pollStatus: () => void;
  pushLatency: (ms: number) => void;
}

export const useConnectionStore = create<ConnectionState>((set, get) => ({
  vpnState: 'idle',
  selectedServer: null,
  selectedGame: null,
  tunnelMode: 'full',
  appList: [],
  paths: [],
  latencyHistory: [],
  lossHistory: [],
  connectedAt: null,
  error: null,
  servers: [],

  loadServers: async (token) => {
    try {
      const resp = await axios.get(`${AUTH_BASE}/servers`, {
        headers: { Authorization: `Bearer ${token}` },
      });
      set({ servers: resp.data });
    } catch {}
  },

  selectServer: (server) => set({ selectedServer: server }),

  selectGame: (gameId) => set({ selectedGame: gameId }),

  connect: async (token) => {
    const { selectedServer, hwid: _ } = get() as any;
    if (!selectedServer) {
      set({ error: 'NO_SERVER_SELECTED' });
      return;
    }

    set({ vpnState: 'connecting', error: null });

    try {
      // get relay_token from auth server
      const resp = await axios.post(
        `${AUTH_BASE}/session/connect`,
        { server_id: selectedServer.id, hwid: '', client_version: '1.0.0' },
        { headers: { Authorization: `Bearer ${token}` } },
      );
      const { relay_token, server_ip, port } = resp.data;

      // tell daemon to connect
      await invoke('vpn_connect', { args: { server_ip, port, relay_token } });

      set({ vpnState: 'tunneling', connectedAt: Date.now() });
    } catch (e: any) {
      const msg = e?.response?.data?.error ?? e?.message ?? (typeof e === 'string' ? e : JSON.stringify(e));
      if (msg === 'ALREADY_CONNECTED') return;
      set({ vpnState: 'idle', error: msg });
    }
  },

  disconnect: async () => {
    set({ vpnState: 'disconnecting' });
    try {
      await invoke('vpn_disconnect');
    } catch {}
    set({ vpnState: 'idle', connectedAt: null, paths: [] });
  },

  setTunnelMode: async (mode) => {
    set({ tunnelMode: mode });
    await invoke('set_tunnel_mode', { args: { mode } }).catch(() => {});
  },

  setAppList: async (apps) => {
    set({ appList: apps });
    await invoke('set_app_list', { args: { apps } }).catch(() => {});
  },

  pollStatus: async () => {
    try {
      const status = await invoke<any>('get_vpn_status');
      if (status.paths) {
        set({ paths: status.paths });
        const avg = status.paths.reduce((s: number, p: PathMetric) => s + p.rtt_ms, 0) / (status.paths.length || 1);
        get().pushLatency(Math.round(avg));
      }
    } catch {}
  },

  pushLatency: (ms) => {
    set((s) => ({
      latencyHistory: [...s.latencyHistory.slice(-59), ms],
      lossHistory: [...s.lossHistory.slice(-59), 0],
    }));
  },
}));
