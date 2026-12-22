# Behaviour catalog, v1.1

`id | group | what is checked`. New in v1.1; every rule of sections 3 to 11 still applies.

N-LBL-01-create-201-shape | LBL | create 201 shape
N-LBL-01-list-is-per-project-in-page-order | LBL | list is per project in page order
N-LBL-02-name-required-blank-too-long-boundaries | LBL | name required blank too long boundaries
N-LBL-02-name-type-and-unknown-field | LBL | name type and unknown field
N-LBL-03-duplicate-name-any-case-409-on-create | LBL | duplicate name any case 409 on create
N-LBL-03-duplicate-name-409-on-patch | LBL | duplicate name 409 on patch
N-LBL-03-deleted-label-name-stays-taken | LBL | deleted label name stays taken
N-LBL-03-same-name-in-another-project-and-own-case-change-ok | LBL | same name in another project and own case change ok
N-LBL-04-owner-and-admin-may-write | LBL | owner and admin may write
N-LBL-04-other-member-writes-403 | LBL | other member writes 403
N-LBL-04-unknown-project-or-label-404-before-403 | LBL | unknown project or label 404 before 403
N-LBL-05-delete-204-then-404-and-unlisted | LBL | delete 204 then 404 and unlisted
N-LBL-05-deleted-label-leaves-task-labels-restore-brings-back | LBL | deleted label leaves task labels restore brings back
N-LBL-05-restore-live-label-409 | LBL | restore live label 409
N-LBL-06-attach-204-and-listed | LBL | attach 204 and listed
N-LBL-06-attach-twice-is-204-once-listed | LBL | attach twice is 204 once listed
N-LBL-07-unknown-or-deleted-label-or-task-404 | LBL | unknown or deleted label or task 404
N-LBL-07-label-of-another-project-404 | LBL | label of another project 404
N-LBL-08-detach-204-and-gone | LBL | detach 204 and gone
N-LBL-08-detach-not-attached-404 | LBL | detach not attached 404
N-LBL-09-creator-and-project-owner-may-attach-others-and-assignee-403 | LBL | creator and project owner may attach others and assignee 403
N-LBL-10-filter-by-label | LBL | filter by label
N-LBL-10-filter-by-label-combines-with-status-and-assignee | LBL | filter by label combines with status and assignee
N-LBL-11-deleted-project-hides-label-routes | LBL | deleted project hides label routes
N-LBL-11-deleted-task-hides-its-label-routes | LBL | deleted task hides its label routes
N-NTF-01-assignment-on-create | NTF | assignment on create
N-NTF-02-assign-and-reassign-on-patch | NTF | assign and reassign on patch
N-NTF-02-unchanged-or-null-assignee-none | NTF | unchanged or null assignee none
N-NTF-03-comment-notifies-creator-and-assignee | NTF | comment notifies creator and assignee
N-NTF-03-project-owner-not-notified | NTF | project owner not notified
N-NTF-04-mention-any-case-and-trailing-punctuation | NTF | mention any case and trailing punctuation
N-NTF-04-mention-of-unknown-or-deleted-email-ignored | NTF | mention of unknown or deleted email ignored
N-NTF-05-one-per-comment-per-user-mention-wins | NTF | one per comment per user mention wins
N-NTF-06-never-the-actor | NTF | never the actor
N-NTF-07-refused-request-creates-none | NTF | refused request creates none
N-NTF-08-list-own-only-admin-included | NTF | list own only admin included
N-NTF-08-unread-filter-and-invalid-value | NTF | unread filter and invalid value
N-NTF-08-list-paginates | NTF | list paginates
N-NTF-09-mark-read-idempotent | NTF | mark read idempotent
N-NTF-10-others-or-unknown-notification-404 | NTF | others or unknown notification 404
N-NTF-11-unread-count-follows | NTF | unread count follows
N-NTF-12-comment-patch-transition-delete-restore-none | NTF | comment patch transition delete restore none
N-AUD-01-create-entry-shape-and-changes | AUD | create entry shape and changes
N-AUD-01-create-entry-for-every-kind | AUD | create entry for every kind
N-AUD-02-update-only-changed-fields | AUD | update only changed fields
N-AUD-02-update-entry-for-every-kind | AUD | update entry for every kind
N-AUD-03-transition-status-and-blocked-reason | AUD | transition status and blocked reason
N-AUD-04-delete-and-restore-entries | AUD | delete and restore entries
N-AUD-05-attach-detach-entries | AUD | attach detach entries
N-AUD-05-repeat-attach-records-nothing | AUD | repeat attach records nothing
N-AUD-05-mark-read-recorded-once | AUD | mark read recorded once
N-AUD-06-no-password-or-hash-anywhere | AUD | no password or hash anywhere
N-AUD-07-refused-writes-record-nothing | AUD | refused writes record nothing
N-AUD-08-member-403-before-query | AUD | member 403 before query
N-AUD-08-admin-list-paginates-in-order | AUD | admin list paginates in order
N-AUD-09-filter-entity-type-and-id | AUD | filter entity type and id
N-AUD-09-filter-actor-and-combined | AUD | filter actor and combined
N-AUD-09-filter-date-range-inclusive | AUD | filter date range inclusive
N-AUD-10-bad-entity-type-and-dates-422 | AUD | bad entity type and dates 422
N-SRC-01-matches-all-five-fields-with-shape | SRC | matches all five fields with shape
N-SRC-02-case-insensitive-substring | SRC | case insensitive substring
N-SRC-02-percent-and-underscore-literal | SRC | percent and underscore literal
N-SRC-02-no-match-empty-page | SRC | no match empty page
N-SRC-03-member-sees-others-records | SRC | member sees others records
N-SRC-03-deleted-records-left-out-and-back-on-restore | SRC | deleted records left out and back on restore
N-SRC-03-children-of-deleted-task-or-project-left-out | SRC | children of deleted task or project left out
N-SRC-04-type-filter | SRC | type filter
N-SRC-04-bad-type-422 | SRC | bad type 422
N-SRC-05-q-required-blank-too-long | SRC | q required blank too long
N-SRC-06-one-list-across-kinds-paginated-in-order | SRC | one list across kinds paginated in order
