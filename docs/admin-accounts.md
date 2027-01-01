# Admin Accounts & Plugin Administration

Since v1.1.8, plugin **write** operations in cloud deployments — install,
overwrite, enable/disable and delete via `POST/PATCH/DELETE /api/plugins*`
and `POST /api/market/install` — require an **admin** account. Before that,
any registered user could mutate the global plugin set for everyone.
Plugin reads are unchanged.

## Who is an admin

An account is an admin when either:

- its `users.role` column is `'admin'` (added by migration
  `0003_add_user_role`; every pre-existing account defaults to `'user'`), or
- its **username** appears in the operator allowlist environment variable.

### The allowlist

Titanhub accounts are username-based (there is no email field), so the
allowlist contains usernames. Two variable names are accepted with identical
semantics:

```bash
# Comma-separated, case-insensitive, whitespace-tolerant
TITANHUB_ADMIN_USERNAMES=boss,operator
# Alias with the same meaning (usernames, despite the name):
TITANHUB_ADMIN_EMAILS=boss,operator
```

Effects:

- **Registering** with a listed username creates the account directly with
  `role = 'admin'`.
- **Logging in** with a listed username promotes the stored role to
  `'admin'` (best-effort persistence; the plugin gate also honours the
  allowlist directly, so a listed account works even before its next login).
- Removing a username from the allowlist does **not** demote an account whose
  role was already persisted as `'admin'` — demote it in the database
  (`UPDATE users SET role='user' WHERE username='…'`) if needed.

## Desktop mode is unaffected

When the server runs as the desktop app's local backend
(`TITANHUB_DESKTOP=1`), requests carry the local launch capability token and
the deployment is single-user by construction, so the admin gate passes and
the desktop app keeps managing its own plugins exactly as before.
