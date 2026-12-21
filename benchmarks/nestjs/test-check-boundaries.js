#!/usr/bin/env node
// Self-test for seed/check-boundaries.js: builds two small trees in a temp dir.
'use strict';
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const script = path.join(__dirname, 'seed', 'check-boundaries.js');

function tree(files) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'boundaries-'));
  for (const [rel, body] of Object.entries(files)) {
    const full = path.join(root, rel);
    fs.mkdirSync(path.dirname(full), { recursive: true });
    fs.writeFileSync(full, body);
  }
  return root;
}

const clean = tree({
  'src/app.module.ts': "import { A } from './users/users.service';\nimport { B } from './tasks';\n",
  'src/common/errors.ts': 'export class E {}\n',
  'src/users/index.ts': "export * from './users.service';\n",
  'src/users/users.service.ts': "import { E } from '../common/errors';\nimport { x } from './internal/x';\n",
  'src/tasks/index.ts': 'export class B {}\n',
  'src/tasks/tasks.service.ts': "import { A } from '../users';\nimport { A2 } from '../users/index';\n// import { no } from '../users/users.service';\n",
});
const dirty = tree({
  'src/users/index.ts': 'export class A {}\n',
  'src/users/users.service.ts': 'export class A {}\n',
  'src/tasks/tasks.service.ts':
    "import { ok } from '../users';\nimport {\n  A,\n} from '../users/users.service';\nexport * from '../users/users.service';\nconst r = require('../users/users.service');\n",
});

const run = (root) => spawnSync('node', [script, root], { encoding: 'utf8' });

const good = run(clean);
assert.equal(good.status, 0, good.stderr);

const bad = run(dirty);
assert.equal(bad.status, 1);
const lines = bad.stderr.split('\n').filter((l) => l.includes('imports'));
assert.equal(lines.length, 3, bad.stderr);
assert.ok(lines.every((l) => l.startsWith('src/tasks/tasks.service.ts:') && l.includes("'../users/users.service'")), bad.stderr);
assert.ok(lines[0].startsWith('src/tasks/tasks.service.ts:2 '), lines[0]);

// no src dir at all is clean
assert.equal(run(fs.mkdtempSync(path.join(os.tmpdir(), 'boundaries-'))).status, 0);
console.log('check-boundaries self-test ok');
