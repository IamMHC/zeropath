import { LineChart, Line, XAxis, YAxis, Tooltip, ResponsiveContainer, CartesianGrid } from 'recharts';
import { theme } from '../styles/theme';
import type { PathMetric } from '../stores/connection';

interface MetricsChartProps {
  latencyHistory: number[];
  paths: PathMetric[];
}

export default function MetricsChart({ latencyHistory, paths }: MetricsChartProps) {
  const data = latencyHistory.map((ms, i) => ({ t: i, ms }));

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
      {/* Path cards */}
      {paths.length > 0 && (
        <div style={{ display: 'flex', gap: 8 }}>
          {paths.map((p) => (
            <div key={p.path_id} style={{
              flex: 1,
              padding: '8px 12px',
              background: theme.surface2,
              border: `1px solid ${theme.border}`,
              borderRadius: 8,
            }}>
              <div style={{ color: theme.muted, fontSize: 10, marginBottom: 4 }}>PATH {p.path_id}</div>
              <div style={{
                color: p.rtt_ms < 30 ? theme.success : p.rtt_ms < 80 ? theme.warning : theme.danger,
                fontFamily: 'JetBrains Mono, monospace',
                fontSize: 16,
                fontWeight: 700,
              }}>
                {p.rtt_ms}ms
              </div>
              <div style={{ color: theme.muted, fontSize: 10 }}>{p.loss_pct.toFixed(1)}% loss</div>
            </div>
          ))}
        </div>
      )}

      {/* Latency chart */}
      <div style={{
        background: theme.surface2,
        border: `1px solid ${theme.border}`,
        borderRadius: 8,
        padding: '12px 8px 4px',
      }}>
        <div style={{ color: theme.muted, fontSize: 11, marginBottom: 8, marginLeft: 8 }}>
          LATENCY (60s)
        </div>
        <ResponsiveContainer width="100%" height={80}>
          <LineChart data={data}>
            <CartesianGrid strokeDasharray="3 3" stroke={theme.border} />
            <XAxis dataKey="t" hide />
            <YAxis domain={[0, 'auto']} tick={{ fill: theme.muted, fontSize: 10 }} width={28} />
            <Tooltip
              contentStyle={{ background: theme.surface, border: `1px solid ${theme.border}`, borderRadius: 6 }}
              labelFormatter={() => ''}
              formatter={(v: number) => [`${v}ms`, 'latency']}
            />
            <Line
              type="monotone"
              dataKey="ms"
              stroke={theme.accent}
              strokeWidth={2}
              dot={false}
              animationDuration={200}
            />
          </LineChart>
        </ResponsiveContainer>
      </div>
    </div>
  );
}
