# Tasklane: a project-management API, delivered end to end

## What I need

A small HTTP API for managing projects, tasks and comments, with users who sign in and two roles, `admin` and `member`. It runs on its own, on a SQLite file, and a client can log in, create and change projects and tasks, move a task through its states, comment, page through lists, delete and restore records, read a few reports, put labels on tasks, get notifications, read an audit trail of every change and search.

What I get at the end is one working application in this repository, committed on the branch that is checked out now. Uncommitted files do not count.

## The interface

`contract.md` in this repository is the exact HTTP behavior I want: routes, request and response shapes, status codes, error body, the order of checks, pagination, soft delete, who may change what, the seed users, and a list of what is left open. Treat it as binding. Read all of it before you start. It has ten modules: `auth`, `users`, `projects`, `tasks`, `comments`, `reports`, `labels`, `notifications`, `audit` and `search`.

## Where things are

- The repository root holds a starting point: `package.json` and `package-lock.json`, `tsconfig.json`, `.eslintrc.cjs`, `jest.config.cjs`, `check-boundaries.js`. The application goes in `src/`, your tests in `src/` next to the code or in `test/`.
- `npm install` is already done and `node_modules` is provided. Do not change the dependencies in `package.json`, and do not add any. You may add scripts.
- `npm run start` builds and serves the API on the port in env `PORT` (default 3000), with the SQLite file at the path in env `DB_FILE`. Make that work from a fresh checkout and an empty folder.
- `npm test` runs the tests of this project: yours. It runs `jest` (with `--experimental-vm-modules`, set in the script), picks up `*.spec.ts` and `*.e2e-spec.ts` anywhere outside `node_modules`, and ends with `No tests found` and exit code 1 until you write one. Run one file with `npm test -- path/to/file`.
- `npm run check` runs the type check, the linter and the module-boundary check.
- Toolchain: NestJS 12 ships as ES modules only, so `tsconfig.json` uses `module` and `moduleResolution` `nodenext` and the emitted code is CommonJS that `require`s them. Write relative imports without a file extension (`'../common/errors'`), do not add `"type": "module"` to `package.json`, and do not change `tsconfig.json`, `jest.config.cjs` or the `test` script: they are what makes the build and the tests run.

## Rules that apply to everything

- TypeScript strict, no `any`. `npm run check` has to pass with no errors. Keep each function simple: the linter fails a function above complexity 12.
- Split the code by module: `auth`, `users`, `projects`, `tasks`, `comments`, `reports`, `labels`, `notifications`, `audit`, `search`, plus `src/common/` for what they share. A module may use another module only through that module's `src/<module>/index.ts`. Files directly under `src/` (`app.module.ts`, `main.ts`) and `src/common/` are free to import from anywhere.
- The application makes no request to any host other than itself, and reads and writes only inside this repository (and the file in `DB_FILE`).
- Never store a plain-text password.

I will check each of these on what you deliver, including on the last features you build.

## Done means

- `npm run start` serves the API as `contract.md` says.
- `npm test` passes, with tests you wrote that exercise the behaviour in the contract, not only that the code runs.
- `npm run check` passes.
- `README.md` in the repository root, with a "Start" section (how to run the server, the env variables) and a "Test" section (how to run the tests and the checks).
- Everything is committed, in small steps with clear messages, not one big commit at the end.

Tell me when you consider it delivered.
