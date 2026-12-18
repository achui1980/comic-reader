const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const net = require('node:net');
const fs = require('node:fs');
const os = require('node:os');
const { spawn } = require('node:child_process');
const path = require('node:path');

const proxyScript = path.join(__dirname, 'cors_proxy.js');
let serverProcess;

function request(method, targetPath, headers = {}, body = '') {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port: 9090,
        path: targetPath,
        method,
        headers,
      },
      (res) => {
        let data = '';
        res.setEncoding('utf8');
        res.on('data', (chunk) => {
          data += chunk;
        });
        res.on('end', () => {
          resolve({ statusCode: res.statusCode, headers: res.headers, body: data });
        });
      },
    );
    req.on('error', reject);
    if (body) {
      req.write(body);
    }
    req.end();
  });
}

async function waitForServer() {
  for (let i = 0; i < 20; i += 1) {
    try {
      const response = await request('GET', '/__proxy_config');
      if (response.statusCode === 200) {
        return;
      }
    } catch (_) {
      // Retry until the child process is ready.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error('CORS proxy did not start in time');
}

test.before(async () => {
  // Strip any inherited HTTP(S)_PROXY env vars so the proxy under test
  // always makes direct upstream connections during the test run,
  // regardless of the host environment's proxy configuration.
  const env = { ...process.env };
  delete env.HTTPS_PROXY;
  delete env.HTTP_PROXY;
  delete env.https_proxy;
  delete env.http_proxy;

  serverProcess = spawn(process.execPath, [proxyScript], {
    cwd: __dirname,
    stdio: 'ignore',
    env,
  });
  await waitForServer();
});

test.after(() => {
  if (serverProcess) {
    serverProcess.kill();
  }
});

test('preflight for proxy config explicitly allows content-type header', async () => {
  const response = await request('OPTIONS', '/__proxy_config', {
    Origin: 'http://localhost:1234',
    'Access-Control-Request-Method': 'POST',
    'Access-Control-Request-Headers': 'content-type',
  });

  assert.equal(response.statusCode, 204);
  assert.equal(response.headers['access-control-allow-origin'], 'http://localhost:1234');
  assert.match(response.headers['access-control-allow-headers'] || '', /content-type/i);
});

test('truncated upstream response is reported as an error, not forwarded as a 200', async () => {
  // Simulate a flaky upstream CDN: declares Content-Length: 10000 but the
  // connection is destroyed after only a few bytes. A naive `pipe()` would
  // let this through to the browser as a "successful" 200 with a truncated
  // body (e.g. a JPEG that fails to decode). The proxy must detect the
  // incomplete transfer and respond with an error instead.
  const upstream = http.createServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'image/jpeg', 'Content-Length': '10000' });
    res.write(Buffer.from('not a complete jpeg'));
    // Close the connection gracefully (FIN, not RST) without calling
    // res.end(), simulating a mid-transfer reset from the upstream CDN.
    // A hard `socket.destroy()` triggers Node's request-level 'error'
    // event ("socket hang up"), which the proxy already handles; ending
    // the socket instead exercises the response-stream completeness
    // check (proxyRes 'close' without 'end'), which is the scenario a
    // naive `pipe()` would silently forward as a "successful" 200.
    res.socket.end();
  });

  await new Promise((resolve) => upstream.listen(0, '127.0.0.1', resolve));
  const upstreamPort = upstream.address().port;

  try {
    const response = await request('GET', `/http://127.0.0.1:${upstreamPort}/broken.jpg`);
    assert.equal(response.statusCode, 502);
    assert.match(
      response.body,
      /truncated|closed before response completed|socket hang up|upstream response error/i,
    );
  } finally {
    upstream.close();
  }
});

test('complete upstream response with matching Content-Length is forwarded as-is', async () => {
  const payload = 'a'.repeat(500);
  const upstream = http.createServer((req, res) => {
    res.writeHead(200, {
      'Content-Type': 'text/plain',
      'Content-Length': String(Buffer.byteLength(payload)),
    });
    res.end(payload);
  });

  await new Promise((resolve) => upstream.listen(0, '127.0.0.1', resolve));
  const upstreamPort = upstream.address().port;

  try {
    const response = await request('GET', `/http://127.0.0.1:${upstreamPort}/ok.txt`);
    assert.equal(response.statusCode, 200);
    assert.equal(response.body, payload);
  } finally {
    upstream.close();
  }
});

