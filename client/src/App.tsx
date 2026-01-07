import { useEffect, useState } from 'react';
import { theme } from './styles/theme';
import Sidebar from './components/Sidebar';
import Login from './pages/Login';
import Dashboard from './pages/Dashboard';
import Servers from './pages/Servers';
import { useAuthStore } from './stores/auth';

function App() {
  const [page, setPage] = useState('dashboard');
  const { user, accessToken, init } = useAuthStore();

  useEffect(() => {
    init();
  }, []);

  if (!user || !accessToken) {
    return <Login />;
  }

  const plan = user.subscription?.is_trial ? 'trial' : user.subscription ? 'pro' : undefined;

  const renderPage = () => {
    switch (page) {
      case 'dashboard': return <Dashboard />;
      case 'servers':   return <Servers />;
      default:          return <Dashboard />;
    }
  };

  return (
    <div style={{
      display: 'flex',
      height: '100vh',
      background: theme.bg,
      color: theme.text,
      fontFamily: 'Inter, -apple-system, sans-serif',
      overflow: 'hidden',
      borderRadius: 12,
      border: `1px solid ${theme.border}`,
    }}>
      <Sidebar
        activePage={page}
        onNavigate={setPage}
        connected={false}
        userEmail={user.email}
        plan={plan}
      />
      <main style={{ flex: 1, display: 'flex', flexDirection: 'column', overflow: 'hidden' }}>
        {renderPage()}
      </main>
    </div>
  );
}

export default App;
