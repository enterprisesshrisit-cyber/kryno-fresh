import { pool, withTransaction } from '../db/pool.js';
import { AppError } from '../utils/errors.js';
import type { AuthContext } from '../plugins/auth.js';
import { lockPushInstallation } from './push-ownership.service.js';

type UploadPrekey = {
  keyId: number;
  publicKey: string;
};

type UploadBundleInput = {
  auth: AuthContext;
  registrationId: number;
  identityPublicKey: string;
  signedPrekey: {
    keyId: number;
    publicKey: string;
    signature: string;
  };
  oneTimePrekeys: UploadPrekey[];
};

type FetchBundleTarget = {
  lookup: string;
  deviceSessionId?: string;
};

export class KeysService {
  async fetchActiveRecipientDevice(target: FetchBundleTarget) {
    const result = await pool.query<{ device_session_id: string }>(
      `
        select skb.device_session_id
        from signal_key_bundles skb
        inner join device_sessions ds on ds.id = skb.device_session_id
        inner join users u on u.id = skb.user_id
        where (u.id::text = $1 or lower(u.username) = lower($1))
          and ds.trusted = true
        order by ds.last_seen_at desc, skb.updated_at desc
        limit 1
      `,
      [target.lookup]
    );

    return { deviceSessionId: result.rows[0]?.device_session_id ?? null };
  }

  async uploadBundle(input: UploadBundleInput) {
    const { auth } = input;
    const conflict = () => new AppError(409, 'Conflicting private messaging key publication.', 'SIGNAL_KEY_CONFLICT');
    const expired = () => new AppError(401, 'Access token expired. Please refresh your session.', 'ACCESS_TOKEN_EXPIRED');
    const { accessExpiresAt } = auth;
    if (!auth.tokenFamilyId || !accessExpiresAt || accessExpiresAt <= Date.now()) throw expired();
    const prekeys = new Map<number, string>();
    for (const { keyId, publicKey } of input.oneTimePrekeys) {
      const previous = prekeys.get(keyId);
      if (previous !== undefined && previous !== publicKey) throw conflict();
      prekeys.set(keyId, publicKey);
    }
    return withTransaction(async (client) => {
      await client.query("set local lock_timeout = '2s'; set local statement_timeout = '5s'");
      await lockPushInstallation(client, auth.deviceId);
      // Lock the active family as well: password reset can revoke it independently of the installation lock.
      const authority = await client.query<{ signed_prekey_id: number | null }>(`
        select (select signed_prekey_id from signal_key_bundles where device_session_id = d.id) as signed_prekey_id
        from device_sessions d
        join refresh_tokens r on r.device_session_id = d.id and r.user_id = d.user_id
        where d.id = $1 and d.user_id = $2 and d.device_id = $3 and d.trusted
          and r.token_family_id = $4 and r.revoked_at is null and r.expires_at > clock_timestamp()
          and not exists (select 1 from push_installation_owners o where o.device_id = d.device_id
            and (o.retired_at is not null or o.device_session_id <> d.id or o.token_family_id <> r.token_family_id))
        limit 1 for share of d, r
      `, [auth.sessionId, auth.userId, auth.deviceId, auth.tokenFamilyId]);
      if (!authority.rows[0] || accessExpiresAt <= Date.now()) throw expired();

      const bundle = await client.query(
        `
          insert into signal_key_bundles as existing (
            user_id,
            device_session_id,
            registration_id,
            identity_public_key,
            signed_prekey_id,
            signed_prekey_public_key,
            signed_prekey_signature,
            updated_at
          )
          values ($1, $2, $3, $4, $5, $6, $7, now())
          on conflict (device_session_id)
          do update set
            signed_prekey_id = excluded.signed_prekey_id,
            signed_prekey_public_key = excluded.signed_prekey_public_key,
            signed_prekey_signature = excluded.signed_prekey_signature,
            updated_at = now()
          where existing.user_id = excluded.user_id and existing.registration_id = excluded.registration_id
            and existing.identity_public_key = excluded.identity_public_key
            and (existing.signed_prekey_id < excluded.signed_prekey_id
              or (existing.signed_prekey_id = excluded.signed_prekey_id
                and existing.signed_prekey_public_key = excluded.signed_prekey_public_key
                and existing.signed_prekey_signature = excluded.signed_prekey_signature))
          returning device_session_id
        `,
        [
          auth.userId,
          auth.sessionId,
          input.registrationId,
          input.identityPublicKey,
          input.signedPrekey.keyId,
          input.signedPrekey.publicKey,
          input.signedPrekey.signature
        ]
      );
      if (bundle.rowCount !== 1) throw conflict();

      const previous = authority.rows[0].signed_prekey_id;
      if (previous !== null && input.signedPrekey.keyId > previous) {
        // Superseded unclaimed IDs are tombstoned, not deleted or made reusable.
        await client.query(`update signal_one_time_prekeys set claimed_at = clock_timestamp()
          where device_session_id = $1 and claimed_at is null and not (key_id = any($2::integer[]))`,
        [auth.sessionId, [...prekeys.keys()]]);
      }
      if (prekeys.size) {
        const accepted = await client.query(
          `
            insert into signal_one_time_prekeys as existing (
              device_session_id,
              key_id,
              public_key
            )
            select $1::uuid, key_id, public_key
            from unnest($2::integer[], $3::text[]) as incoming(key_id, public_key)
            on conflict (device_session_id, key_id)
            do update set public_key = existing.public_key
            where existing.public_key = excluded.public_key
            returning key_id
          `,
          [auth.sessionId, [...prekeys.keys()], [...prekeys.values()]]
        );
        if (accepted.rowCount !== prekeys.size) throw conflict();
      }

      return {
        uploaded: true,
        prekeyCount: input.oneTimePrekeys.length
      };
    });
  }

