import assert from 'node:assert/strict';
import { afterEach, test } from 'node:test';
import type pg from 'pg';
import { pool } from '../db/pool.js';
import { KeysService } from './keys.service.js';

const originalConnect = pool.connect;
const auth = { userId: '11111111-1111-4111-8111-111111111111', sessionId: '22222222-2222-4222-8222-222222222222',
  deviceId: 'owned-test-installation', tokenFamilyId: '33333333-3333-4333-8333-333333333333', accessExpiresAt: Date.now() + 300_000 };
const bundle = { auth, registrationId: 1, identityPublicKey: 'fixture-identity-public',
  signedPrekey: { keyId: 3, publicKey: 'fixture-signed-public', signature: 'fixture-signature' },
  oneTimePrekeys: Array.from({ length: 40 }, (_, keyId) => ({ keyId, publicKey: `fixture-public-${keyId}` })) };

function record({ failBulk = false, authority = true, previous = 3, conflict = false } = {}) {
  const calls: { sql: string; values: unknown[] }[] = [];
  let released = false;
  const client = {
    async query(sql: string, values: unknown[] = []) {
      sql = sql.trim(); calls.push({ sql, values });
      if (sql.includes('for share of d, r')) return { rows: authority ? [{ signed_prekey_id: previous }] : [] };
      if (sql.includes('unnest')) {
        if (failBulk) throw new Error('fixture bulk failure');
        return { rowCount: (values[1] as number[]).length - Number(conflict) };
      }
      return { rowCount: 1, rows: [] };
    },
    release() { released = true; }
  } as unknown as pg.PoolClient;
  pool.connect = (async () => client) as typeof pool.connect;
  return { calls, get released() { return released; } };
}
afterEach(() => { pool.connect = originalConnect; });

test('40 public prekeys are batched and claimed markers are never reset', async () => {
  const probe = record();
  assert.deepEqual(await new KeysService().uploadBundle(bundle), { uploaded: true, prekeyCount: 40 });
  assert.equal(probe.calls.length, 7);
  assert.match(probe.calls[2].sql, /pg_advisory_xact_lock/);
  assert.deepEqual(probe.calls[3].values, [auth.sessionId, auth.userId, auth.deviceId, auth.tokenFamilyId]);
  assert.match(probe.calls[4].sql, /existing.identity_public_key = excluded.identity_public_key/);
  assert.match(probe.calls[5].sql, /unnest\(\$2::integer\[\], \$3::text\[\]\)/);
  assert.doesNotMatch(probe.calls[5].sql, /claimed_at|delete/i);
  assert.equal(probe.calls.at(-1)?.sql, 'commit');
  assert.equal(probe.released, true);
});

test('identical duplicate IDs are deduped and conflicting IDs fail without writing', async () => {
  const probe = record();
  const key = bundle.oneTimePrekeys[0];
  assert.equal((await new KeysService().uploadBundle({ ...bundle, oneTimePrekeys: [key, key] })).prekeyCount, 2);
  assert.deepEqual(probe.calls[5].values, [auth.sessionId, [key.keyId], [key.publicKey]]);
  await assert.rejects(new KeysService().uploadBundle({ ...bundle,
    oneTimePrekeys: [key, { ...key, publicKey: 'conflicting-public-key' }] }), { code: 'SIGNAL_KEY_CONFLICT' });
  assert.equal(probe.calls.length, 7);
});

test('rotation tombstones superseded unclaimed IDs, but an empty retry does not prune', async () => {
  const probe = record({ previous: 2 });
  await new KeysService().uploadBundle(bundle);
  assert.match(probe.calls[5].sql, /^update signal_one_time_prekeys set claimed_at/);
  assert.match(probe.calls[5].sql, /claimed_at is null/);
  const retry = record();
  await new KeysService().uploadBundle({ ...bundle, oneTimePrekeys: [] });
  assert.equal(retry.calls.length, 6);
  assert.ok(!retry.calls.some(call => /signal_one_time_prekeys/i.test(call.sql)));
});

test('a fenced account or conflicting batch rolls back without commit', async () => {
  for (const [config, expected] of [[{ authority: false }, 'ACCESS_TOKEN_EXPIRED'], [{ conflict: true }, 'SIGNAL_KEY_CONFLICT']] as const) {
    const probe = record(config);
    await assert.rejects(new KeysService().uploadBundle(bundle), { code: expected });
    assert.equal(probe.calls.at(-1)?.sql, 'rollback');
    assert.equal(probe.released, true);
  }
  const probe = record({ failBulk: true });
  await assert.rejects(new KeysService().uploadBundle(bundle), /fixture bulk failure/);
  assert.equal(probe.calls.at(-1)?.sql, 'rollback');
});
