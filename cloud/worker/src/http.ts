export class ApiError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

export function json(data: object, status = 200): Response {
  return Response.json(data, {status, headers: {'Cache-Control': 'no-store'}});
}

export function object(value: unknown): Record<string, unknown> {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new ApiError(400, 'INVALID_BODY');
  }
  return value as Record<string, unknown>;
}

export async function body(request: Request): Promise<Record<string, unknown>> {
  if (request.headers.get('Content-Type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    throw new ApiError(415, 'JSON_REQUIRED');
  }
  const reader = request.body?.getReader();
  if (!reader) throw new ApiError(400, 'INVALID_BODY');
  const decoder = new TextDecoder('utf-8', {fatal: true});
  let text = '';
  let size = 0;
  try {
    for (;;) {
      const {done, value} = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > 64 * 1024) {
        await reader.cancel();
        throw new ApiError(413, 'BODY_TOO_LARGE');
      }
      text += decoder.decode(value, {stream: true});
    }
    return object(JSON.parse(text + decoder.decode()));
  } catch (error) {
    if (error instanceof ApiError) throw error;
    throw new ApiError(400, 'INVALID_BODY');
  } finally {
    reader.releaseLock();
  }
}

export function integer(value: unknown, min: number, max: number): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < min || value > max) {
    throw new ApiError(400, 'INVALID_NUMBER');
  }
  return value;
}

export function matching(value: unknown, regex: RegExp, code: string): string {
  if (typeof value !== 'string' || !regex.test(value)) throw new ApiError(400, code);
  return value;
}

export const opaqueId = /^[A-Za-z0-9_-]{16,80}$/;
