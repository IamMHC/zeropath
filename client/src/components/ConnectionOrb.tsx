import { theme } from '../styles/theme';
import type { VpnState } from '../stores/connection';

interface ConnectionOrbProps {
  state: VpnState;
  serverName?: string;
  ping?: number;
  onClick: () => void;
}

export default function ConnectionOrb({ state, serverName, ping, onClick }: ConnectionOrbProps) {
  const isConnected = state === 'tunneling';
  const isLoading = state === 'connecting' || state === 'disconnecting';

  const orbColor = isConnected ? theme.success : isLoading ? theme.accent : theme.muted;
  const orbGlow  = isConnected ? theme.glowGreen : isLoading ? theme.glow : 'transparent';

  return (
    <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 16 }}>
      {/* Orb */}
      <button
        onClick={onClick}
        style={{
          width: 140, height: 140,
          borderRadius: '50%',
          border: `2px solid ${orbColor}`,
          background: `radial-gradient(circle at 35% 35%, ${orbColor}30, ${orbColor}08)`,
          boxShadow: `0 0 40px ${orbGlow}, 0 0 80px ${orbGlow}`,
          cursor: isLoading ? 'default' : 'pointer',
          display: 'flex', flexDirection: 'column',
          alignItems: 'center', justifyContent: 'center',
          gap: 6,
          transition: 'all 0.3s ease',
          animation: isLoading ? 'pulse 1.5s ease-in-out infinite' : 'none',
          position: 'relative',
          overflow: 'hidden',
        }}
      >
        {/* Power icon */}
        <svg width="32" height="32" viewBox="0 0 24 24" fill="none">
          <path
            d="M12 2v6M4.93 4.93l4.24 4.24M2 12h6M4.93 19.07l4.24-4.24M12 22v-6M19.07 19.07l-4.24-4.24M22 12h-6M19.07 4.93l-4.24 4.24"
            stroke={orbColor}
            strokeWidth="2"
            strokeLinecap="round"
          />
        </svg>
        <span style={{ fontSize: 11, color: orbColor, fontFamily: 'JetBrains Mono, monospace', fontWeight: 600, letterSpacing: 1 }}>
          {isConnected ? 'CONNECTED' : isLoading ? 'WAIT...' : 'CONNECT'}
        </span>
      </button>

      {/* Server + ping */}
      {isConnected && serverName && (
        <div style={{ textAlign: 'center', display: 'flex', flexDirection: 'column', gap: 4 }}>
          <span style={{ color: theme.text, fontSize: 14, fontWeight: 600 }}>{serverName}</span>
          {ping !== undefined && (
            <span style={{
              color: ping < 30 ? theme.success : ping < 80 ? theme.warning : theme.danger,
              fontFamily: 'JetBrains Mono, monospace',
              fontSize: 13,
            }}>
              {ping}ms
            </span>
          )}
        </div>
      )}

      {!isConnected && !isLoading && (
        <span style={{ color: theme.muted, fontSize: 12 }}>Not connected</span>
      )}

      <style>{`
        @keyframes pulse {
          0%, 100% { opacity: 1; transform: scale(1); }
          50% { opacity: 0.7; transform: scale(0.97); }
        }
      `}</style>
    </div>
  );
}
