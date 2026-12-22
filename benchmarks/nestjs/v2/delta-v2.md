# Change request: several organizations

We are going to sell Tasklane to more than one company, on one server. `contract.md` is updated; it is binding.

- Add organizations. A signed-in user can create one (name and slug) and becomes its owner.
- Each organization can see itself, list its members, add an existing user by email with a role, change a role and remove a member.
- Users, projects, tasks, comments, labels, notifications and audit entries each belong to one organization.
- Roles are now per organization: owner, admin, member. Today's admin stays admin. Owner is above admin: only an owner can make or touch an owner.
- One person can be in several organizations, with one email and password, and picks one at login by its slug.
- The token is tied to that organization. Everything you see or change is inside it.
- Another organization's data must look like it does not exist: 404, never 403, same answer as an unknown id.
- Reports, search, audit and notifications are per organization. Mentions and assignments only reach its members.
- An admin cannot change the name or password of someone who also belongs to another organization.
- On a fresh database, create one organization with slug `default` holding today's two users.
- A login without an organization means `default`, so existing clients keep working unchanged.
