#!/usr/bin/env node
// Creates (or updates) the Vapi tools + "SmileCare Receptionist" assistant from vapi/*.json,
// points them at your n8n webhook through ngrok, and writes the ids into web/config.js.
//
//   node scripts/create-vapi-assistant.mjs
//
// Needs in .env:  VAPI_PRIVATE_KEY, VAPI_PUBLIC_KEY, PUBLIC_URL (your ngrok static domain)
// Running it again is safe: it updates the existing tools and assistant instead of duplicating them.

import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

function loadEnv() {
  const env = { ...process.env };
  const file = join(root, ".env");
  if (existsSync(file)) {
    for (const line of readFileSync(file, "utf8").split(/\r?\n/)) {
      const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/);
      if (m && !env[m[1]]) env[m[1]] = m[2].replace(/^["']|["']$/g, "");
    }
  }
  return env;
}

const env = loadEnv();
const KEY = env.VAPI_PRIVATE_KEY;
const PUBLIC_KEY = env.VAPI_PUBLIC_KEY;
let publicUrl = (env.PUBLIC_URL || "").trim();
if (!KEY) fail("Set VAPI_PRIVATE_KEY in .env (Vapi dashboard > API Keys > Private key).");
if (!publicUrl.startsWith("https://")) fail("Set PUBLIC_URL in .env to your ngrok https URL, e.g. https://cool-name.ngrok-free.app/");
if (!publicUrl.endsWith("/")) publicUrl += "/";
const serverUrl = publicUrl + "webhook/vapi";

function fail(msg) { console.error("✖ " + msg); process.exit(1); }

async function api(method, path, body) {
  const res = await fetch("https://api.vapi.ai" + path, {
    method,
    headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let data; try { data = JSON.parse(text); } catch { data = text; }
  if (!res.ok) throw new Error(`${method} ${path} -> ${res.status}: ${typeof data === "string" ? data : JSON.stringify(data)}`);
  return data;
}

const asList = (d) => (Array.isArray(d) ? d : d?.results || d?.data || []);

const toolsSpec = JSON.parse(readFileSync(join(root, "vapi", "tools.json"), "utf8"));
const assistantSpec = JSON.parse(readFileSync(join(root, "vapi", "assistant.json"), "utf8"));

console.log("→ n8n webhook for Vapi:", serverUrl);

// 1) Tools
const existingTools = asList(await api("GET", "/tool?limit=200"));
const toolIds = [];
for (const spec of toolsSpec) {
  const name = spec.function?.name;
  const match = existingTools.find((t) => (name ? t.function?.name === name : t.type === spec.type));
  if (spec.type === "function") spec.server = { url: serverUrl, timeoutSeconds: 20 };

  if (match) {
    if (spec.type === "function") {
      const { type, ...patch } = spec;
      await api("PATCH", `/tool/${match.id}`, patch);
    }
    toolIds.push(match.id);
    console.log(`  ✓ tool ${name || spec.type} updated (${match.id})`);
  } else {
    const created = await api("POST", "/tool", spec);
    toolIds.push(created.id);
    console.log(`  ✓ tool ${name || spec.type} created (${created.id})`);
  }
}

// 2) Assistant
const body = structuredClone(assistantSpec);
body.model.toolIds = toolIds;
body.server = { url: serverUrl, timeoutSeconds: 20 };

const assistants = asList(await api("GET", "/assistant?limit=100"));
const existing = assistants.find((a) => a.name === body.name);
let assistantId;
if (existing) {
  await api("PATCH", `/assistant/${existing.id}`, body);
  assistantId = existing.id;
  console.log(`✓ assistant updated: ${assistantId}`);
} else {
  const created = await api("POST", "/assistant", body);
  assistantId = created.id;
  console.log(`✓ assistant created: ${assistantId}`);
}

// 3) Write web/config.js
const cfgPath = join(root, "web", "config.js");
const cfgTemplate = join(root, "web", "config.example.js");
let cfg = readFileSync(existsSync(cfgPath) ? cfgPath : cfgTemplate, "utf8");
cfg = cfg.replace(/vapiAssistantId:\s*"[^"]*"/, `vapiAssistantId: "${assistantId}"`);
if (PUBLIC_KEY) cfg = cfg.replace(/vapiPublicKey:\s*"[^"]*"/, `vapiPublicKey: "${PUBLIC_KEY}"`);
writeFileSync(cfgPath, cfg);
console.log("✓ web/config.js updated" + (PUBLIC_KEY ? "" : " (add VAPI_PUBLIC_KEY to .env, or paste the public key into web/config.js yourself)"));
