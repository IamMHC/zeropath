import { useState } from 'react';
import { theme } from '../styles/theme';
import type { Server } from '../stores/connection';

interface ServerListProps {
  servers: Server[];
  selected?: Server | null;
  onSelect: (server: Server) => void;
}

export default function ServerList({ servers, selected, onSelect }: ServerListProps) {
  const [search, setSearch] = useState('');
  const [favorites, setFavorites] = useState<Set<string>>(new Set());

  const filtered = servers.filter((s) =>
    s.name.toLowerCase().includes(search.toLowerCase()) ||
    s.city.toLowerCase().includes(search.toLowerCase()),
  );

  const pingColor = (ms: number) =>
    ms < 30 ? theme.success : ms < 80 ? theme.warning : theme.danger;

  const toggleFav = (id: string, e: React.MouseEvent) => {
    e.stopPropagation();
    setFavorites((prev) => {
      const next = new Set(prev);
      next.has(id) ? next.delete(id) : next.add(id);
      return next;
    });
  };

  return (
    <div style={{ display: 'flex', flexDirection: 'column', height: '100%', gap: 8 }}>
      {/* Search */}
      <input
        value={search}
        onChange={(e) => setSearch(e.target.value)}
        placeholder="Search servers..."
        style={{
          background: theme.surface2,
          border: `1px solid ${theme.border}`,
          borderRadius: 8,
          padding: '8px 12px',
          color: theme.text,
          fontSize: 13,
          outline: 'none',
        }}
      />

      {/* Server cards */}
      <div style={{ flex: 1, overflowY: 'auto', display: 'flex', flexDirection: 'column', gap: 4 }}>
        {filtered.map((s) => {
          const ping = s.metrics?.avg_latency_ms ?? 0;
          const load = s.metrics?.load_pct ?? 0;
          const isSelected = selected?.id === s.id;
          const isFav = favorites.has(s.id);

          return (
            <div
              key={s.id}
              onClick={() => onSelect(s)}
              style={{
                padding: '10px 12px',
                borderRadius: 8,
                border: `1px solid ${isSelected ? theme.accent + '60' : theme.border}`,
                background: isSelected ? `${theme.accent}10` : theme.surface2,
                cursor: 'pointer',
                display: 'flex',
                alignItems: 'center',
                gap: 10,
                transition: 'all 0.15s ease',
                boxShadow: isSelected ? `0 0 8px ${theme.glow}` : 'none',
              }}
            >
              {/* Flag placeholder */}
              <span style={{ fontSize: 20 }}>
                {countryFlag(s.country)}
              </span>

              {/* Name + city */}
              <div style={{ flex: 1, minWidth: 0 }}>
                <div style={{ color: theme.text, fontSize: 13, fontWeight: 600, whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' }}>
                  {s.name}
                </div>
                <div style={{ display: 'flex', alignItems: 'center', gap: 6, marginTop: 4 }}>
                  {/* Load bar */}
                  <div style={{ flex: 1, height: 3, background: theme.border, borderRadius: 2, overflow: 'hidden' }}>
                    <div style={{
                      height: '100%',
                      width: `${Math.min(load, 100)}%`,
                      background: load < 50 ? theme.success : load < 80 ? theme.warning : theme.danger,
                      borderRadius: 2,
                    }} />
                  </div>
                  <span style={{ color: theme.muted, fontSize: 10 }}>{load}%</span>
                </div>
              </div>

              {/* Ping badge */}
              <span style={{
                color: pingColor(ping),
                fontFamily: 'JetBrains Mono, monospace',
                fontSize: 12,
                fontWeight: 600,
                minWidth: 40,
                textAlign: 'right',
              }}>
                {ping}ms
              </span>

              {/* Ping dot */}
              <div style={{
                width: 6, height: 6,
                borderRadius: '50%',
                background: pingColor(ping),
                boxShadow: `0 0 4px ${pingColor(ping)}`,
              }} />

              {/* Fav star */}
              <button
                onClick={(e) => toggleFav(s.id, e)}
                style={{
                  background: 'none',
                  border: 'none',
                  cursor: 'pointer',
                  color: isFav ? theme.warning : theme.muted,
                  fontSize: 14,
                  padding: 0,
                }}
              >
                {isFav ? '★' : '☆'}
              </button>
            </div>
          );
        })}
      </div>
    </div>
  );
}

function countryFlag(code: string): string {
  const flags: Record<string, string> = {
    US: '🇺🇸', DE: '🇩🇪', SG: '🇸🇬', JP: '🇯🇵', BR: '🇧🇷',
    GB: '🇬🇧', FR: '🇫🇷', NL: '🇳🇱', AU: '🇦🇺', CA: '🇨🇦',
  };
  return flags[code.toUpperCase()] ?? '🌐';
}