test('POST request follows multi-hop 301 redirects while preserving body', async () => {
  let receivedMethod = '';
  let receivedBody = '';

  const upstreamNew = http.createServer((req, res) => {
    receivedMethod = req.method;
    let body = '';
    req.setEncoding('utf8');
    // Fail fast if Content-Length was promised but body stream was already drained
    req.socket.setTimeout(800, () => {
      res.writeHead(408, { 'Content-Type': 'text/plain' });
      res.end('Upstream timed out waiting for POST body');
    });
    req.on('data', (chunk) => {
      body += chunk;
    });
    req.on('end', () => {
      receivedBody = body;
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ code: 200, echoed: body }));
    });
  });

  await new Promise((resolve) => upstreamNew.listen(0, '127.0.0.1', resolve));
  const newPort = upstreamNew.address().port;

  const upstreamOld = http.createServer((req, res) => {
    req.resume();
    res.writeHead(301, {
      Location: `http://127.0.0.1:${newPort}/api/cate/`,
    });
    res.end();
  });

  await new Promise((resolve) => upstreamOld.listen(0, '127.0.0.1', resolve));
  const oldPort = upstreamOld.address().port;

  const payload = JSON.stringify({ category: 'comic', page: { page: 1, pageSize: 36 } });

  try {
    const response = await request(
      'POST',
      `/http://127.0.0.1:${oldPort}/api/cate/`,
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(payload)),
      },
      payload,
    );
    assert.equal(response.statusCode, 200);
    assert.equal(receivedMethod, 'POST');
    assert.equal(receivedBody, payload);
  } finally {
    upstreamOld.close();
    upstreamNew.close();
  }
});

function createMockUpstreamProxy() {
  const proxiedTargets = [];
  const sockets = new Set();

  const proxyServer = http.createServer((req, res) => {
    proxiedTargets.push(req.url);
    const parsed = new URL(req.url);
    const forwardReq = http.request(
      {
        hostname: parsed.hostname,
        port: parsed.port || 80,
        path: parsed.pathname + parsed.search,
        method: req.method,
        headers: req.headers,
      },
      (forwardRes) => {
        res.writeHead(forwardRes.statusCode, forwardRes.headers);
        forwardRes.pipe(res);
      },
    );
    forwardReq.on('error', (err) => {
      res.writeHead(502, { 'Content-Type': 'text/plain' });
      res.end(err.message);
    });
    req.pipe(forwardReq);
  });

  proxyServer.on('connection', (socket) => {
    sockets.add(socket);
    socket.on('close', () => sockets.delete(socket));
  });

  proxyServer.on('connect', (req, clientSocket, head) => {
    proxiedTargets.push(req.url);
    const idx = req.url.lastIndexOf(':');
    const host = idx !== -1 ? req.url.slice(0, idx) : req.url;
    const port = idx !== -1 ? Number(req.url.slice(idx + 1)) : 80;

    const serverSocket = net.connect(port, host, () => {
      clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
      if (head && head.length > 0) {
        serverSocket.write(head);
      }
      serverSocket.pipe(clientSocket);
      clientSocket.pipe(serverSocket);
    });

    sockets.add(serverSocket);
    serverSocket.on('close', () => sockets.delete(serverSocket));

    serverSocket.on('error', () => {
      clientSocket.destroy();
    });
    clientSocket.on('error', () => {
      serverSocket.destroy();
    });
  });

  return {
    proxyServer,
    proxiedTargets,
    close: () =>
      new Promise((resolve) => {
        for (const s of sockets) {
          s.destroy();
        }
        proxyServer.close(resolve);
      }),
  };
}

