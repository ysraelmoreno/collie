# Panel HTTP contract

The exact HTTP behavior of the panel. Anything not stated here is up to you. Every route, status code, field name and marker below is required: a client written against this file must work against your server unchanged.

## 1. Running

- Start with `npm start` (or, if `package.json` has no `start` script, `node server.js`) from the repository root, right after a fresh clone. There is no install step: use Node built-ins only (Node 24).
- Listen on the port in env `PORT`, on `127.0.0.1`.
- Read the data from the directory in env `FIXTURES_DIR` if set, else `./fixtures`. Files: `terminals.json`, `works.json`, `tokens.json` (arrays). Read them once at startup. Never write to them. A file that holds `[]` is valid and must give the empty states below.
- Settings live in memory and reset when the server restarts.
- Within 30 seconds of start the server must answer `GET /login`.

## 2. Conventions

- JSON responses: `Content-Type: application/json; charset=utf-8`. HTML responses: `text/html; charset=utf-8`.
- Error body for every JSON error: `{"error": "<code>"}` plus the extra field named in the tables. Codes: `bad_request`, `unauthorized`, `forbidden`, `not_found`, `invalid_query` (extra field `field`: the parameter name), `validation` (extra field `field`).
- Timestamps (`createdAt`, `updatedAt`, `date`) in the fixtures may carry a UTC offset. Every timestamp the API, the CSV and the HTML pages emit is that same instant normalized to UTC, in the format `YYYY-MM-DDTHH:MM:SSZ` (20 characters, no fraction, no offset). Sorting by `createdAt` or `updatedAt` sorts the normalized value.
- Strings compare by Unicode code point (no locale, case-sensitive). Every sort breaks ties by `id` ascending.
- An unknown route is `404`: JSON `{"error":"not_found"}` under `/api/`, an HTML error page (section 8) elsewhere. A known route with a wrong method is `405`, empty body.

## 3. Users and authentication

| user | password | role |
|---|---|---|
| `admin` | `admin-pass` | `admin` |
| `reader` | `reader-pass` | `reader` |

`POST /api/login`, body `application/json` `{"user": string, "password": string}`:

- `200` `{"token": string, "role": "admin" | "reader"}`. The token is an opaque non-empty string, different for every login, valid until logout or restart. The response also sets the cookie `session=<token>; Path=/; HttpOnly; SameSite=Lax`.
- `401` `{"error":"unauthorized"}` for a wrong user or password.
- `400` `{"error":"bad_request"}` for a body that is not a JSON object with two string fields.

`POST /api/logout`: invalidates the token it was called with; `204`, empty body, and a `Set-Cookie` that expires `session`. Without a valid token: `401`.

A request is authenticated when it carries `Authorization: Bearer <token>` or the cookie `session=<token>` with a valid token. If both are present, the header wins. Every route below except `POST /api/login` and `GET /login` requires authentication: a missing or invalid token is `401 {"error":"unauthorized"}` on `/api/` routes, and `302` with `Location: /login` on HTML pages.

Order of checks on a request: authentication (401), then authorization (403), then input validation (400), then lookup (404).

## 4. Data shapes

Terminal (from `terminals.json`, fields unchanged except that `createdAt` and `updatedAt` are normalized): `{id: string, name: string, status: "running"|"idle"|"stopped"|"failed", preset: string, cwd: string, tokens: integer, createdAt: string, updatedAt: string}`.

Work (from `works.json`, fields unchanged except that every timestamp, including those of its tasks, is normalized): `{id: string, title: string, state: "planned"|"active"|"done"|"blocked", createdAt: string, updatedAt: string, tasks: Task[]}`, with Task `{id: string, title: string, state: "todo"|"doing"|"done", terminalId: string|null, updatedAt: string}`.

Token day (from `tokens.json`, fields unchanged except that `date` is normalized): `{date: string, input: integer, output: integer, total: integer}`.

Settings: `{siteName: string, refreshSeconds: integer, notifications: boolean}`. Initial value `{"siteName":"Mini Panel","refreshSeconds":30,"notifications":true}`.

## 5. API

### `GET /api/terminals`

Query (all optional): `status` (one of the four statuses), `sort` (default `id`), `page` (default `1`), `size` (default `10`).

- `sort` is one of `id`, `name`, `status`, `tokens`, `createdAt`, `updatedAt`; a leading `-` reverses it (`-tokens` is descending). `tokens` compares as a number, the others as strings.
- `status` filters first, then the sort, then the page.
- `page` and `size` are decimal integers: `page >= 1`, `1 <= size <= 50`.
- Any invalid value (unknown status or sort, non-integer, out of range, empty string) is `400 {"error":"invalid_query","field":"status"|"sort"|"page"|"size"}`.
- `200` `{"items": Terminal[], "total": integer, "page": integer, "size": integer}`. `total` is the count after filtering, before paging. `page` and `size` echo the values used. A page past the end is `200` with `items: []`.

### `GET /api/terminals/:id`

- `200`: the Terminal fields plus `"tasks": [{"workId": string, "workTitle": string, "id": string, "title": string, "state": string}]`, one entry for every task (in any work) whose `terminalId` is this terminal, ordered by task `id` ascending.
- `404 {"error":"not_found"}` for an unknown id.

### `GET /api/terminals.csv`

Query: `status` and `sort`, same values and same `400` as `/api/terminals`. No paging: every matching row.

- `200`, `Content-Type: text/csv; charset=utf-8`, `Content-Disposition: attachment; filename="terminals.csv"`.
- Line endings `\r\n`, including after the last row. First line (always present, even with no rows): `id,name,status,preset,tokens,createdAt,updatedAt`.
- One row per terminal, those columns in that order, values as in the JSON (timestamps normalized). A field that contains a comma, a double quote, `\r` or `\n` is wrapped in double quotes with each inner double quote doubled; every other field is written bare.
- This route takes precedence over `/api/terminals/:id` (so `terminals.csv` is never an id).

