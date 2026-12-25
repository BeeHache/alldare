import http from 'http';

const parsedUrl = new URL(process.env.E2E_BASE_URL || 'http://127.0.0.1:3000');
const PORT = parseInt(process.env.MOCK_SERVER_PORT || parsedUrl.port || '3000', 10);

const server = http.createServer((req, res) => {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);

  // Default security headers
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');

  if (url.pathname === '/dashboard') {
    // Protected route redirect
    res.writeHead(302, { Location: '/login' });
    return res.end();
  }

  if (url.pathname === '/login' || url.pathname === '/auth/login') {
    res.writeHead(200);
    return res.end(`<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>Harborline Platform — Sign In</title>
</head>
<body style="margin: 0; padding: 20px; font-family: sans-serif;">
  <h1>Sign In</h1>
  <p>Continue with Single Sign-On (no password required):</p>
  <nav aria-label="Social Sign-On">
    <a href="/oauth2/authorization/google">Continue with Google</a>
    <a href="/oauth2/authorization/github">Continue with GitHub</a>
  </nav>
</body>
</html>`);
  }

  // Root / default landing
  res.writeHead(200);
  res.end(`<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Harborline Platform</title>
</head>
<body style="margin: 0; padding: 0; font-family: sans-serif; overflow-x: hidden;">
  <header style="background: #111; color: #fff; padding: 16px;">
    <h2>Harborline Platform</h2>
  </header>
  <main style="padding: 24px; max-width: 1200px; margin: 0 auto;">
    <p>Welcome to Harborline Platform.</p>
  </main>
</body>
</html>`);
});

server.listen(PORT, '127.0.0.1', () => {
  console.log(`E2E fallback mock server listening on http://127.0.0.1:${PORT}`);
});
