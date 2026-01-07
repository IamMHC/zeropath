import { useEffect } from 'react';
import { theme } from '../styles/theme';
import ServerList from '../components/ServerList';
import { useConnectionStore } from '../stores/connection';
import { useAuthStore } from '../stores/auth';

export default function Servers() {
  const { servers, selectedServer, selectServer, loadServers } = useConnectionStore();
  const { accessToken } = useAuthStore();

  useEffect(() => {
    if (accessToken) loadServers(accessToken);
  }, [accessToken]);

  return (
    <div style={{
      flex: 1,
      display: 'flex',
      flexDirection: 'column',
      padding: 24,
      gap: 16,
      fontFamily: 'Inter, sans-serif',
    }}>
      <h2 style={{ margin: 0, color: theme.text, fontSize: 16, fontWeight: 700 }}>
        Relay Servers
        <span style={{ color: theme.muted, fontWeight: 400, fontSize: 12, marginLeft: 8 }}>
          {servers.length} available
        </span>
      </h2>

      <ServerList
        servers={servers}
        selected={selectedServer}
        onSelect={selectServer}
      />
    </div>
  );
}
