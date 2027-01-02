import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { Hono } from 'hono';
import bcrypt from 'bcryptjs';
import auth from './auth';

const database = vi.hoisted(() => ({
  row: null as null | { id: string; username: string; password: string; role: string },
  inserts: [] as Record<string, unknown>[],
}));
vi.mock('../db/db', () => ({
  db: {
    select: () => ({
      from: () => ({
        where: () => ({ limit: async () => database.row ? [database.row] : [] }),
      }),
    }),
    insert: () => ({
      values: (values: Record<string, unknown>) => {
        database.inserts.push(values);
        return { returning: async () => [{ id: 'fixture-user', username: values.username, role: values.role }] };
      },
    }),
  },
}));

function request(path: string, body: Record<string, unknown>) {
  return new Hono().route('/auth', auth).request('/auth/' + path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
}

interface AuthResponse {
  success: boolean;
  token: string;
  user: {
    id: string;
    username: string;
    role: string;
    avatarUrl?: string | null;
  };
}

async function readJson<T>(response: Response): Promise<T> {
  return (await response.json()) as T;
}

describe('cloud admin provisioning', () => {
  beforeEach(() => {
    database.row = null;
    database.inserts = [];
    vi.stubEnv('TITANHUB_ADMIN_USERNAMES', 'operator');
    vi.stubEnv('TITANHUB_ADMIN_EMAILS', 'operator');
  });
  afterEach(() => vi.unstubAllEnvs());

  it('public registration cannot become an admin by name or submitted role', async () => {
    const response = await request('register', { username: 'operator', password: 'fixture-test-password', role: 'admin' });
    expect(response.status).toBe(200);
    expect(database.inserts[0]?.role).toBe('user');
    expect((await readJson<AuthResponse>(response)).user.role).toBe('user');
  });

  it('login does not grant an admin role to a matching unprivileged account', async () => {
    database.row = { id: 'fixture-user', username: 'operator', password: await bcrypt.hash('fixture-test-password', 4), role: 'user' };
    const response = await request('login', { username: 'operator', password: 'fixture-test-password' });
    expect(response.status).toBe(200);
    expect((await readJson<AuthResponse>(response)).user.role).toBe('user');
  });
});
