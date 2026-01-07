import { theme } from '../styles/theme';

interface SidebarProps {
  activePage: string;
  onNavigate: (page: string) => void;
  connected: boolean;
  userEmail?: string;
  plan?: string;
}

const pages = [
  { id: 'dashboard', icon: '⬡', label: 'Dashboard' },
  { id: 'servers',   icon: '◈', label: 'Servers' },
  { id: 'games',     icon: '◉', label: 'Games' },
  { id: 'settings',  icon: '◎', label: 'Settings' },
];

export default function Sidebar({ activePage, onNavigate, connected, userEmail, plan }: SidebarProps) {
  return (
    <aside style={{
      width: 64,
      background: theme.surface,
      borderRight: `1px solid ${theme.border}`,
      display: 'flex',
      flexDirection: 'column',
      alignItems: 'center',
      paddingTop: 24,
      paddingBottom: 16,
      gap: 8,
      userSelect: 'none',
    }}>
      {/* Logo */}
      <div style={{
        width: 36, height: 36,
        borderRadius: 10,
        background: `linear-gradient(135deg, ${theme.accent}, ${theme.accent2})`,
        display: 'flex', alignItems: 'center', justifyContent: 'center',
        fontSize: 16, fontWeight: 700, color: '#fff',
        marginBottom: 24,
        boxShadow: `0 0 16px ${theme.glow}`,
      }}>
        ZP
      </div>

      {/* Nav items */}
      {pages.map((p) => {
        const active = activePage === p.id;
        return (
          <button
            key={p.id}
            onClick={() => onNavigate(p.id)}
            title={p.label}
            style={{
              width: 42, height: 42,
              borderRadius: 10,
              border: active ? `1px solid ${theme.accent}40` : '1px solid transparent',
              background: active ? `${theme.accent}15` : 'transparent',
              color: active ? theme.accent : theme.muted,
              cursor: 'pointer',
              fontSize: 18,
              display: 'flex', alignItems: 'center', justifyContent: 'center',
              transition: 'all 0.15s ease',
              boxShadow: active ? `0 0 10px ${theme.glow}` : 'none',
            }}
          >
            {p.icon}
          </button>
        );
      })}

      {/* Spacer */}
      <div style={{ flex: 1 }} />

      {/* Connection status dot */}
      <div style={{
        width: 8, height: 8,
        borderRadius: '50%',
        background: connected ? theme.success : theme.muted,
        boxShadow: connected ? `0 0 8px ${theme.success}` : 'none',
        marginBottom: 8,
      }} />

      {/* Profile button */}
      <button
        onClick={() => onNavigate('profile')}
        title={userEmail ?? 'Profile'}
        style={{
          width: 32, height: 32,
          borderRadius: '50%',
          background: `linear-gradient(135deg, ${theme.accent2}, ${theme.accent})`,
          border: 'none',
          cursor: 'pointer',
          color: '#fff',
          fontSize: 12,
          fontWeight: 600,
        }}
      >
        {(userEmail?.[0] ?? 'U').toUpperCase()}
      </button>

      {plan && (
        <span style={{
          fontSize: 9,
          color: plan === 'pro' ? theme.accent : theme.muted,
          textTransform: 'uppercase',
          letterSpacing: 1,
        }}>
          {plan}
        </span>
      )}
    </aside>
  );
}
