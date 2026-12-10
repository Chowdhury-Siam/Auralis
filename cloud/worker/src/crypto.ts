const encoder = new TextEncoder();
const rounds = 100_000;
const header = encode(encoder.encode('{"alg":"HS256","typ":"JWT"}'));

export function encode(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function decode(value: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(value.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
}

export function token(): string {
  return encode(crypto.getRandomValues(new Uint8Array(32)));
}

export async function digest(value: string): Promise<string> {
  return encode(new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(value))));
}

async function hmac(secret: string, purpose: string): Promise<CryptoKey> {
  return crypto.subtle.importKey(
    'raw', encoder.encode(`${purpose}:${secret}`), {name: 'HMAC', hash: 'SHA-256'}, false, ['sign', 'verify'],
  );
}

async function derive(password: string, salt: Uint8Array<ArrayBuffer>): Promise<ArrayBuffer> {
  const key = await crypto.subtle.importKey('raw', encoder.encode(password), 'PBKDF2', false, ['deriveBits']);
  return crypto.subtle.deriveBits({name: 'PBKDF2', hash: 'SHA-256', salt, iterations: rounds}, key, 256);
}

export async function passwordHash(password: string): Promise<string> {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  return `${encode(salt)}.${encode(new Uint8Array(await derive(password, salt)))}`;
}

export async function passwordMatches(password: string, hash?: string): Promise<boolean> {
  // Also perform the derivation for unknown usernames.
  const [salt, verifier] = hash?.split('.') ?? ['AAAAAAAAAAAAAAAAAAAAAA', 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'];
  const expected = decode(verifier);
  const actual = new Uint8Array(await derive(password, decode(salt)));
  let difference = expected.length ^ actual.length;
  for (let i = 0; i < actual.length; i++) difference |= actual[i] ^ (expected[i] ?? 0);
  return hash !== undefined && difference === 0;
}

export type Claims = {sub: string; deviceId: string; sid: string; exp: number};

export async function sign(secret: string, claims: Claims): Promise<string> {
  const content = `${header}.${encode(encoder.encode(JSON.stringify(claims)))}`;
  const signature = await crypto.subtle.sign('HMAC', await hmac(secret, 'auralis/access/v1'), encoder.encode(content));
  return `${content}.${encode(new Uint8Array(signature))}`;
}

export async function verify(secret: string, access: string): Promise<Claims | null> {
  if (access.length > 2048) return null;
  try {
    const parts = access.split('.');
    if (parts.length !== 3 || parts[0] !== header) return null;
    const valid = await crypto.subtle.verify(
      'HMAC', await hmac(secret, 'auralis/access/v1'),
      decode(parts[2]), encoder.encode(`${parts[0]}.${parts[1]}`),
    );
    if (!valid) return null;
    const claims = JSON.parse(new TextDecoder().decode(decode(parts[1]))) as Claims;
    return (
      typeof claims.sub === 'string' && typeof claims.deviceId === 'string' &&
      typeof claims.sid === 'string' && Number.isSafeInteger(claims.exp) &&
      claims.exp > Math.floor(Date.now() / 1000)
    ) ? claims : null;
  } catch {
    return null;
  }
}

export async function replacement(secret: string, incoming: string): Promise<string> {
  const next = await crypto.subtle.sign('HMAC', await hmac(secret, 'auralis/refresh/v1'), encoder.encode(incoming));
  return encode(new Uint8Array(next));
}

export async function secretMatches(expected: string, supplied: string): Promise<boolean> {
  const key = await hmac(expected, 'auralis/bootstrap/v1');
  const proof = await crypto.subtle.sign('HMAC', key, encoder.encode(expected));
  return crypto.subtle.verify('HMAC', key, proof, encoder.encode(supplied));
}
