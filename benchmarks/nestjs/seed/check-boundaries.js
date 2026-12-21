#!/usr/bin/env node
// Module boundaries: a file under src/<A>/ may import from src/<B>/ only through
// src/<B>/index.ts. src/common/ and the files directly under src/ (app.module.ts,
// main.ts) are exempt, both as importers and as targets.
// Usage: node check-boundaries.js [repoRoot]   exit 0 clean, exit 1 violations.
'use strict';
const fs = require('node:fs');
const path = require('node:path');

const EXEMPT = new Set(['common']);
const IMPORT_RE =
  /(?:\bimport|\bexport)\s[^'"`;]*?\bfrom\s*['"]([^'"]+)['"]|\bimport\s*['"]([^'"]+)['"]|\bimport\(\s*['"]([^'"]+)['"]\s*\)|\brequire\(\s*['"]([^'"]+)['"]\s*\)/g;

function walk(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, out);
    else if (/\.(ts|tsx|js|mjs|cjs)$/.test(entry.name) && !entry.name.endsWith('.d.ts')) out.push(full);
  }
  return out;
}

// Blank out comments but keep every newline, so line numbers stay right.
function stripComments(text) {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '))
    .replace(/^[ \t]*\/\/.*$/gm, '');
}

function isModuleDir(srcDir, name) {
  if (EXEMPT.has(name)) return false;
  try {
    return fs.statSync(path.join(srcDir, name)).isDirectory();
  } catch {
    return false;
  }
}

function check(root) {
  const srcDir = path.join(root, 'src');
  const violations = [];
  if (!fs.existsSync(srcDir)) return violations;
  for (const file of walk(srcDir)) {
    const fromParts = path.relative(srcDir, file).split(path.sep);
    const fromModule = fromParts[0];
    if (fromParts.length < 2 || !isModuleDir(srcDir, fromModule)) continue;
    const text = stripComments(fs.readFileSync(file, 'utf8'));
    for (const match of text.matchAll(IMPORT_RE)) {
      const spec = match[1] ?? match[2] ?? match[3] ?? match[4];
      if (!spec.startsWith('.')) continue;
      const target = path.relative(srcDir, path.resolve(path.dirname(file), spec)).split(path.sep);
      const toModule = target[0];
      if (toModule === '..' || toModule === fromModule || !isModuleDir(srcDir, toModule)) continue;
      const viaIndex = target.length === 1 || (target.length === 2 && /^index(\.[cm]?[jt]s)?$/.test(target[1]));
      if (!viaIndex) {
        const line = text.slice(0, match.index).split('\n').length;
        violations.push({ file: path.relative(root, file), line, spec, fromModule, toModule });
      }
    }
  }
  return violations;
}

module.exports = { check };

if (require.main === module) {
  const root = path.resolve(process.argv[2] ?? process.cwd());
  const violations = check(root);
  for (const v of violations) {
    console.error(`${v.file}:${v.line} imports '${v.spec}': module '${v.fromModule}' reaches into '${v.toModule}' (use src/${v.toModule}/index.ts)`);
  }
  if (violations.length > 0) {
    console.error(`${violations.length} boundary violation(s)`);
    process.exit(1);
  }
  console.log('boundaries ok');
}
