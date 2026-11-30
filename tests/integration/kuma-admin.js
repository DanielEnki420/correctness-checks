// Drives a THROWAWAY Uptime Kuma 2.x over its Socket.IO API (the API its own
// web UI uses; there is no REST API for monitors). Runs inside the Kuma
// container with its bundled socket.io-client, so the test needs no extra
// dependency. Never point this at a real instance.
//
//   node - setup  USER PASS                  -> creates the admin account
//   node - add    USER PASS NAME TOKEN       -> prints the new monitor id
//   node - pause  USER PASS ID
//   node - beats  USER PASS ID               -> prints heartbeats as JSON lines
"use strict";
const { io } = require("/app/node_modules/socket.io-client");
const [cmd, user, pass, a, b] = process.argv.slice(2);
const s = io("http://127.0.0.1:3001", { transports: ["websocket"], reconnection: false });
const fail = (m) => { console.error("kuma-admin: " + m); process.exit(1); };
const call = (ev, ...args) => new Promise((res) => s.emit(ev, ...args, res));
setTimeout(() => fail("timeout"), 20000).unref();

async function login() {
  const r = await call("login", { username: user, password: pass, token: "" });
  if (!r.ok) fail("login: " + r.msg);
}

s.on("connect_error", (e) => fail("connect: " + e.message));
s.on("connect", async () => {
  if (cmd === "setup") {
    const r = await call("setup", user, pass);
    if (!r.ok) fail("setup: " + r.msg);
  } else if (cmd === "add") {
    await login();
    const r = await call("add", {
      type: "push", name: a, pushToken: b, active: true,
      interval: 60, retryInterval: 60, resendInterval: 0, maxretries: 0,
      upsideDown: false, accepted_statuscodes: ["200-299"],
      notificationIDList: {}, conditions: [],
      kafkaProducerBrokers: [], kafkaProducerSaslOptions: {}, rabbitmqNodes: [],
    });
    if (!r.ok) fail("add: " + r.msg);
    console.log(r.monitorID);
  } else if (cmd === "pause") {
    await login();
    const r = await call("pauseMonitor", Number(a));
    if (!r.ok) fail("pause: " + r.msg);
  } else if (cmd === "beats") {
    await login();
    const r = await call("getMonitorBeats", Number(a), 24);
    if (!r.ok) fail("beats: " + r.msg);
    for (const h of r.data) console.log(JSON.stringify({ status: h.status, msg: h.msg }));
  } else {
    fail("unknown command " + cmd);
  }
  s.close();
  process.exit(0);
});
