/**
 * Connections to Azure Storage (queues and blobs), plus a tiny JSON logger.
 *
 * Two ways to connect, picked automatically:
 *   - Locally: set AZURE_STORAGE_CONNECTION_STRING (e.g. "UseDevelopmentStorage=true" for Azurite).
 *   - In Azure: set STORAGE_ACCOUNT (the account name). The worker then signs in with its
 *     managed identity, so no keys or connection strings exist anywhere.
 */
import { DefaultAzureCredential } from '@azure/identity';
import { BlobServiceClient } from '@azure/storage-blob';
import { QueueServiceClient } from '@azure/storage-queue';

/** Names of the queues and container. Override with environment variables if needed. */
export const config = {
  queueName: process.env.QUEUE_NAME ?? 'sim-jobs',
  poisonQueueName: process.env.POISON_QUEUE_NAME ?? 'sim-jobs-poison',
  resultsContainer: process.env.RESULTS_CONTAINER ?? 'results',
};

function connect() {
  const connectionString = process.env.AZURE_STORAGE_CONNECTION_STRING;
  if (connectionString) {
    return {
      queueService: QueueServiceClient.fromConnectionString(connectionString),
      blobService: BlobServiceClient.fromConnectionString(connectionString),
    };
  }

  const account = process.env.STORAGE_ACCOUNT;
  if (!account) {
    throw new Error('Set AZURE_STORAGE_CONNECTION_STRING (local) or STORAGE_ACCOUNT (Azure).');
  }
  // AZURE_CLIENT_ID picks which managed identity to use when the job has a user-assigned one.
  const credential = new DefaultAzureCredential({ managedIdentityClientId: process.env.AZURE_CLIENT_ID });
  return {
    queueService: new QueueServiceClient(`https://${account}.queue.core.windows.net`, credential),
    blobService: new BlobServiceClient(`https://${account}.blob.core.windows.net`, credential),
  };
}

const { queueService, blobService } = connect();

/** The job queue: where simulation requests wait. */
export const queue = queueService.getQueueClient(config.queueName);
/** Where messages go when they can't or shouldn't be retried. */
export const poisonQueue = queueService.getQueueClient(config.poisonQueueName);
/** Where results are stored. */
export const results = blobService.getContainerClient(config.resultsContainer);

/** Creates the queues and container if missing. Handy against Azurite; in Azure they are created in the Portal. */
export async function ensureStorage() {
  await queue.createIfNotExists();
  await poisonQueue.createIfNotExists();
  await results.createIfNotExists();
}

/**
 * Logs one JSON object per line. In Azure, Container Apps sends stdout to Log Analytics,
 * where each field can be queried with KQL (e.g. every "failed" event in the last hour).
 */
export function log(event: string, details: Record<string, unknown> = {}) {
  console.log(JSON.stringify({ time: new Date().toISOString(), event, ...details }));
}

/**
 * Turns an error into loggable fields. Azure SDK errors carry the HTTP status and Azure's own
 * error code (e.g. 403 + AuthenticationFailed), which say far more than the message alone.
 */
export function describeError(error: unknown): Record<string, unknown> {
  const e = error as { message?: string; statusCode?: number; code?: string; details?: { errorCode?: string; message?: string } };
  return {
    error: e?.message ?? String(error),
    ...(e?.statusCode ? { status: e.statusCode } : {}),
    ...(e?.code ? { code: e.code } : {}),
    ...(e?.details?.errorCode ? { azureCode: e.details.errorCode } : {}),
    ...(e?.details?.message ? { azureMessage: String(e.details.message).split('\n')[0] } : {}),
  };
}
