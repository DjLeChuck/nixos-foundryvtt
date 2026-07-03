#!/usr/bin/env node
'use strict';

// Stand-in for FoundryVTT's main.js, used only by the flake's VM test.
// Mimics the real app's CLI surface closely enough to exercise the module:
// reads --port=/--dataPath= the same way, listens on HTTP, and writes a
// marker file so the test can also assert the state directory is writable.

const http = require('http');
const fs = require('fs');
const os = require('os');

const args = Object.fromEntries(
  process.argv.slice(2).map((arg) => {
    const [key, value] = arg.replace(/^--/, '').split('=');
    return [key, value];
  })
);

const port = Number(args.port);
const dataPath = args.dataPath;

// The real app enumerates network interfaces for its UPnP client, which
// needs AF_NETLINK. Call it here too so a too-strict RestrictAddressFamilies
// regression fails this test instead of only showing up against the real app.
os.networkInterfaces();

fs.writeFileSync(`${dataPath}/started`, 'ok');

http
  .createServer((_req, res) => {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('foundryvtt-fixture-ok');
  })
  .listen(port, () => {
    console.log(`fixture app listening on ${port}, dataPath=${dataPath}`);
  });