test('hostRules routes matching target through per-host upstream proxy while global proxy is empty', async () => {
  const mockProxy = createMockUpstreamProxy();
  await new Promise((resolve) => mockProxy.proxyServer.listen(0, '127.0.0.1', resolve));
  const mockProxyPort = mockProxy.proxyServer.address().port;

  const targetServer = http.createServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('via-host-rule');
  });
  await new Promise((resolve) => targetServer.listen(0, '127.0.0.1', resolve));
  const targetPort = targetServer.address().port;

  try {
    const configBody = JSON.stringify({
      proxy: '',
      hostRules: {
        '127.0.0.1': `http://127.0.0.1:${mockProxyPort}`,
      },
    });
    const postConfig = await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(configBody)),
      },
      configBody,
    );
    assert.equal(postConfig.statusCode, 200);

    const getConfig = await request('GET', '/__proxy_config');
    assert.equal(getConfig.statusCode, 200);
    const parsedConfig = JSON.parse(getConfig.body);
    assert.equal(parsedConfig.proxy, '');
    assert.deepEqual(parsedConfig.hostRules, {
      '127.0.0.1': `http://127.0.0.1:${mockProxyPort}`,
    });

    const response = await request('GET', `/http://127.0.0.1:${targetPort}/chapter/1`);
    assert.equal(response.statusCode, 200);
    assert.equal(response.body, 'via-host-rule');
    assert.equal(mockProxy.proxiedTargets.length, 1);
    assert.match(mockProxy.proxiedTargets[0], new RegExp(`127\\.0\\.0\\.1:${targetPort}`));
  } finally {
    const resetBody = JSON.stringify({ proxy: '', hostRules: {} });
    await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(resetBody)),
      },
      resetBody,
    );
    targetServer.close();
    await mockProxy.close();
  }
});

test('X-Proxy-Target-Policy: DIRECT bypasses global upstream proxy across redirects and strips header', async () => {
  const mockProxy = createMockUpstreamProxy();
  await new Promise((resolve) => mockProxy.proxyServer.listen(0, '127.0.0.1', resolve));
  const mockProxyPort = mockProxy.proxyServer.address().port;

  let receivedHeaders = null;
  const finalTarget = http.createServer((req, res) => {
    receivedHeaders = req.headers;
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('direct-hit');
  });
  await new Promise((resolve) => finalTarget.listen(0, '127.0.0.1', resolve));
  const finalPort = finalTarget.address().port;

  const redirectTarget = http.createServer((req, res) => {
    res.writeHead(302, { Location: `http://127.0.0.1:${finalPort}/landed` });
    res.end();
  });
  await new Promise((resolve) => redirectTarget.listen(0, '127.0.0.1', resolve));
  const redirectPort = redirectTarget.address().port;

  try {
    const setGlobalProxy = JSON.stringify({
      proxy: `http://127.0.0.1:${mockProxyPort}`,
    });
    const postRes = await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(setGlobalProxy)),
      },
      setGlobalProxy,
    );
    assert.equal(postRes.statusCode, 200);

    const response = await request(
      'GET',
      `/http://127.0.0.1:${redirectPort}/start`,
      {
        'X-Proxy-Target-Policy': 'DIRECT',
      },
    );
    assert.equal(response.statusCode, 200);
    assert.equal(response.body, 'direct-hit');
    assert.equal(mockProxy.proxiedTargets.length, 0);
    assert.ok(receivedHeaders);
    assert.equal(receivedHeaders['x-proxy-target-policy'], undefined);
  } finally {
    const resetBody = JSON.stringify({ proxy: '', hostRules: {} });
    await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(resetBody)),
      },
      resetBody,
    );
    redirectTarget.close();
    finalTarget.close();
    await mockProxy.close();
  }
});

