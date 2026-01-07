import { create } from 'zustand';
import axios from 'axios';
import { invoke } from '@tauri-apps/api/core';

const AUTH_BASE = import.meta.env.VITE_AUTH_URL ?? 'http://localhost:8080';

interface User {
  id: string;
  email: string;
  role: string;
  subscription: {
    plan: { id: string; name: string; price_usd: number };
    status: string;
    expires_at: string;
    is_trial: boolean;
    days_left: number;
  } | null;
}

interface AuthState {
  user: User | null;
  accessToken: string | null;
  refreshToken: string | null;
  hwid: string | null;
  loading: boolean;
  error: string | null;

  init: () => Promise<void>;
  login: (email: string, password: string) => Promise<void>;
  logout: () => Promise<void>;
  refresh: () => Promise<void>;
  clearError: () => void;
}

export const useAuthStore = create<AuthState>((set, get) => ({
  user: null,
  accessToken: null,
  refreshToken: null,
  hwid: null,
  loading: false,
  error: null,

  init: async () => {
    // get HWID from daemon
    const hwid = await invoke<string>('get_hwid').catch(() => null);
    set({ hwid });

    // restore tokens from secure storage
    const stored = localStorage.getItem('zp_tokens');
    if (stored) {
      try {
        const { access, refresh } = JSON.parse(stored);
        set({ accessToken: access, refreshToken: refresh });
        await get().refresh();
      } catch {
        localStorage.removeItem('zp_tokens');
      }
    }
  },

  login: async (email, password) => {
    set({ loading: true, error: null });
    try {
      const hwid = get().hwid ?? '';
      const resp = await axios.post(`${AUTH_BASE}/auth/login`, { email, password, hwid });
      const { access_token, refresh_token, user } = resp.data;
      localStorage.setItem('zp_tokens', JSON.stringify({ access: access_token, refresh: refresh_token }));
      set({ user, accessToken: access_token, refreshToken: refresh_token, loading: false });
    } catch (e: any) {
      const code = e?.response?.data?.error ?? 'LOGIN_FAILED';
      set({ loading: false, error: code });
      throw new Error(code);
    }
  },

  logout: async () => {
    const { accessToken } = get();
    if (accessToken) {
      axios.post(`${AUTH_BASE}/auth/logout`, {}, { headers: { Authorization: `Bearer ${accessToken}` } }).catch(() => {});
    }
    localStorage.removeItem('zp_tokens');
    set({ user: null, accessToken: null, refreshToken: null });
  },

  refresh: async () => {
    const { refreshToken } = get();
    if (!refreshToken) return;
    try {
      const resp = await axios.post(`${AUTH_BASE}/auth/refresh`, { refresh_token: refreshToken });
      const { access_token } = resp.data;
      localStorage.setItem('zp_tokens', JSON.stringify({ access: access_token, refresh: refreshToken }));
      set({ accessToken: access_token });

      // get user info
      const meResp = await axios.get(`${AUTH_BASE}/auth/me`, {
        headers: { Authorization: `Bearer ${access_token}` },
      });
      set({ user: meResp.data });
    } catch {
      localStorage.removeItem('zp_tokens');
      set({ user: null, accessToken: null, refreshToken: null });
    }
  },

  clearError: () => set({ error: null }),
}));