  async fetchRecipientBundles(target: FetchBundleTarget) {
    return withTransaction(async (client) => {
      const recipientResult = await client.query<{
        id: string;
      }>(
        `
          select id
          from users
          where id::text = $1 or lower(username) = lower($1)
          limit 1
        `,
        [target.lookup]
      );

      const recipient = recipientResult.rows[0];

      if (!recipient) {
        throw new AppError(404, 'Recipient not found.', 'RECIPIENT_NOT_FOUND');
      }

      const bundleRows = await client.query<{
        device_session_id: string;
        registration_id: number;
        identity_public_key: string;
        signed_prekey_id: number;
        signed_prekey_public_key: string;
        signed_prekey_signature: string;
      }>(
        `
          select
            skb.device_session_id,
            skb.registration_id,
            skb.identity_public_key,
            skb.signed_prekey_id,
            skb.signed_prekey_public_key,
            skb.signed_prekey_signature
          from signal_key_bundles skb
          inner join device_sessions ds on ds.id = skb.device_session_id
          where skb.user_id = $1
            and ds.trusted = true
            and ($2::uuid is null or ds.id = $2)
          order by ds.last_seen_at desc, skb.updated_at desc
          limit 1
          for share of skb
        `,
        [recipient.id, target.deviceSessionId ?? null]
      );

      const bundles = [];

      for (const row of bundleRows.rows) {
        const prekeyResult = await client.query<{
          id: string;
          key_id: number;
          public_key: string;
        }>(
          `
            select id, key_id, public_key
            from signal_one_time_prekeys
            where device_session_id = $1
              and claimed_at is null
            order by created_at asc
            limit 1
            for update skip locked
          `,
          [row.device_session_id]
        );

        const prekey = prekeyResult.rows[0];

        if (prekey) {
          await client.query('update signal_one_time_prekeys set claimed_at = now() where id = $1', [prekey.id]);
        }

        bundles.push({
          deviceSessionId: row.device_session_id,
          registrationId: row.registration_id,
          identityPublicKey: row.identity_public_key,
          signedPrekey: {
            keyId: row.signed_prekey_id,
            publicKey: row.signed_prekey_public_key,
            signature: row.signed_prekey_signature
          },
          oneTimePrekey: prekey
            ? {
                keyId: prekey.key_id,
                publicKey: prekey.public_key
              }
            : null
        });
      }

      return {
        userId: recipient.id,
        bundles
      };
    });
  }
}

export const keysService = new KeysService();