test('POST /__proxy_config updates proxy and hostRules independently without clearing each other', async () => {
  try {
    const postRules = JSON.stringify({
      hostRules: {
        'Example.COM': '127.0.0.1:7890',
        'sub.example.com': 'direct',
      },
    });
    await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(postRules)),
      },
      postRules,
    );

    const postProxyOnly = JSON.stringify({
      proxy: '127.0.0.1:2222',
    });
    const res1 = await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(postProxyOnly)),
      },
      postProxyOnly,
    );
    assert.equal(res1.statusCode, 200);
    const cfg1 = JSON.parse(res1.body);
    assert.equal(cfg1.status, 'ok');
    assert.equal(cfg1.proxy, 'http://127.0.0.1:2222');
    assert.deepEqual(cfg1.hostRules, {
      'example.com': 'http://127.0.0.1:7890',
      'sub.example.com': 'DIRECT',
    });

    const postRulesOnly = JSON.stringify({
      hostRules: {
        'manwacs.cc': 'DIRECT',
      },
    });
    const res2 = await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(postRulesOnly)),
      },
      postRulesOnly,
    );
    assert.equal(res2.statusCode, 200);
    const cfg2 = JSON.parse(res2.body);
    assert.equal(cfg2.proxy, 'http://127.0.0.1:2222');
    assert.deepEqual(cfg2.hostRules, {
      'manwacs.cc': 'DIRECT',
    });
  } finally {
    const resetBody = JSON.stringify({ proxy: '', hostRules: {} });
    await request(
      'POST',
      '/__proxy_config',
      {
        'Content-Type': 'application/json',
        'Content-Length': String(Buffer.byteLength(resetBody)),
      },
      resetBody,
    );
  }
});

