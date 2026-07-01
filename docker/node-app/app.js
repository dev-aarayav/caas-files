const express = require('express');
const app = express();
const PORT = process.env.PORT || 3000;
const CLUSTER_NAME = process.env.CLUSTER_NAME || 'Unknown Cluster';
const NODE_ENV = process.env.NODE_ENV || 'development';

// ─── Middleware ────────────────────────────────────────────────────────────────

app.use(express.json());

// Simple request logger
app.use((req, res, next) => {
  const start = Date.now();
  res.on('finish', () => {
    const duration = Date.now() - start;
    console.log(
      JSON.stringify({
        method: req.method,
        path: req.path,
        status: res.statusCode,
        duration_ms: duration,
        timestamp: new Date().toISOString(),
      })
    );
  });
  next();
});

// ─── In-memory data store ──────────────────────────────────────────────────────

let products = [
  { id: 1, name: 'Office 365 License', category: 'software', price: 59.99, stock: 50 },
  { id: 2, name: 'Mobo ROG Strix', category: 'hardware', price: 249.99, stock: 12 },
  { id: 3, name: 'Notion License', category: 'software', price: 79.99, stock: 30 },
];
let nextId = 4;

// ─── Root UI ───────────────────────────────────────────────────────────────────

app.get('/', (req, res) => {
  res.send(`
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="UTF-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>API Demo App</title>
      <style>
        *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
        body {
          font-family: Arial, sans-serif;
          background: linear-gradient(135deg, #0f2027, #203a43, #2c5364);
          color: #e0e0e0;
          min-height: 100vh;
          display: flex;
          align-items: center;
          justify-content: center;
          padding: 24px;
        }
        .card {
          background: rgba(255,255,255,0.06);
          border: 1px solid rgba(255,255,255,0.1);
          border-radius: 16px;
          padding: 40px;
          max-width: 680px;
          width: 100%;
          backdrop-filter: blur(8px);
        }
        h1 { font-size: 1.8rem; color: #ffffff; margin-bottom: 4px; }
        .cluster { font-size: 1rem; color: #00e6a8; margin-bottom: 24px; }
        .badge {
          display: inline-block;
          background: rgba(0,230,168,0.15);
          border: 1px solid #00e6a8;
          color: #00e6a8;
          border-radius: 20px;
          padding: 2px 12px;
          font-size: 0.8rem;
          margin-bottom: 32px;
        }
        h2 { font-size: 1rem; color: #aaa; text-transform: uppercase;
             letter-spacing: 0.08em; margin-bottom: 12px; }
        .endpoint-grid { display: grid; gap: 8px; }
        .ep {
          display: grid;
          grid-template-columns: 60px 1fr;
          align-items: center;
          gap: 10px;
          background: rgba(255,255,255,0.04);
          border-radius: 8px;
          padding: 10px 14px;
          border-left: 3px solid transparent;
          font-size: 0.88rem;
        }
        .ep.GET    { border-color: #4caf50; }
        .ep.POST   { border-color: #2196f3; }
        .ep.PUT    { border-color: #ff9800; }
        .ep.DELETE { border-color: #f44336; }
        .method { font-weight: bold; font-size: 0.75rem; }
        .ep.GET    .method { color: #4caf50; }
        .ep.POST   .method { color: #2196f3; }
        .ep.PUT    .method { color: #ff9800; }
        .ep.DELETE .method { color: #f44336; }
        code { font-family: monospace; color: #ccc; }
        .meta { margin-top: 28px; font-size: 0.8rem; color: #666; border-top: 1px solid rgba(255,255,255,0.07); padding-top: 16px; }
      </style>
    </head>
    <body>
      <div class="card">
        <h1>API Demo App</h1>
        <div class="cluster">${CLUSTER_NAME}</div>
        <span class="badge">● RUNNING</span>

        <h2>API Endpoints — /api/v1</h2>
        <div class="endpoint-grid">
          <div class="ep GET">    <span class="method">GET</span>    <code>/health</code></div>
          <div class="ep GET">    <span class="method">GET</span>    <code>/ready</code></div>
          <div class="ep GET">    <span class="method">GET</span>    <code>/api/v1/products</code></div>
          <div class="ep GET">    <span class="method">GET</span>    <code>/api/v1/products/:id</code></div>
          <div class="ep POST">   <span class="method">POST</span>   <code>/api/v1/products</code></div>
          <div class="ep PUT">    <span class="method">PUT</span>    <code>/api/v1/products/:id</code></div>
          <div class="ep DELETE"> <span class="method">DELETE</span> <code>/api/v1/products/:id</code></div>
          <div class="ep GET">    <span class="method">GET</span>    <code>/api/v1/fail</code></div>
          <div class="ep GET">    <span class="method">GET</span>    <code>/api/v1/delay/:ms</code></div>
        </div>

        <div class="meta">
          Author: ${NODE_ENV} &nbsp;|&nbsp; Node: ${process.version} &nbsp;|&nbsp; PID: ${process.pid}
        </div>
      </div>
    </body>
    </html>
  `);
});

