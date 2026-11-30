import { FastifyReply, FastifyRequest } from 'fastify';
import { z } from 'zod';
import { keysService } from '../services/keys.service.js';

export const uploadBundleSchema = z.object({
  publicationVersion: z.literal(1).optional(),
  registrationId: z.number().int().positive(),
  identityPublicKey: z.string().min(16),
  signedPrekey: z.object({
    keyId: z.number().int().nonnegative(),
    publicKey: z.string().min(16),
    signature: z.string().min(16)
  }).strict(),
  oneTimePrekeys: z
    .array(
      z.object({
        keyId: z.number().int().nonnegative(),
        publicKey: z.string().min(16)
      }).strict()
    )
    .max(500)
}).strict();

const fetchBundleParamsSchema = z.object({
  lookup: z.string().min(3).max(128)
});

export async function uploadBundleController(request: FastifyRequest, reply: FastifyReply) {
  const body = uploadBundleSchema.parse(request.body);
  const result = await keysService.uploadBundle({
    auth: request.auth,
    registrationId: body.registrationId,
    identityPublicKey: body.identityPublicKey,
    signedPrekey: body.signedPrekey,
    oneTimePrekeys: body.oneTimePrekeys
  });

  return reply.code(200).send(body.publicationVersion === 1 ? { ...result, publicationVersion: 1 } : result);
}

export async function fetchRecipientBundlesController(request: FastifyRequest, reply: FastifyReply) {
  const params = fetchBundleParamsSchema.parse(request.params);
  const query = z.object({ deviceSessionId: z.uuid().optional() }).parse(request.query);
  const result = await keysService.fetchRecipientBundles({
    lookup: params.lookup,
    deviceSessionId: query.deviceSessionId
  });

  return reply.code(200).send(result);
}

export async function fetchActiveRecipientDeviceController(request: FastifyRequest, reply: FastifyReply) {
  const params = fetchBundleParamsSchema.parse(request.params);
  return reply.code(200).send(await keysService.fetchActiveRecipientDevice({ lookup: params.lookup }));
}