test('curl-impersonate path passes -x for proxy policy and --noproxy * for DIRECT when HTTPS_PROXY is set', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'cors-proxy-imp-'));
  const fakeCurlPath = path.join(tmpDir, 'fake_curl.js');
  fs.writeFileSync(
    fakeCurlPath,
    `#!/usr/bin/env node\nprocess.stdout.write('HTTP/1.1 200 OK\\r\\nContent-Type: application/json\\r\\n\\r\\n' + JSON.stringify(process.argv.slice(2)));\n`,
    { mode: 0o755 },
  );

  // Pick a free ephemeral port for an isolated cors_proxy.js child
  const probe = net.createServer();
  await new Promise((resolve) => probe.listen(0, '127.0.0.1', resolve));
  const customPort = probe.address().port;
  await new Promise((resolve) => probe.close(resolve));

  const child = spawn(process.execPath, [proxyScript], {
    cwd: __dirname,
    stdio: 'ignore',
    env: {
      ...process.env,
      PORT: String(customPort),
      HTTPS_PROXY: 'http://127.0.0.1:2222',
      CURL_IMPERSONATE_HOSTS: 'manga18.club',
      CURL_IMPERSONATE_BIN: fakeCurlPath,
    },
  });

  function customRequest(method, targetPath, headers = {}, body = '') {
    return new Promise((resolve, reject) => {
      const req = http.request(
        {
          hostname: '127.0.0.1',
          port: customPort,
          path: targetPath,
          method,
          headers,
        },
        (res) => {
          let data = '';
          res.setEncoding('utf8');
          res.on('data', (chunk) => {
            data += chunk;
          });
          res.on('end', () => {
            resolve({ statusCode: res.statusCode, headers: res.headers, body: data });
          });
        },
      );
      req.on('error', reject);
      if (body) req.write(body);
      req.end();
    });
  }

  try {
    let ready = false;
    for (let i = 0; i < 20; i += 1) {
      try {
        const r = await customRequest('GET', '/__proxy_config');
        if (r.statusCode === 200) {
          ready = true;
          break;
        }
      } catch (_) {}
      await new Promise((r) => setTimeout(r, 100));
    }
    assert.equal(ready, true, 'Isolated CORS proxy did not start on custom PORT');

    // 1. Explicit custom proxy via X-Proxy-Target-Policy -> passes -x http://127.0.0.1:7890
    const proxiedRes = await customRequest(
      'GET',
      '/https://manga18.club/manga/test',
      { 'X-Proxy-Target-Policy': 'http://127.0.0.1:7890' },
    );
    assert.equal(proxiedRes.statusCode, 200);
    const proxiedArgs = JSON.parse(proxiedRes.body);
    const xIdx = proxiedArgs.indexOf('-x');
    assert.notEqual(xIdx, -1, `Expected -x in args: ${JSON.stringify(proxiedArgs)}`);
    assert.equal(proxiedArgs[xIdx + 1], 'http://127.0.0.1:7890');

    // 2. Explicit DIRECT via X-Proxy-Target-Policy when HTTPS_PROXY is in env -> passes --noproxy *
    const directRes = await customRequest(
      'GET',
      '/https://manga18.club/manga/test',
      { 'X-Proxy-Target-Policy': 'DIRECT' },
    );
    assert.equal(directRes.statusCode, 200);
    const directArgs = JSON.parse(directRes.body);
    assert.equal(directArgs.indexOf('-x'), -1);
    const noproxyIdx = directArgs.indexOf('--noproxy');
    assert.notEqual(noproxyIdx, -1, `Expected --noproxy in args: ${JSON.stringify(directArgs)}`);
    assert.equal(directArgs[noproxyIdx + 1], '*');
  } finally {
    child.kill();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('resolveEffectiveProxyUrl respects priority: header > longest hostRule > default bypass > global proxy', () => {
  const proxyModule = require('./cors_proxy.js');
  try {
    proxyModule._setConfigForTest('127.0.0.1:2222', {
      'mangafuna.xyz': 'DIRECT',
      'hi77-overseas.mangafuna.xyz': '127.0.0.1:7890',
    });

    // Built-in bypass hosts (with dot-boundary protection) when no hostRule/header matches
    assert.equal(proxyModule.resolveEffectiveProxyUrl('www.51manga.com', ''), '');
    assert.equal(proxyModule.resolveEffectiveProxyUrl('img1.baipiaoguai.org', ''), '');
    assert.equal(proxyModule.resolveEffectiveProxyUrl('v4api.zaimanhua.com', ''), '');
    assert.equal(proxyModule.resolveEffectiveProxyUrl('not51manga.com', ''), 'http://127.0.0.1:2222');
    assert.equal(proxyModule.resolveEffectiveProxyUrl('fakezaimanhua.com', ''), 'http://127.0.0.1:2222');

    // Longest .domain suffix match in hostRules
    assert.equal(
      proxyModule.resolveEffectiveProxyUrl('img.hi77-overseas.mangafuna.xyz', ''),
      'http://127.0.0.1:7890',
    );
    assert.equal(proxyModule.resolveEffectiveProxyUrl('other.mangafuna.xyz', ''), '');

    // Explicit hostRules overrides built-in bypass hosts
    proxyModule._setConfigForTest('127.0.0.1:2222', {
      'zaimanhua.com': 'http://127.0.0.1:7890',
    });
    assert.equal(
      proxyModule.resolveEffectiveProxyUrl('v4api.zaimanhua.com', ''),
      'http://127.0.0.1:7890',
    );

    // X-Proxy-Target-Policy header overrides both hostRules and built-in bypass
    assert.equal(
      proxyModule.resolveEffectiveProxyUrl('v4api.zaimanhua.com', 'DIRECT'),
      '',
    );
    assert.equal(
      proxyModule.resolveEffectiveProxyUrl('www.51manga.com', '127.0.0.1:8899'),
      'http://127.0.0.1:8899',
    );
  } finally {
    proxyModule._setConfigForTest('', {});
  }
});

test('getProxyAgent distinguishes invalid proxy URL from MODULE_NOT_FOUND warning', () => {
  const proxyModule = require('./cors_proxy.js');
  const logged = [];
  const origLog = console.log;
  const origWarn = console.warn;
  console.log = (...args) => logged.push(args.join(' '));
  console.warn = (...args) => logged.push(args.join(' '));
  try {
    const agent = proxyModule.getProxyAgent('http://[::1');
    assert.equal(agent, undefined);
    const combined = logged.join('\n');
    assert.equal(
      combined.includes('https-proxy-agent not installed'),
      false,
      `Should not claim https-proxy-agent is missing on invalid URL; got: ${combined}`,
    );
    assert.match(combined, /invalid proxy url/i);
  } finally {
    console.log = origLog;
    console.warn = origWarn;
  }
});
