export const theme = {
  bg:       '#07090f',
  surface:  '#0d1117',
  surface2: '#111827',
  border:   '#1e2a3a',
  accent:   '#00d4ff',
  accent2:  '#7c3aed',
  success:  '#00ff88',
  warning:  '#fbbf24',
  danger:   '#ff4444',
  text:     '#e2e8f0',
  muted:    '#64748b',
  glow:     'rgba(0, 212, 255, 0.15)',
  glowGreen: 'rgba(0, 255, 136, 0.15)',
} as const;

export type Theme = typeof theme;

// CSS-in-JS helper for glow box shadows
export const glowShadow = (color: string, size = 20) =>
  `0 0 ${size}px ${color}`;

export const styles = {
  card: {
    background: theme.surface,
    border: `1px solid ${theme.border}`,
    borderRadius: 12,
  },
  glassCard: {
    background: 'rgba(13, 17, 23, 0.85)',
    backdropFilter: 'blur(12px)',
    border: `1px solid ${theme.border}`,
    borderRadius: 12,
  },
} as const;