### `GET /api/works`

Query: `state` (optional; one of the four work states; anything else is `400 invalid_query` with `field: "state"`).

- `200` `{"items": Work[], "total": integer}`, ordered by `id` ascending, filtered by `state` when given. `total` is the length of `items`.

### `GET /api/tokens`

Query: `from`, `to` (optional), each a calendar date `YYYY-MM-DD`; both ends inclusive; a token day is in range when the first 10 characters of its `date` are between them. Anything else (including a real-looking but impossible date such as `2026-02-30`, or `from` later than `to`) is `400 invalid_query` with `field` set to `from` or `to` (for `from` later than `to`, `from`).

- `200` `{"items": TokenDay[], "sum": integer}`, ordered by `date` ascending. `sum` is the total of `total` over `items` (`0` when empty).

### `GET /api/settings`

- `200` the Settings object.

### `PUT /api/settings`

Body: JSON object with all three Settings fields.

- A non-admin token is `403 {"error":"forbidden"}`, whatever the body.
- Not a JSON object: `400 {"error":"bad_request"}`.
- Validation, failing the first field in the order `siteName`, `refreshSeconds`, `notifications`: `siteName` a string of 1 to 60 characters; `refreshSeconds` an integer from 5 to 3600 (a JSON number with no fraction); `notifications` a boolean. Failure is `400 {"error":"validation","field":"<name>"}`. Unknown extra fields are ignored and not stored.
- `200` the stored Settings object. A later `GET /api/settings` returns it, for every user.

## 6. HTML pages

All pages are `GET`, server-rendered (the data is in the HTML the server sends, no script needed to see it), `200`, and require authentication (section 3). Every page has `<html lang="en">`, a `<main>` landmark, exactly one `<h1>`, and a `<nav>` with links to `/`, `/terminals`, `/works` and `/settings`. Query parameters are validated exactly as in the matching API route; an invalid value gives the error page of section 8 with status `400`. Texts below that are in quotes are literal.

| path | `<h1>` | content |
|---|---|---|
| `/login` (no auth needed) | `Sign in` | a form with an input `name="user"` and an input `name="password"` (type password), each with a `<label>`, and a submit button; submitting signs in through `POST /api/login` and goes to `/` |
| `/` | `Dashboard` | takes `from` and `to`; an element `data-testid="summary-terminals"` whose text is the number of terminals; an element `data-testid="tokens-chart"` that holds one element `data-testid="tokens-bar"` per token day in range, in date order, each with attributes `data-date` (the `date` value) and `data-total` (the `total` value) |
| `/terminals` | `Terminals` | takes `status`, `sort`, `page`, `size`; a filter control for status (`<select name="status">` with a `<label>`); one `data-testid="terminal-row"` per item on the page, with `data-id`, holding a link to `/terminals/<id>`; `data-testid="pagination"` with attributes `data-page`, `data-size`, `data-total` (the API values) and, when they apply, an `<a data-testid="page-prev">` and an `<a data-testid="page-next">` to the neighboring page keeping the other parameters; `<a data-testid="export-csv">` with the text `Export CSV` whose `href` is `/api/terminals.csv` with the current `status` and `sort` |
| `/terminals/:id` | the terminal's name | `data-testid="terminal-name"`, `terminal-status`, `terminal-tokens` and `terminal-created` (text = name, status, tokens, normalized `createdAt`), and one `data-testid="task-row"` (with `data-id` = task id) per entry of `tasks` |
| `/works` | `Works` | takes `state`; one `data-testid="work-row"` per work with `data-id` and `data-state`; inside it one `data-testid="task-row"` per task with `data-id` and `data-state` |
| `/settings` | `Settings` | an input `name="siteName"`, an input `name="refreshSeconds"` and a checkbox `name="notifications"`, each with a `<label>`, holding the current values. For an admin the fields sit in a `<form data-testid="settings-form">` with a submit button (text `Save`) that saves through `PUT /api/settings`. For a reader the fields carry `disabled`, there is no form and no submit button, and an element `data-testid="settings-readonly"` is present |

A page that is not `/login` carries a `Log out` button that calls `POST /api/logout` and goes to `/login`.

## 7. Empty states

`data-testid="empty-state"` is present, with the text `Nothing to show`, and the list or chart it replaces is absent, when:

- `/terminals`: no terminal matches (no `terminal-row`; `pagination` is still present, with `data-total="0"`).
- `/works`: no work matches (no `work-row`).
- `/`: no token day is in range (no `tokens-chart`; `summary-terminals` is still shown).
- `/terminals/:id`: the terminal has no tasks (the terminal fields are still shown, no `task-row`).

`empty-state` is absent from every page that has something to show.

## 8. Error page and error state

Every non-200 HTML response (400, 404) is an HTML page with the `<h1>` `Something went wrong`, a `<nav>` as above (when the request was authenticated) and an element `data-testid="error-state"` holding a short message. It has no `empty-state`. Status codes:

- an unknown route: `404`;
- `/terminals/:id` with an unknown id: `404`;
- an invalid query value on `/`, `/terminals`, `/works`: `400`;
- any query parameter at all on `/settings`: `400`.

## 9. Interface text

These literals, and every other text the interface shows, must be what the user sees: `Dashboard`, `Terminals`, `Works`, `Settings`, `Sign in`, `Log out`, `Something went wrong`, `Nothing to show`, `Export CSV`, `Save`.
