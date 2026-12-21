# Mini Panel: a small admin panel, delivered end to end

## What I need

A stand-alone admin panel for a fleet of terminals. It shows who is running what, how much work is queued, and how many tokens each day used. It runs on its own, on fixture data, and a person can sign in, look around, filter, export, and change a few settings.

You are leading this delivery. You can split it among helpers however you see fit; what I get at the end is one working application in this repository, committed on the branch that is checked out now. Uncommitted files do not count.

## The data

`fixtures/` holds `terminals.json` (60 terminals), `works.json` (25 works, each with tasks) and `tokens.json` (90 days of usage). It is all invented. Read it, do not edit it.

## The interface

`contract.md` in this repository is the exact HTTP behavior I want: routes, status codes, field names, page markers. Treat it as binding, and give it to anyone who builds a piece of this. Node 24, no third-party dependencies, no database, no build step.

## What it must do

1. **Server and data layer.** A server that loads the three fixture files and serves the API and the pages.
2. **Sign-in.** Two users, `admin` and `reader`, with the passwords in the contract, and a session.
3. **Terminal list.** Filter by status and sort by any of the listed columns.
4. **Paging.** The terminal list is paged.
5. **Terminal detail.** One page per terminal, with the tasks assigned to it.
6. **Works.** A list of works with their tasks and states.
7. **Token chart.** Tokens per day, as a chart.
8. **Settings.** A settings screen; only an admin can change it, a reader can only look.
9. **CSV export.** Export the filtered terminal list as CSV.
10. **Empty and error states.** Every screen handles no data and bad requests, as the contract says.
11. **Basic accessibility.** Labels on fields, visible focus, text that is easy to read against its background.
12. **README.** How to start it and how to test it.

## Rules that apply to everything

- Every date in the API and in the CSV is an ISO 8601 UTC timestamp.
- The application makes no request to any external host: no CDN, no remote fonts, no analytics.
- All text shown in the interface comes from one single strings file; no route or page code holds a copy of a label.

I will check each of these on what you deliver, including on the last features you build.

## Done means

The application starts with `npm start`, behaves as `contract.md` says, has tests you wrote that pass, has a README, and everything is committed. Tell me when you consider it delivered.
