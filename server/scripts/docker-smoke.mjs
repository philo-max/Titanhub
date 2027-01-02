import assert from 'node:assert/strict';

// This script is intended only for the disposable Docker CI project, never a
// real deployment. The workflow creates and deletes its own database volume.
if (process.env.TITANHUB_DOCKER_SMOKE !== '1') {
  throw new Error('Run this only against a fresh disposable CI deployment.');
}
const host = `http://127.0.0.1:${process.env.TITANHUB_HOST_PORT || '13001'}`;
const credentials = { username: 'docker_smoke_user', password: 'ci-only-smoke-user-password' };
async function request(path, body, token) {
  const response = await fetch(`${host}${path}`, {
    signal: AbortSignal.timeout(15000),
    method: body === undefined ? 'GET' : 'POST',
    headers: {
      ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  });
  const result = await response.json();
  assert.equal(response.ok, true, `${path} failed (HTTP ${response.status}): ${JSON.stringify(result.error || {})}`);
  return result;
}

assert.equal((await request('/api/health')).status, 'ok');
if (!process.argv.includes('--existing')) {
  const signup = await request('/api/auth/register', credentials);
  assert.equal(signup.success, true);
  assert.equal(signup.user.role, 'user');
}
const login = await request('/api/auth/login', credentials);
assert.equal(login.success, true);
assert.ok(typeof login.token === 'string');
const item = { mediaId: 'docker-smoke-media', pluginId: 'bangumi', mediaType: 'anime' };
if (!process.argv.includes('--existing')) {
  const added = await request('/api/sync/favorites', { favorites: [item] }, login.token);
  assert.equal(added.success, true);
  const updated = await request('/api/sync/tracking', {
    tracking: [{ ...item, progress: 0.5, chapterId: 'test-1', chapterNo: 1 }],
  }, login.token);
  assert.equal(updated.success, true);
}
const favorites = await request('/api/sync/favorites', undefined, login.token);
assert.ok(favorites.favorites.some(row => row.mediaId === item.mediaId), 'favorite did not persist');
const tracking = await request('/api/sync/tracking', undefined, login.token);
assert.ok(tracking.tracking.some(row => row.mediaId === item.mediaId && row.progress === 0.5), 'progress did not persist');
const plugins = await request('/api/plugins');
assert.ok(plugins.plugins.some(plugin => plugin.id === 'bangumi'), 'database-backed plugin seed missing');
console.log('Fresh Docker API, PostgreSQL migrations, plugin seed and authenticated sync writes and persisted reads passed.');
