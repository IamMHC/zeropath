import { useState } from 'react';
import { theme } from '../styles/theme';
import { useAuthStore } from '../stores/auth';

export default function Login() {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const { login, loading, error, clearError } = useAuthStore();

  const errorMessages: Record<string, string> = {
    INVALID_CREDENTIALS: 'Invalid email or password',
    ACCOUNT_BANNED: 'This account has been banned',
    HWID_MISMATCH: 'Trial is locked to a different device',
    SUBSCRIPTION_EXPIRED: 'Subscription has expired',
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    clearError();
    try {
      await login(email, password);
    } catch {}
  };

  return (
    <div style={{
      minHeight: '100vh',
      background: theme.bg,
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'center',
      fontFamily: 'Inter, sans-serif',
    }}>
      {/* Background glow */}
      <div style={{
        position: 'fixed',
        top: '20%', left: '50%',
        transform: 'translateX(-50%)',
        width: 400, height: 400,
        borderRadius: '50%',
        background: `radial-gradient(circle, ${theme.accent}08 0%, transparent 70%)`,
        pointerEvents: 'none',
      }} />

      <div style={{
        width: 360,
        background: theme.surface,
        border: `1px solid ${theme.border}`,
        borderRadius: 16,
        padding: 32,
        boxShadow: `0 0 60px rgba(0,0,0,0.5)`,
        position: 'relative',
      }}>
        {/* Logo */}
        <div style={{ textAlign: 'center', marginBottom: 28 }}>
          <div style={{
            width: 48, height: 48,
            borderRadius: 14,
            background: `linear-gradient(135deg, ${theme.accent}, ${theme.accent2})`,
            margin: '0 auto 12px',
            display: 'flex', alignItems: 'center', justifyContent: 'center',
            fontSize: 20, fontWeight: 700, color: '#fff',
            boxShadow: `0 0 24px ${theme.glow}`,
          }}>
            ZP
          </div>
          <h1 style={{ color: theme.text, fontSize: 20, margin: 0, fontWeight: 700 }}>ZeroPath</h1>
          <p style={{ color: theme.muted, fontSize: 12, margin: '4px 0 0' }}>Gaming Route Optimizer</p>
        </div>

        {/* Error */}
        {error && (
          <div style={{
            background: `${theme.danger}18`,
            border: `1px solid ${theme.danger}40`,
            borderRadius: 8,
            padding: '10px 12px',
            color: theme.danger,
            fontSize: 12,
            marginBottom: 16,
          }}>
            {errorMessages[error] ?? error}
          </div>
        )}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div>
            <label style={{ color: theme.muted, fontSize: 11, fontWeight: 600, letterSpacing: 0.5 }}>EMAIL</label>
            <input
              type="email"
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              required
              style={{
                marginTop: 6,
                width: '100%',
                background: theme.surface2,
                border: `1px solid ${theme.border}`,
                borderRadius: 8,
                padding: '10px 12px',
                color: theme.text,
                fontSize: 13,
                outline: 'none',
                boxSizing: 'border-box',
              }}
            />
          </div>

          <div>
            <label style={{ color: theme.muted, fontSize: 11, fontWeight: 600, letterSpacing: 0.5 }}>PASSWORD</label>
            <input
              type="password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              required
              style={{
                marginTop: 6,
                width: '100%',
                background: theme.surface2,
                border: `1px solid ${theme.border}`,
                borderRadius: 8,
                padding: '10px 12px',
                color: theme.text,
                fontSize: 13,
                outline: 'none',
                boxSizing: 'border-box',
              }}
            />
          </div>

          <button
            type="submit"
            disabled={loading}
            style={{
              marginTop: 8,
              padding: '12px',
              borderRadius: 8,
              border: 'none',
              background: loading ? theme.muted : `linear-gradient(135deg, ${theme.accent}, ${theme.accent2})`,
              color: '#fff',
              fontSize: 14,
              fontWeight: 700,
              cursor: loading ? 'default' : 'pointer',
              letterSpacing: 0.5,
              boxShadow: loading ? 'none' : `0 0 20px ${theme.glow}`,
            }}
          >
            {loading ? 'SIGNING IN...' : 'SIGN IN'}
          </button>
        </form>

        <p style={{ color: theme.muted, fontSize: 11, textAlign: 'center', marginTop: 20 }}>
          No account?{' '}
          <a href="#" style={{ color: theme.accent }}>Start free trial</a>
        </p>
      </div>
    </div>
  );
}
