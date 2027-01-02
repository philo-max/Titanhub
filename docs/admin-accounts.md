# Admin Accounts & Plugin Administration

Since v1.1.8, plugin write operations in cloud deployments require a stored
administrator role. Reads remain available as before. Public registration
always creates a normal user; logging in never promotes an account.

## Safely provision an admin

With the API not yet publicly exposed, create your own account with a strong
unique password. Verify its ID from the authenticated login response against
the database. From a trusted operator-only PostgreSQL session, choose the
verified user UUID and run a transaction like the following (replace the
placeholder manually):

```sql
BEGIN;
SELECT id, username, role FROM users WHERE id = '<verified-user-uuid>';
UPDATE users SET role = 'admin' WHERE id = '<verified-user-uuid>';
SELECT id, username, role FROM users WHERE id = '<verified-user-uuid>';
COMMIT;
```

Do not provision an account based merely on a publicly registered username.
The previous draft's username/email allowlist has been removed; its values
were not verified identities. If you experimented with that draft, audit
all existing admin roles before exposing the API. To revoke a verified
admin, set its role to 'user' in the same operator session. The plugin gate
checks the stored role on every write, so existing tokens do not bypass
revocation. Back up the database before operational changes.

## Desktop

The desktop local capability token is checked before the admin gate and is
allowed to manage its single-user local plugin set. No cloud account is
required.
