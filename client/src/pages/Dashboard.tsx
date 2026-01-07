import { useEffect } from 'react';
import { theme } from '../styles/theme';
import ConnectionOrb from '../components/ConnectionOrb';
import MetricsChart from '../components/MetricsChart';
import { useConnectionStore } from '../stores/connection';
import { useAuthStore } from '../stores/auth';

export default function Dashboard() {
  const { vpnState, selectedServer, paths, latencyHistory, tunnelMode, connect, disconnect, setTunnelMode, pollStatus, error } = useConnectionStore();
  const { accessToken } = useAuthStore();

  const avgPing = paths.length
    ? Math.round(paths.reduce((s, p) => s + p.rtt_ms, 0) / paths.length)
    : undefined;

  const handleOrbClick = async () => {
    if (vpnState === 'tunneling') {
      await disconnect();
    } else if (vpnState === 'idle' && selectedServer && accessToken) {
      await connect(accessToken);
    }
  };

  // poll daemon status every second when connected
  useEffect(() => {
    if (vpnState !== 'tunneling') return;
    const id = setInterval(pollStatus, 1000);
    return () => clearInterval(id);
  }, [vpnState, pollStatus]);

  return (
    <div style={{
      flex: 1,
      display: 'flex',
      flexDirection: 'column',
      gap: 20,
      padding: 24,
      overflowY: 'auto',
      fontFamily: 'Inter, sans-serif',
    }}>
      {/* Connection orb - center */}
      <div style={{ display: 'flex', justifyContent: 'center', paddingTop: 16 }}>
        <ConnectionOrb
          state={vpnState}
          serverName={selectedServer?.name}
          ping={avgPing}
          onClick={handleOrbClick}
        />
      </div>

      {/* Tunnel mode toggle */}
      <div style={{
        display: 'flex',
        background: theme.surface2,
        border: `1px solid ${theme.border}`,
        borderRadius: 8,
        overflow: 'hidden',
      }}>
        {(['full', 'app'] as const).map((m) => (
          <button
            key={m}
            onClick={() => setTunnelMode(m)}
            style={{
              flex: 1,
              padding: '8px',
              border: 'none',
              background: tunnelMode === m ? `${theme.accent}20` : 'transparent',
              color: tunnelMode === m ? theme.accent : theme.muted,
              cursor: 'pointer',
              fontSize: 12,
              fontWeight: 600,
              letterSpacing: 0.5,
              borderBottom: tunnelMode === m ? `2px solid ${theme.accent}` : '2px solid transparent',
            }}
          >
            {m === 'full' ? 'FULL PC' : 'APP ONLY'}
          </button>
        ))}
      </div>

      {/* Metrics */}
      {vpnState === 'tunneling' && (
        <MetricsChart latencyHistory={latencyHistory} paths={paths} />
      )}

      {/* Multipath status */}
      {vpnState === 'tunneling' && paths.length > 0 && (
        <div style={{
          background: theme.surface2,
          border: `1px solid ${theme.border}`,
          borderRadius: 8,
          padding: '12px 16px',
        }}>
          <div style={{ color: theme.muted, fontSize: 11, marginBottom: 10, fontWeight: 600, letterSpacing: 0.5 }}>
            MULTIPATH STATUS
          </div>
          {paths.map((p) => (
            <div key={p.path_id} style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 6 }}>
              <span style={{ color: theme.muted, fontSize: 11, minWidth: 50 }}>PATH {p.path_id}</span>
              <div style={{ flex: 1, height: 4, background: theme.border, borderRadius: 2 }}>
                <div style={{
                  height: '100%',
                  width: `${Math.min(100, Math.max(5, 100 - p.rtt_ms))}%`,
                  background: p.rtt_ms < 30 ? theme.success : p.rtt_ms < 80 ? theme.warning : theme.danger,
                  borderRadius: 2,
                  transition: 'width 0.5s ease',
                }} />
              </div>
              <span style={{
                fontFamily: 'JetBrains Mono, monospace',
                fontSize: 12,
                color: p.rtt_ms < 30 ? theme.success : p.rtt_ms < 80 ? theme.warning : theme.danger,
                minWidth: 40,
                textAlign: 'right',
              }}>
                {p.rtt_ms}ms
              </span>
            </div>
          ))}
        </div>
      )}

      {/* Error display */}
      {error && (
        <div style={{
          background: `${theme.danger}18`,
          border: `1px solid ${theme.danger}40`,
          borderRadius: 8,
          padding: '10px 14px',
          color: theme.danger,
          fontSize: 12,
          fontFamily: 'JetBrains Mono, monospace',
          wordBreak: 'break-all',
        }}>
          {error}
        </div>
      )}

      {/* No server selected hint */}
      {vpnState === 'idle' && !selectedServer && !error && (
        <div style={{
          textAlign: 'center',
          color: theme.muted,
          fontSize: 13,
          padding: 16,
        }}>
          Select a server from the Servers tab to connect
        </div>
      )}
    </div>
  );
}
