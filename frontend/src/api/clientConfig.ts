import type { CreateClientConfig } from '../client/client.gen';
import { timedFetch } from '../lib/runs/serverClock';
import { CHANNEL_HEADERS } from './constants';
import { level3Compat } from './level3Compat';

/**
 * Same-origin requests; paths in the spec already carry the /api/v1 prefix. Every response
 * is a server-time sample (timers.md §5.1). A response from a server still at API level 3 gets
 * the level-4 keys' defaults before the generated validator reads it (`level3Compat`).
 */
export const createClientConfig: CreateClientConfig = (config) => ({
  ...config,
  baseUrl: '',
  headers: { ...CHANNEL_HEADERS },
  fetch: level3Compat(timedFetch()),
});
