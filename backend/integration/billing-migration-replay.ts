// Run only against an operator-created disposable, loopback PostgreSQL fixture:
// KRYNO_BILLING_FIXTURE_URL=postgresql://fixture@127.0.0.1:55487/postgres npx tsx integration/billing-migration-replay.ts
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';

const fixture = process.env.KRYNO_BILLING_FIXTURE_URL;
if (!fixture) throw Error('A dedicated loopback billing fixture is required');
const url = new URL(fixture);
if (url.hostname !== '127.0.0.1' || !url.port || url.port === '5432') throw Error('Refusing a non-fixture database');
const schema = 'billing_fixture_' + randomUUID().replaceAll('-', '');
url.searchParams.set('options', '-c search_path=' + schema);
Object.assign(process.env, {
  APP_ENV: 'test', DATABASE_URL: url.href, DATABASE_SSL: 'false',
  APP_BASE_URL: 'https://fixture.invalid', JWT_ISSUER: 'fixture', JWT_AUDIENCE: 'fixture',
  JWT_ACCESS_SECRET: 'fixture-access-secret-at-least-32-characters',
  JWT_REFRESH_SECRET: 'fixture-refresh-secret-at-least-32-characters'
});
const { pool } = await import('../src/db/pool.js');
const { billingService } = await import('../src/services/billing.service.js');
try {
  const identity = (await pool.query("select inet_server_addr()::text as host, current_setting('port') as port")).rows[0];
  assert.equal(identity.host, '127.0.0.1/32');
  assert.equal(identity.port, url.port);
  await pool.query(`create schema ${schema};
    create table ${schema}.users(id uuid primary key);
    create table ${schema}.billing_webhook_events(id text primary key,provider text,event_type text,app_user_id text,payload jsonb,processed_at timestamptz,processing_error text);
    create table ${schema}.user_subscriptions(user_id uuid primary key,provider text,provider_app_user_id text,entitlement_id text,product_id text check(product_id<>'force-failure'),platform text,status text,current_period_ends_at timestamptz,original_transaction_id text,latest_event_id text,updated_at timestamptz);`);
  const user = randomUUID(); await pool.query('insert into users values ($1)', [user]);
  const purchase = { id: randomUUID(), type: 'INITIAL_PURCHASE', app_user_id: user, event_timestamp_ms: 1000, expiration_at_ms: Date.now() + 3600000 };
  assert.equal((await billingService.processRevenueCatWebhook({ event: purchase })).processed, true);
  const expiration = { ...purchase, id: randomUUID(), type: 'EXPIRATION', event_timestamp_ms: 2000, expiration_at_ms: Date.now() - 1000 };
  await billingService.processRevenueCatWebhook({ event: expiration });
  assert.equal((await billingService.processRevenueCatWebhook({ event: purchase })).reason, 'duplicate_event');
  assert.equal((await pool.query('select status from user_subscriptions')).rows[0].status, 'expired');
  console.log('PASS duplicate purchase cannot revive expired entitlement');
  assert.equal((await billingService.processRevenueCatWebhook({ event: { ...purchase, id: randomUUID(), event_timestamp_ms: 1500 } })).reason, 'stale_event');
  assert.equal((await pool.query('select status from user_subscriptions')).rows[0].status, 'expired');
  console.log('PASS distinct stale event preserves newer entitlement');
  const concurrent = { ...purchase, id: randomUUID(), event_timestamp_ms: 3000 };
  const results = await Promise.all(Array.from({ length: 4 }, () => billingService.processRevenueCatWebhook({ event: concurrent })));
  assert.equal(results.filter(x => x.processed).length, 1);
  assert.equal(results.filter(x => x.reason === 'duplicate_event').length, 3);
  console.log('PASS concurrent duplicate processes once');
  const retry = { ...purchase, id: randomUUID(), event_timestamp_ms: 4000, product_id: 'force-failure' };
  await assert.rejects(billingService.processRevenueCatWebhook({ event: retry }));
  assert.equal((await pool.query('select count(*)::int as n from billing_webhook_events where id=$1', [retry.id])).rows[0].n, 0);
  assert.equal((await billingService.processRevenueCatWebhook({ event: { ...retry, product_id: 'fixture' } })).processed, true);
  console.log('PASS failed processing rolls back receipt and can retry');
  await assert.rejects(billingService.processRevenueCatWebhook({ event: { ...purchase, id: undefined } }));
  await assert.rejects(billingService.processRevenueCatWebhook({ event: { ...purchase, event_timestamp_ms: undefined } }));
  console.log('PASS stable event ID and source time required');
} finally {
  // Only this run's disposable schema is removed, after the loopback guard.
  await pool.query(`drop schema if exists ${schema} cascade`);
  await pool.end();
}
