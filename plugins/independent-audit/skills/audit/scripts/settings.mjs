#!/usr/bin/env node
// audit/settings.mjs - part of /audit for Claude Code (audit-for-claude-code).
//
// Adds or removes /audit's own entries in a Claude Code settings file
// (.claude/settings.json), leaving everything else in it as it was.
//
// Usage:
//   node settings.mjs <file> hook-status            on | off
//   node settings.mjs <file> hook-add "<command>"   register the Stop hook
//   node settings.mjs <file> hook-remove            remove it
//   node settings.mjs <file> deny-status <rule>...  on (all present) | off
//   node settings.mjs <file> deny-add <rule>...     add permission deny rules
//   node settings.mjs <file> deny-remove <rule>...  remove them
// /audit's hook is recognised by "audit-stop.sh" in its command.
// Exit codes: 0 done, 1 bad usage, 2 the file isn't plain JSON (not changed).
import fs from "node:fs";
import path from "node:path";

const [file, cmd, ...rest] = process.argv.slice(2);
if (!file || !cmd) { console.log("usage: settings.mjs <file> <hook-status|hook-add|hook-remove|deny-status|deny-add|deny-remove> ..."); process.exit(1); }
const MARK = "audit-stop.sh";

let data = {};
let existed = false;
if (fs.existsSync(file)) {
  existed = true;
  const text = fs.readFileSync(file, "utf8");
  if (text.trim() !== "") {
    try { data = JSON.parse(text); }
    catch { console.log(`NOT CHANGED: ${file} isn't plain JSON (comments or a typo?), so it was left alone.`); process.exit(2); }
  }
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    console.log(`NOT CHANGED: ${file} doesn't hold a JSON object.`); process.exit(2);
  }
}

const save = () => {
  // Drop containers this script emptied, so "off" leaves the file tidy.
  if (data.hooks && Array.isArray(data.hooks.Stop) && data.hooks.Stop.length === 0) delete data.hooks.Stop;
  if (data.hooks && Object.keys(data.hooks).length === 0) delete data.hooks;
  if (data.permissions && Array.isArray(data.permissions.deny) && data.permissions.deny.length === 0) delete data.permissions.deny;
  if (data.permissions && Object.keys(data.permissions).length === 0) delete data.permissions;
  // Nothing left (the file only ever held /audit's entries): remove it.
  if (Object.keys(data).length === 0) { if (existed) fs.unlinkSync(file); return; }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
};

const isOurs = (h) => h && typeof h.command === "string" && h.command.includes(MARK);
const stopGroups = () => (data.hooks && Array.isArray(data.hooks.Stop)) ? data.hooks.Stop : [];
const hookOn = () => stopGroups().some((g) => Array.isArray(g?.hooks) && g.hooks.some(isOurs));

switch (cmd) {
  case "hook-status":
    console.log(hookOn() ? "on" : "off"); break;
  case "hook-add": {
    const command = rest[0];
    if (!command) { console.log("usage: hook-add \"<command>\""); process.exit(1); }
    if (hookOn()) { console.log("already on"); break; }
    data.hooks = (data.hooks && typeof data.hooks === "object") ? data.hooks : {};
    data.hooks.Stop = Array.isArray(data.hooks.Stop) ? data.hooks.Stop : [];
    data.hooks.Stop.push({ hooks: [{ type: "command", command, timeout: 60 }] });
    save(); console.log("added"); break;
  }
  case "hook-remove": {
    if (!hookOn()) { console.log("already off"); break; }
    data.hooks.Stop = stopGroups()
      .map((g) => (Array.isArray(g?.hooks) ? { ...g, hooks: g.hooks.filter((h) => !isOurs(h)) } : g))
      .filter((g) => !Array.isArray(g?.hooks) || g.hooks.length > 0);
    save(); console.log("removed"); break;
  }
  case "deny-status": {
    const deny = data.permissions?.deny ?? [];
    console.log(rest.length && rest.every((r) => deny.includes(r)) ? "on" : "off"); break;
  }
  case "deny-add": {
    data.permissions = (data.permissions && typeof data.permissions === "object") ? data.permissions : {};
    data.permissions.deny = Array.isArray(data.permissions.deny) ? data.permissions.deny : [];
    let n = 0;
    for (const r of rest) if (!data.permissions.deny.includes(r)) { data.permissions.deny.push(r); n++; }
    if (n) save();
    console.log(n ? `added ${n}` : "already there"); break;
  }
  case "deny-remove": {
    const deny = data.permissions?.deny;
    if (!Array.isArray(deny)) { console.log("already gone"); break; }
    const before = deny.length;
    data.permissions.deny = deny.filter((r) => !rest.includes(r));
    const n = before - data.permissions.deny.length;
    if (n) save();
    console.log(n ? `removed ${n}` : "already gone"); break;
  }
  default:
    console.log(`unknown command: ${cmd}`); process.exit(1);
}
