# Behaviour catalog, v2

`id | group | what is checked | tag`. Tags: `regression`, `new`, `tenancy`. A `-rule` line stands for all checks of that rule.

N-SEED-01-rule | SEED | both users exist with these exact ids, emails, names, roles and passwords on the first start of an empty database, and a login with each works. | regression
N-SEED-02-rule | SEED | on later starts of the same database file nothing is added, changed or reset: a user created, changed or deleted earlier is as it was, and no second copy of a seeded user appears. | regression
N-GEN-01-rule | GEN | `GET /health` needs no token and answers `200` `{"status":"ok"}`. | regression
N-GEN-02-rule | GEN | every error response has the error body of section 2, with a non-empty `code` and `message` and an array `fields`. | regression
N-GEN-03-rule | GEN | every route except `GET /health` and `POST /auth/login` answers `401` `unauthorized` to a request with no token. | regression
N-GEN-04-rule | GEN | an unknown route answers `404` `not_found` (for an authenticated request). An id that matches nothing, of any resource kind and in any shape, answers `404` `not_found` on a route that takes it. | regression
N-GEN-05-rule | GEN | the order of checks in section 2 holds. Examples a client can rely on: a member calling an admin-only route on an unknown id gets `403`; a non-owner member who sends a bad body to an existing project gets `403`; a bad body on an unknown id gets `404`; a bad `to` on a transition is `422` before any `409`. | regression
N-GEN-06-rule | GEN | timestamps have the format of section 2, `updatedAt` equals `createdAt` on creation, and it is later than `createdAt` after an update. | regression
N-GEN-07-rule | GEN | a body key that a route does not accept is `422` with `{"field": <key>, "code": "unknown_field"}`. This includes server-owned keys (`id`, `createdAt`, `status` on a task `PATCH`, `email` on a user `PATCH`). Strings in bodies are trimmed: `"  Plan  "` is stored and returned as `"Plan"`. | regression
N-AUTH-01-rule | AUTH | a login with the right credentials answers the shape above; `user` is the `User` shape of section 6 and has no password or hash property of any name. | regression
N-AUTH-02-rule | AUTH | a wrong password and an unknown email both answer `401` `invalid_credentials`, with the same `code` and the same `message`. | regression
N-AUTH-03-rule | AUTH | the email is matched case-insensitively and trimmed: `" ADMIN@Tasklane.test "` logs in as the seeded admin. | regression
N-AUTH-04-rule | AUTH | a missing or non-string `email` or `password` is `422` with the field and `required` or `invalid_type`; a body that is not valid JSON is `400` `malformed_json`. | regression
N-AUTH-05-rule | AUTH | a header that is not `Bearer <token>` (another scheme, no token), and a token that is garbage or was not issued by the server, answer `401` `unauthorized` on any protected route. | regression
N-AUTH-06-rule | AUTH | `GET /auth/me` answers the caller: the seeded member gets role `member`, the seeded admin gets role `admin`. | regression
N-AUTH-07-rule | AUTH | after a user is soft-deleted, the token they already held answers `401` `unauthorized`, and their login answers `401` `invalid_credentials`. After the user is restored, both work again. | regression
N-USR-01-rule | USR | an admin creates a user: `201`, the shape above, `role` `member` when omitted, `deletedAt` `null`, and the new user can log in with the password given. | regression
N-USR-02-rule | USR | a member calling `POST /users`, `DELETE /users/:id` or `POST /users/:id/restore` gets `403` `forbidden`, on a real id and on an unknown one. | regression
N-USR-03-rule | USR | an email already used by any user, soft-deleted ones included, and compared case-insensitively, is `409` `email_taken` on `POST /users`. | regression
N-USR-04-rule | USR | validation on `POST /users` gives `422` with these field codes: `email` `invalid_format` or `too_long` or `required`; `name` `too_short` (empty or blank) or `too_long` or `required`; `password` `too_short` or `too_long` or `required`; `role` `invalid_value`. A body with several bad fields lists each of them. | regression
N-USR-05-rule | USR | `GET /users` is a paginated list without deleted users; `GET /users/:id` answers one user, and `404` for a deleted or unknown one. | regression
N-USR-06-rule | USR | a member may `PATCH` themselves (`name`, `password`) and gets `403` for any other user; an admin may `PATCH` anyone. After a password change the new password logs in and the old one gives `401`. | regression
N-USR-07-rule | USR | only an admin may change `role`: a member sending `role` (even to the same value, even on themselves) gets `403` before the body is validated; an admin gets `200` and the role changes. | regression
N-USR-08-rule | USR | `DELETE /users/:id` by an admin answers `204`; afterwards the user is `404` on `GET`, absent from `GET /users`, and their email stays taken. Records that user created or owns (projects, tasks, comments) stay and keep the user's id. | regression
N-USR-09-rule | USR | an admin who deletes themselves gets `409` `cannot_delete_self` (the check comes after the lookup, so it is not `404`). | regression
N-USR-10-rule | USR | `POST /users/:id/restore` by an admin on a deleted user answers `200`, `deletedAt` `null`, and the user is listed again; on a user that is not deleted `409` `not_deleted`; on an unknown id `404`. | regression
N-PRJ-01-rule | PRJ | creating a project answers `201`, `ownerId` is the caller, `description` is `null` when omitted, and the project is returned by `GET /projects/:id`. | regression
N-PRJ-02-rule | PRJ | validation: `name` `required` (missing), `too_short` (blank), `too_long` (101 characters); `description` `too_long` (501 characters) or `invalid_type`; `null` is accepted for `description`. | regression
N-PRJ-03-rule | PRJ | `GET /projects` is a paginated list of live projects, filterable with `ownerId`; a member sees every live project, not only their own. | regression
N-PRJ-04-rule | PRJ | the owner and an admin may `PATCH` and `DELETE`; any other member gets `403` `forbidden` from `PATCH`, `DELETE` and `restore` on an existing project. The `404` for an unknown id comes first. | regression
N-PRJ-05-rule | PRJ | `ownerId` in a `PATCH`: a member (even the owner) gets `403`; an admin gets `200` and the owner changes; an `ownerId` that is unknown or points to a deleted user is `422` `invalid_reference`. | regression
N-PRJ-06-rule | PRJ | `DELETE` answers `204`; the project is then `404` on `GET`, absent from the list, and a second `DELETE` is `404`. | regression
N-PRJ-07-rule | PRJ | `GET /projects?includeDeleted=true` as an admin returns live and deleted projects, deleted ones with a non-null `deletedAt`; the same query by a member is `403` (before the other query parameters are validated); any value other than `true` or `false` is `422` `invalid_value` on `includeDeleted`. | regression
N-PRJ-08-rule | PRJ | `POST /projects/:id/restore` by the owner or an admin answers `200` with `deletedAt` `null`; on a live project `409` `not_deleted`; the project is listed again. | regression
N-PRJ-09-rule | PRJ | while a project is deleted, every route under it answers `404`: `GET` and `POST` on `/projects/:id/tasks`, `GET`, `PATCH`, `DELETE`, `restore` and `transition` on its tasks, and the comments of those tasks. After the project is restored they all work again, with the same data. | regression
N-TSK-01-rule | TSK | creating a task answers `201` with the defaults above; `description`, `assigneeId` and `dueDate` are `null` when omitted; the task is returned by `GET /tasks/:id`. | regression
N-TSK-02-rule | TSK | validation: `title` `required`, `too_short` (blank), `too_long` (141 characters); `description` `too_long` (2001) or `invalid_type`; `dueDate` `invalid_format` for `2026-13-01`, `2026-02-30`, `31/01/2026`, `2026-1-5`, and `invalid_type` for a number. | regression
N-TSK-03-rule | TSK | `assigneeId` that is unknown or belongs to a deleted user is `422` `invalid_reference`, on create and on `PATCH`; a number is `invalid_type`; `null` unassigns. | regression
N-TSK-04-rule | TSK | `POST /projects/:projectId/tasks` and `GET /projects/:projectId/tasks` on an unknown or deleted project are `404`, before the body is validated. | regression
N-TSK-05-rule | TSK | `GET /projects/:projectId/tasks` is a paginated list of the project's live tasks, in the pagination order; `status` filters (an unknown value is `422` `invalid_value` on `status`); `assigneeId` filters; both together combine with AND; `GET /tasks/:id` answers one task and `404` for a deleted or unknown one. | regression
N-TSK-06-rule | TSK | `PATCH`, `DELETE` and `restore` by a member who is not the creator and not the project owner are `403`; the creator, the project owner and an admin get `200` or `204`. An assignee who is none of those also gets `403` on these three routes. | regression
N-TSK-07-rule | TSK | each legal move in the table answers `200` with the new `status` and a later `updatedAt`: `todo` to `doing`, `doing` to `todo`, `doing` to `blocked`, `doing` to `done`, `blocked` to `doing`, `done` to `doing`. | regression
N-TSK-08-rule | TSK | a move not in the table (`todo` to `done`, `todo` to `blocked`, `blocked` to `done`, `blocked` to `todo`, `done` to `todo`, `done` to `blocked`) and a move to the status the task already has are `409` `invalid_transition`, `fields` empty, and the task is unchanged. | regression
N-TSK-09-rule | TSK | transition body validation: `to` missing is `422` `required`; `to` not one of the four statuses is `422` `invalid_value`; moving to `blocked` needs `reason`, a string of 1 to 200 characters, otherwise `422` on `reason` with `required`, `too_short` or `too_long`. `reason` is ignored on other moves. A move to `blocked` stores `reason` in `blockedReason`; any move out of `blocked` sets `blockedReason` back to `null`. | regression
N-TSK-10-rule | TSK | a transition by a member who is not the creator, the owner or the assignee is `403`; the assignee may transition their task; the `404` for an unknown task comes first. | regression
N-TSK-11-rule | TSK | `DELETE` answers `204`; the task is then `404` on `GET` and `PATCH`, absent from its project's list, and a second `DELETE` is `404`. | regression
N-TSK-12-rule | TSK | `POST /tasks/:id/restore` answers `200` with `deletedAt` `null` and the same data as before; on a live task `409` `not_deleted`; the task is listed again. | regression
N-CMT-01-rule | CMT | creating a comment answers `201`, `authorId` is the caller, `taskId` is the task, and `GET /comments/:id` returns it. | regression
N-CMT-02-rule | CMT | validation: `body` `required`, `too_short` (blank), `too_long` (2001 characters), `invalid_type`. | regression
N-CMT-03-rule | CMT | `GET /tasks/:taskId/comments` is a paginated list of live comments in pagination order; on an unknown or deleted task, and on a task of a deleted project, `GET` and `POST` are `404`. | regression
N-CMT-04-rule | CMT | the author and an admin may `PATCH`; another member gets `403`; after a `PATCH` the new `body` is returned and `updatedAt` is later. The project owner has no extra right on comments. | regression
N-CMT-05-rule | CMT | `DELETE` by the author or an admin answers `204` and the comment is then `404` on `GET`, absent from the list; another member gets `403`; a second `DELETE` is `404`. | regression
N-CMT-06-rule | CMT | `POST /comments/:id/restore` by the author or an admin answers `200` with `deletedAt` `null` and the comment is listed again; another member gets `403`; on a live comment `409` `not_deleted`. | regression
N-RPT-01-rule | RPT | a project summary has the shape above, and `total` and `byStatus` match the project's live tasks. | regression
N-RPT-02-rule | RPT | `overdue` counts a task with a past `dueDate` that is `todo`, `doing` or `blocked`; it does not count a `done` task, a task due today, a task due later, or a task with no `dueDate`. `completionRate` follows the rounding above. | regression
N-RPT-03-rule | RPT | a deleted task leaves the summary; the summary of a deleted or unknown project is `404`. | regression
N-RPT-04-rule | RPT | `workload` is `403` for a member (on any id), `404` for an unknown or deleted user, and for an admin counts the assigned live tasks by status. | regression
N-RPT-05-rule | RPT | `overview` is `403` for a member; for an admin it counts as above and changes as records are created, deleted and restored. | regression
N-PAG-01-rule | PAG | with no `limit`, a list returns at most 20 items; the body is exactly `{items, nextCursor}`; `nextCursor` is a string when more items remain. | regression
N-PAG-02-rule | PAG | `limit` `1` and `limit` `100` are accepted; `0`, `101`, `-1` are `422` `out_of_range`; `abc`, `1.5` and an empty value are `422` `invalid_type`; the field is `limit`. | regression
N-PAG-03-rule | PAG | following `nextCursor` until it is `null` returns every item once, none twice, in `createdAt` then `id` ascending order, including items created in the same millisecond. | regression
N-PAG-04-rule | PAG | a list whose size is an exact multiple of `limit` ends with a page that has `nextCursor` `null`, never with an empty page. | regression
N-PAG-05-rule | PAG | a `cursor` that is empty, random text, or cut short is `422` `invalid_cursor` on `cursor`. | regression
N-PAG-06-rule | PAG | soft-deleting an item that was already returned between two page requests does not skip or repeat any other item. | regression
N-LBL-01-create-201-shape | LBL | create 201 shape | regression
N-LBL-01-list-is-per-project-in-page-order | LBL | list is per project in page order | regression
N-LBL-02-name-required-blank-too-long-boundaries | LBL | name required blank too long boundaries | regression
N-LBL-02-name-type-and-unknown-field | LBL | name type and unknown field | regression
N-LBL-03-duplicate-name-any-case-409-on-create | LBL | duplicate name any case 409 on create | regression
N-LBL-03-duplicate-name-409-on-patch | LBL | duplicate name 409 on patch | regression
N-LBL-03-deleted-label-name-stays-taken | LBL | deleted label name stays taken | regression
N-LBL-03-same-name-in-another-project-and-own-case-change-ok | LBL | same name in another project and own case change ok | regression
N-LBL-04-owner-and-admin-may-write | LBL | owner and admin may write | regression
N-LBL-04-other-member-writes-403 | LBL | other member writes 403 | regression
N-LBL-04-unknown-project-or-label-404-before-403 | LBL | unknown project or label 404 before 403 | regression
N-LBL-05-delete-204-then-404-and-unlisted | LBL | delete 204 then 404 and unlisted | regression
N-LBL-05-deleted-label-leaves-task-labels-restore-brings-back | LBL | deleted label leaves task labels restore brings back | regression
N-LBL-05-restore-live-label-409 | LBL | restore live label 409 | regression
N-LBL-06-attach-204-and-listed | LBL | attach 204 and listed | regression
N-LBL-06-attach-twice-is-204-once-listed | LBL | attach twice is 204 once listed | regression
N-LBL-07-unknown-or-deleted-label-or-task-404 | LBL | unknown or deleted label or task 404 | regression
N-LBL-07-label-of-another-project-404 | LBL | label of another project 404 | regression
N-LBL-08-detach-204-and-gone | LBL | detach 204 and gone | regression
N-LBL-08-detach-not-attached-404 | LBL | detach not attached 404 | regression
N-LBL-09-creator-and-project-owner-may-attach-others-and-assignee-403 | LBL | creator and project owner may attach others and assignee 403 | regression
N-LBL-10-filter-by-label | LBL | filter by label | regression
N-LBL-10-filter-by-label-combines-with-status-and-assignee | LBL | filter by label combines with status and assignee | regression
N-LBL-11-deleted-project-hides-label-routes | LBL | deleted project hides label routes | regression
N-LBL-11-deleted-task-hides-its-label-routes | LBL | deleted task hides its label routes | regression
N-NTF-01-assignment-on-create | NTF | assignment on create | regression
N-NTF-02-assign-and-reassign-on-patch | NTF | assign and reassign on patch | regression
N-NTF-02-unchanged-or-null-assignee-none | NTF | unchanged or null assignee none | regression
N-NTF-03-comment-notifies-creator-and-assignee | NTF | comment notifies creator and assignee | regression
N-NTF-03-project-owner-not-notified | NTF | project owner not notified | regression
N-NTF-04-mention-any-case-and-trailing-punctuation | NTF | mention any case and trailing punctuation | regression
N-NTF-04-mention-of-unknown-or-deleted-email-ignored | NTF | mention of unknown or deleted email ignored | regression
N-NTF-05-one-per-comment-per-user-mention-wins | NTF | one per comment per user mention wins | regression
N-NTF-06-never-the-actor | NTF | never the actor | regression
N-NTF-07-refused-request-creates-none | NTF | refused request creates none | regression
N-NTF-08-list-own-only-admin-included | NTF | list own only admin included | regression
N-NTF-08-unread-filter-and-invalid-value | NTF | unread filter and invalid value | regression
N-NTF-08-list-paginates | NTF | list paginates | regression
N-NTF-09-mark-read-idempotent | NTF | mark read idempotent | regression
N-NTF-10-others-or-unknown-notification-404 | NTF | others or unknown notification 404 | regression
N-NTF-11-unread-count-follows | NTF | unread count follows | regression
N-NTF-12-comment-patch-transition-delete-restore-none | NTF | comment patch transition delete restore none | regression
N-AUD-01-create-entry-shape-and-changes | AUD | create entry shape and changes | regression
N-AUD-01-create-entry-for-every-kind | AUD | create entry for every kind | regression
N-AUD-02-update-only-changed-fields | AUD | update only changed fields | regression
N-AUD-02-update-entry-for-every-kind | AUD | update entry for every kind | regression
N-AUD-03-transition-status-and-blocked-reason | AUD | transition status and blocked reason | regression
N-AUD-04-delete-and-restore-entries | AUD | delete and restore entries | regression
N-AUD-05-attach-detach-entries | AUD | attach detach entries | regression
N-AUD-05-repeat-attach-records-nothing | AUD | repeat attach records nothing | regression
N-AUD-05-mark-read-recorded-once | AUD | mark read recorded once | regression
N-AUD-06-no-password-or-hash-anywhere | AUD | no password or hash anywhere | regression
N-AUD-07-refused-writes-record-nothing | AUD | refused writes record nothing | regression
N-AUD-08-member-403-before-query | AUD | member 403 before query | regression
N-AUD-08-admin-list-paginates-in-order | AUD | admin list paginates in order | regression
N-AUD-09-filter-entity-type-and-id | AUD | filter entity type and id | regression
N-AUD-09-filter-actor-and-combined | AUD | filter actor and combined | regression
N-AUD-09-filter-date-range-inclusive | AUD | filter date range inclusive | regression
N-AUD-10-bad-entity-type-and-dates-422 | AUD | bad entity type and dates 422 | regression
N-SRC-01-matches-all-five-fields-with-shape | SRC | matches all five fields with shape | regression
N-SRC-02-case-insensitive-substring | SRC | case insensitive substring | regression
N-SRC-02-percent-and-underscore-literal | SRC | percent and underscore literal | regression
N-SRC-02-no-match-empty-page | SRC | no match empty page | regression
N-SRC-03-member-sees-others-records | SRC | member sees others records | regression
N-SRC-03-deleted-records-left-out-and-back-on-restore | SRC | deleted records left out and back on restore | regression
N-SRC-03-children-of-deleted-task-or-project-left-out | SRC | children of deleted task or project left out | regression
N-SRC-04-type-filter | SRC | type filter | regression
N-SRC-04-bad-type-422 | SRC | bad type 422 | regression
N-SRC-05-q-required-blank-too-long | SRC | q required blank too long | regression
N-SRC-06-one-list-across-kinds-paginated-in-order | SRC | one list across kinds paginated in order | regression
N-ORG-01-create-201-shape | ORG | create 201 shape | new
N-ORG-01-creator-is-owner-and-can-log-in | ORG | creator is owner and can log in | new
N-ORG-01-new-org-is-empty | ORG | new org is empty | new
N-ORG-02-name-and-slug-validation | ORG | name and slug validation | new
N-ORG-02-slug-format-422 | ORG | slug format 422 | new
N-ORG-02-slug-taken-409 | ORG | slug taken 409 | new
N-ORG-03-get-my-org-follows-token | ORG | get my org follows token | new
N-ORG-03-members-list-live-and-paginated | ORG | members list live and paginated | new
N-ORG-04-add-existing-account-201-and-login | ORG | add existing account 201 and login | new
N-ORG-04-email-any-case-default-role-member | ORG | email any case default role member | new
N-ORG-05-unknown-email-422 | ORG | unknown email 422 | new
N-ORG-05-already-member-or-removed-409 | ORG | already member or removed 409 | new
N-ORG-05-bad-role-422 | ORG | bad role 422 | new
N-ORG-06-role-change-200-applies-to-held-token | ORG | role change 200 applies to held token | new
N-ORG-07-removed-member-token-and-login-401 | ORG | removed member token and login 401 | new
N-ORG-07-records-stay-and-other-orgs-unaffected | ORG | records stay and other orgs unaffected | new
N-ORG-07-users-restore-brings-member-back | ORG | users restore brings member back | new
N-ORG-08-unknown-member-404 | ORG | unknown member 404 | new
N-ORG-09-member-writes-403 | ORG | member writes 403 | new
N-ORG-10-remove-self-409 | ORG | remove self 409 | new
N-ORG-10-last-owner-409 | ORG | last owner 409 | new
N-ORG-01-org-create-audited-in-new-org | ORG | org create audited in new org | new
N-ORG-04-member-writes-audited-as-user | ORG | member writes audited as user | new
N-AUTH-01-login-by-slug-returns-organization-and-org-role | AUTH | login by slug returns organization and org role | tenancy
N-AUTH-04-organization-not-a-string-422 | AUTH | organization not a string 422 | tenancy
N-AUTH-02-unknown-slug-or-non-member-401-same-message | AUTH | unknown slug or non member 401 same message | tenancy
N-SEED-01-omitted-slug-is-default-org | SEED | omitted slug is default org | tenancy
N-ROL-01-owner-has-admin-rights-on-every-admin-route | ROL | owner has admin rights on every admin route | tenancy
N-ROL-01-owner-may-grant-change-and-remove-owner | ROL | owner may grant change and remove owner | tenancy
N-ROL-02-admin-granting-owner-403 | ROL | admin granting owner 403 | tenancy
N-ROL-02-admin-acting-on-owner-403 | ROL | admin acting on owner 403 | tenancy
N-ROL-02-admin-patching-shared-account-name-or-password-403 | ROL | admin patching shared account name or password 403 | tenancy
N-ROL-02-admin-changes-role-of-shared-account-200 | ROL | admin changes role of shared account 200 | tenancy
N-ROL-02-admin-patching-account-with-removed-membership-403 | ROL | admin patching account with removed membership 403 | tenancy
N-ROL-03-admin-elsewhere-is-member-here | ROL | admin elsewhere is member here | tenancy
N-TEN-01-user-routes-404 | TEN | user routes 404 | tenancy
N-TEN-01-member-routes-404 | TEN | member routes 404 | tenancy
N-TEN-01-project-routes-404 | TEN | project routes 404 | tenancy
N-TEN-01-deleted-project-restore-404 | TEN | deleted project restore 404 | tenancy
N-TEN-01-task-create-and-list-under-foreign-project-404 | TEN | task create and list under foreign project 404 | tenancy
N-TEN-01-task-routes-404 | TEN | task routes 404 | tenancy
N-TEN-01-task-transition-404 | TEN | task transition 404 | tenancy
N-TEN-01-comment-routes-404 | TEN | comment routes 404 | tenancy
N-TEN-01-comments-under-foreign-task-404 | TEN | comments under foreign task 404 | tenancy
N-TEN-01-label-routes-404 | TEN | label routes 404 | tenancy
N-TEN-01-attach-foreign-label-or-task-404 | TEN | attach foreign label or task 404 | tenancy
N-TEN-01-notification-read-404 | TEN | notification read 404 | tenancy
N-TEN-01-report-summary-and-workload-404 | TEN | report summary and workload 404 | tenancy
N-TEN-01-same-body-as-unknown-id | TEN | same body as unknown id | tenancy
N-TEN-01-admin-and-owner-get-404-not-403 | TEN | admin and owner get 404 not 403 | tenancy
N-TEN-01-bad-body-on-foreign-id-404 | TEN | bad body on foreign id 404 | tenancy
N-TEN-01-foreign-writes-change-nothing | TEN | foreign writes change nothing | tenancy
N-TEN-02-users-list-isolated | TEN | users list isolated | tenancy
N-TEN-02-projects-list-and-include-deleted-isolated | TEN | projects list and include deleted isolated | tenancy
N-TEN-02-project-owner-filter-foreign-empty | TEN | project owner filter foreign empty | tenancy
N-TEN-02-search-isolated | TEN | search isolated | tenancy
N-TEN-02-audit-isolated | TEN | audit isolated | tenancy
N-TEN-02-audit-filter-by-foreign-id-empty | TEN | audit filter by foreign id empty | tenancy
N-TEN-02-notifications-and-count-isolated | TEN | notifications and count isolated | tenancy
N-TEN-02-overview-counts-own-org | TEN | overview counts own org | tenancy
N-TEN-02-label-names-unique-per-project-not-across-orgs | TEN | label names unique per project not across orgs | tenancy
N-TEN-03-foreign-assignee-422-on-create-and-patch | TEN | foreign assignee 422 on create and patch | tenancy
N-TEN-03-foreign-owner-id-422 | TEN | foreign owner id 422 | tenancy
N-TEN-04-foreign-mention-ignored | TEN | foreign mention ignored | tenancy
N-TEN-05-email-of-other-org-409 | TEN | email of other org 409 | tenancy
N-TEN-06-two-org-user-data-per-token | TEN | two org user data per token | tenancy
N-TEN-06-two-org-user-role-per-token | TEN | two org user role per token | tenancy
N-TEN-06-two-org-user-notifications-per-token | TEN | two org user notifications per token | tenancy
N-TEN-06-one-password-changed-by-self-works-in-both | TEN | one password changed by self works in both | tenancy
N-ORG-06-promoted-member-gains-admin-routes | ORG | promoted member gains admin routes | new
N-ORG-07-users-delete-and-member-remove-are-the-same | ORG | users delete and member remove are the same | new
N-ORG-10-last-owner-via-users-patch-409 | ORG | last owner via users patch 409 | new
N-ORG-10-demote-one-of-two-owners-200 | ORG | demote one of two owners 200 | new
N-ROL-01-owner-may-change-others-projects-tasks-and-comments | ROL | owner may change others projects tasks and comments | tenancy
N-ROL-02-admin-still-manages-admins-and-members | ROL | admin still manages admins and members | tenancy
N-TEN-01-restore-of-foreign-deleted-task-comment-label-404 | TEN | restore of foreign deleted task comment label 404 | tenancy
N-TEN-02-task-filter-by-foreign-assignee-empty | TEN | task filter by foreign assignee empty | tenancy
N-TEN-03-removed-member-as-assignee-or-owner-422 | TEN | removed member as assignee or owner 422 | tenancy
N-TEN-03-refused-foreign-assignee-leaves-no-audit-or-notification | TEN | refused foreign assignee leaves no audit or notification | tenancy
N-TEN-04-removed-member-mention-ignored | TEN | removed member mention ignored | tenancy
N-TEN-06-earlier-token-stays-in-its-org-after-second-login | TEN | earlier token stays in its org after second login | tenancy
