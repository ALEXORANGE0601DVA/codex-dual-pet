import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdir, mkdtemp, rm, rmdir, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import test from "node:test";
import { fileURLToPath } from "node:url";

const accountScript = fileURLToPath(new URL("../plugin/plugins/balance/account.mjs", import.meta.url));

function startAccount(args, directory, extraEnv = {}) {
  const child = spawn(process.execPath, [accountScript, ...args], {
    cwd: directory,
    env: { SystemRoot: process.env.SystemRoot, CODEX_HOME: directory, ...extraEnv },
    stdio: ["ignore", "pipe", "pipe"],
    windowsHide: true,
  });
  child.stderr.resume();
  const reader = createInterface({ input: child.stdout });
  const lines = [];
  reader.on("line", (line) => lines.push(line));
  return {
    child,
    firstLine: once(reader, "line").then(([line]) => JSON.parse(line)),
    complete: once(child, "close").then(([code]) => ({ code, records: lines.map((line) => JSON.parse(line)) })),
  };
}

test("balance stream publishes identity before the request completes and rejects a switched account", { timeout: 10000 }, async () => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "pet-account-stream-"));
  const processes = [];
  let requests = 0;
  let incoming;
  const server = createServer((request, response) => { requests++; incoming({ request, response }); });
  try {
    server.listen(0, "127.0.0.1");
    await once(server, "listening");
    const env = { BALANCE_URL: `http://127.0.0.1:${server.address().port}/balance` };
    const authFile = path.join(directory, "auth.json");
    const originalKey = "fixture-original-secret";
    const changedKey = "fixture-new-secret";
    await writeFile(path.join(directory, "config.toml"), 'model_provider = "fixture"\nmodel = "mock-model"\n');
    const setKey = (key) => writeFile(authFile, JSON.stringify({ OPENAI_API_KEY: key }));
    const start = (...args) => {
      const stream = startAccount(args, directory, env);
      processes.push(stream.child);
      return stream;
    };
    const reply = (response) => response.end(JSON.stringify({
      is_available: true, balance_infos: [{ currency: "CNY", total_balance: "8", topped_up_balance: "6", granted_balance: "2" }],
    }));
    await setKey(originalKey);

    const legacySource = await start("--source-json").complete;
    assert.equal(legacySource.code, 0);
    assert.equal(legacySource.records.length, 1);
    assert.equal(requests, 0);

    let pending = new Promise((resolve) => { incoming = resolve; });
    const refresh = start("--stream-json");
    const source = await refresh.firstLine;
    assert.deepEqual(source, { type: "source", data: legacySource.records[0] });
    const initial = await pending;
    assert.equal(initial.request.headers.authorization, "Bearer " + originalKey);
    reply(initial.response);
    const success = await refresh.complete;
    assert.equal(success.code, 0);
    assert.equal(success.records.length, 2);
    assert.equal(success.records[1].type, "result");
    const result = success.records[1].data;
    assert.equal(result.source_id, source.data.source_id);
    assert.equal(result.data.balance_infos[0].total_balance, "8");
    assert.equal(requests, 1);

    pending = new Promise((resolve) => { incoming = resolve; });
    const switched = start("--stream-json");
    assert.deepEqual(await switched.firstLine, source);
    const inFlight = await pending;
    assert.equal(inFlight.request.headers.authorization, "Bearer " + originalKey);
    await setKey(changedKey);
    reply(inFlight.response);
    const failure = await switched.complete;
    assert.equal(failure.code, 1);
    assert.equal(failure.records.length, 2);
    const fault = failure.records[1];
    assert.equal(fault.type, "result");
    assert.match(fault.data.error, /已变化/);
    assert.notEqual(fault.data.source_id, source.data.source_id);
    assert.equal(fault.data.data, undefined);
    for (const record of [...success.records, ...failure.records]) {
      assert.doesNotMatch(JSON.stringify(record), /fixture-(?:original|new)-secret/);
    }

    pending = new Promise((resolve) => { incoming = resolve; });
    const legacy = start("--json");
    reply((await pending).response);
    const legacyResult = await legacy.complete;
    assert.equal(legacyResult.code, 0);
    assert.equal(legacyResult.records.length, 1);
    assert.equal(legacyResult.records[0].source_id, fault.data.source_id);
    assert.equal(legacyResult.records[0].data.balance_infos[0].total_balance, "8");
  } finally {
    for (const process of processes) {
      if (process.exitCode === null) process.kill();
    }
    server.closeAllConnections();
    if (server.listening) {
      server.close();
      await once(server, "close");
    }
    await rm(path.join(directory, "auth.json"), { force: true });
    await rm(path.join(directory, "config.toml"), { force: true });
    await rmdir(directory);
  }
});

test("quota stream keeps the regular payload from an isolated Codex app-server fixture", { timeout: 10000 }, async () => {
  const directory = await mkdtemp(path.join(os.tmpdir(), "pet-quota-stream-"));
  let refresh;
  try {
    await writeFile(path.join(directory, "config.toml"), 'model = "fixture-model"\n');
    await writeFile(path.join(directory, "auth.json"), JSON.stringify({ auth_mode: "chatgpt", tokens: { account_id: "fixture-account" } }));
    // The account module launches the supplied Node binary as "node app-server".
    await writeFile(path.join(directory, "app-server"), `
const readline = require("node:readline");
readline.createInterface({ input: process.stdin }).on("line", (line) => {
  const request = JSON.parse(line);
  if (request.id === undefined) return;
  let result = {};
  if (request.method === "account/read") result = { account: { type: "chatgpt" } };
  if (request.method === "account/rateLimits/read") result = {
    rateLimits: { planType: "Plus", primary: { usedPercent: 20, windowDurationMins: 300, resetsAt: 2000000000 } },
  };
  process.stdout.write(JSON.stringify({ id: request.id, result }) + "\\n");
});
`);
    refresh = startAccount(["--stream-json"], directory, { BALANCE_CODEX_PATH: process.execPath });
    const query = await refresh.complete;
    assert.equal(query.code, 0);
    assert.equal(query.records.length, 2);
    const [source, result] = query.records;
    assert.equal(source.type, "source");
    assert.equal(source.data.kind, "quota");
    assert.equal(result.type, "result");
    assert.equal(result.data.source_id, source.data.source_id);
    assert.equal(result.data.data.rateLimits.primary.usedPercent, 20);
    assert.equal(result.data.data.rateLimits.primary.resetsAt, 2000000000);

    if (process.platform === "win32") {
      // An invalid high-priority GUI hint must not displace a valid explicit CLI.
      const app = path.join(directory, "app");
      const gui = path.join(app, "Codex.exe");
      await mkdir(app);
      try {
        await writeFile(gui, "fixture");
        refresh = startAccount(["--stream-json"], directory, {
          BALANCE_CODEX_PATH: gui, CODEX_CLI_PATH: process.execPath, BALANCE_PET_CLI_PROBED: "1",
        });
        const fallback = await refresh.complete;
        assert.equal(fallback.code, 0);
        assert.deepEqual(fallback.records[1].data.data, result.data.data);
      } finally {
        await rm(gui, { force: true });
        await rmdir(app);
      }
    }
  } finally {
    if (refresh?.child.exitCode === null) refresh.child.kill();
    await rm(path.join(directory, "app-server"), { force: true });
    await rm(path.join(directory, "auth.json"), { force: true });
    await rm(path.join(directory, "config.toml"), { force: true });
    await rmdir(directory);
  }
});