// ─── Health & Readiness ────────────────────────────────────────────────────────

app.get('/health', (req, res) => {
  res.status(200).json({
    status: 'UP',
    cluster: CLUSTER_NAME,
    uptime_seconds: Math.floor(process.uptime()),
    timestamp: new Date().toISOString(),
  });
});

app.get('/ready', (req, res) => {
  res.status(200).json({
    status: 'READY',
    timestamp: new Date().toISOString(),
  });
});

// ─── Products API — /api/v1/products ──────────────────────────────────────────

// GET all products (optional ?category= filter)
app.get('/api/v1/products', (req, res) => {
  const { category } = req.query;
  const result = category
    ? products.filter(p => p.category === category)
    : products;

  res.status(200).json({
    status: 'success',
    cluster: CLUSTER_NAME,
    count: result.length,
    data: result,
  });
});

// GET single product
app.get('/api/v1/products/:id', (req, res) => {
  const id = parseInt(req.params.id);
  if (isNaN(id)) return res.status(400).json({ status: 'error', message: 'Invalid ID format' });

  const product = products.find(p => p.id === id);
  if (!product) return res.status(404).json({ status: 'error', message: `Product ${id} not found` });

  res.status(200).json({ status: 'success', data: product });
});

// POST create product
app.post('/api/v1/products', (req, res) => {
  const { name, category, price, stock } = req.body;

  if (!name || !category || price === undefined) {
    return res.status(400).json({
      status: 'error',
      message: 'Missing required fields: name, category, price',
    });
  }
  if (typeof price !== 'number' || price < 0) {
    return res.status(400).json({ status: 'error', message: 'price must be a non-negative number' });
  }

  const product = { id: nextId++, name, category, price, stock: stock ?? 0 };
  products.push(product);

  res.status(201).json({ status: 'success', data: product });
});

// PUT update product
app.put('/api/v1/products/:id', (req, res) => {
  const id = parseInt(req.params.id);
  if (isNaN(id)) return res.status(400).json({ status: 'error', message: 'Invalid ID format' });

  const index = products.findIndex(p => p.id === id);
  if (index === -1) return res.status(404).json({ status: 'error', message: `Product ${id} not found` });

  const { name, category, price, stock } = req.body;
  if (price !== undefined && (typeof price !== 'number' || price < 0)) {
    return res.status(400).json({ status: 'error', message: 'price must be a non-negative number' });
  }

  products[index] = {
    ...products[index],
    ...(name     !== undefined && { name }),
    ...(category !== undefined && { category }),
    ...(price    !== undefined && { price }),
    ...(stock    !== undefined && { stock }),
  };

  res.status(200).json({ status: 'success', data: products[index] });
});

// DELETE product
app.delete('/api/v1/products/:id', (req, res) => {
  const id = parseInt(req.params.id);
  if (isNaN(id)) return res.status(400).json({ status: 'error', message: 'Invalid ID format' });

  const index = products.findIndex(p => p.id === id);
  if (index === -1) return res.status(404).json({ status: 'error', message: `Product ${id} not found` });

  products.splice(index, 1);
  res.status(200).json({ status: 'success', message: `Product ${id} deleted` });
});

// ─── Demo / Chaos Endpoints ────────────────────────────────────────────────────

// Simulated 500 — useful for demonstrating gateway error handling
app.get('/api/v1/fail', (req, res) => {
  res.status(500).json({
    status: 'error',
    message: 'Simulated backend failure',
    cluster: CLUSTER_NAME,
    timestamp: new Date().toISOString(),
  });
});

// Simulated latency — useful for demonstrating timeouts and retries
app.get('/api/v1/delay/:ms', async (req, res) => {
  const delay = Math.min(parseInt(req.params.ms) || 1000, 10000); // cap at 10s
  await new Promise(resolve => setTimeout(resolve, delay));
  res.status(200).json({
    status: 'success',
    message: `Response delayed by ${delay}ms`,
    cluster: CLUSTER_NAME,
    timestamp: new Date().toISOString(),
  });
});

// ─── Global error handler ──────────────────────────────────────────────────────

// eslint-disable-next-line no-unused-vars
app.use((err, req, res, next) => {
  console.error(JSON.stringify({ error: err.message, stack: err.stack, timestamp: new Date().toISOString() }));
  res.status(500).json({
    status: 'error',
    message: NODE_ENV === 'production' ? 'Internal server error' : err.message,
  });
});

// ─── Start ─────────────────────────────────────────────────────────────────────

app.listen(PORT, () => {
  console.log(JSON.stringify({
    event: 'server_start',
    port: PORT,
    cluster: CLUSTER_NAME,
    env: NODE_ENV,
    timestamp: new Date().toISOString(),
  }));
});
