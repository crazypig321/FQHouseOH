/**
 * 纯 ArkTS 上游请求签名器（移植自 ch6vip/novel-sound rust/src/sign/*）：
 * - 100% 纯 ArkTS 数学实现（UTF-8 / Base64 / MD5 / AES-128-CBC / SM3 / Simon-128 / x-ladon / ProtoBuf / x-argus 551）
 * - 不依赖 cryptoFramework.Cipher / Md / TextEncoder 空值行为，彻底杜绝平台差异导致的 undefined 异常
 * - 全程端侧内存运行，不改动 libfqapi_napi.so，不记录任何 Cookie/凭据
 */

import { cryptoFramework } from '@kit.CryptoArchitectureKit';

const MASK64: bigint = 0xFFFFFFFFFFFFFFFFn;
const MASK32_BIG: bigint = 0xFFFFFFFFn;
const SIMON_Z: bigint = 0x3DC94C3A046D678Bn;

const SM3_IV: Uint32Array = new Uint32Array([
  0x7380166f, 0x4914b2b9, 0x172442d7, 0xda8a0600,
  0xa96f30bc, 0x163138aa, 0xe38dee4d, 0xb0fb0e4e,
]);

const ARGUS_SIGN_KEY_HEX: string = 'fc78e0a9657a0c748ce51559903ccf03510e51d3cff232d71343e88a321c5304';
const ARGUS_AES_KEY_HEX: string = 'd31e3718288a1027baab59f146a09a9c';
const ARGUS_AES_IV_HEX: string = 'ea180a0336ed352fcd24e4d50018ae54';

const ARGUS_551_PREFIX: Uint8Array = new Uint8Array([0xf2, 0x81]);
const ARGUS_551_MAGIC8: Uint8Array = new Uint8Array([0xf2, 0xf7, 0xfc, 0xff, 0xf2, 0xf7, 0xfc, 0xff]);
const ARGUS_551_TAIL9: Uint8Array = new Uint8Array([0xea, 0xfb, 0x2c, 0xfe, 0x85, 0x68, 0x51, 0x91, 0x54]);

export const FQ_FANQIE_AID: number = 1967;
export const FQ_FANQIE_LICENSE_ID: number = 1611921764;
export const FQ_FANQIE_UA: string = 'com.dragon.read';

let cachedSignKeyWords: bigint[] | null = null;
let cachedAesRoundKey: Uint8Array | null = null;
let cachedSelfTestOk: boolean | null = null;

// ---------------------------------------------------------------------------
// 纯 ArkTS 字节 / UTF-8 / Base64 / Hex / 随机工具
// ---------------------------------------------------------------------------

export function fqUtf8Bytes(text: string): Uint8Array {
  if (typeof text !== 'string' || text.length === 0) {
    return new Uint8Array(0);
  }
  const out: number[] = [];
  for (let i: number = 0; i < text.length; i++) {
    let cp: number = text.charCodeAt(i);
    if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < text.length) {
      const lo: number = text.charCodeAt(i + 1);
      if (lo >= 0xdc00 && lo <= 0xdfff) {
        cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
        i++;
      }
    }
    if (cp < 0x80) {
      out.push(cp);
    } else if (cp < 0x800) {
      out.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
    } else if (cp < 0x10000) {
      out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
    } else {
      out.push(
        0xf0 | (cp >> 18),
        0x80 | ((cp >> 12) & 0x3f),
        0x80 | ((cp >> 6) & 0x3f),
        0x80 | (cp & 0x3f),
      );
    }
  }
  return new Uint8Array(out);
}

function hexToBytes(hex: string): Uint8Array {
  const len: number = Math.floor(hex.length / 2);
  const out: Uint8Array = new Uint8Array(len);
  for (let i: number = 0; i < len; i++) {
    out[i] = Number.parseInt(hex.substring(i * 2, i * 2 + 2), 16) & 0xff;
  }
  return out;
}

function bytesToHexLower(bytes: Uint8Array): string {
  const chars: string = '0123456789abcdef';
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    const b: number = bytes[i];
    out += chars.charAt((b >>> 4) & 0x0f) + chars.charAt(b & 0x0f);
  }
  return out;
}

const B64_ALPHA: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function bytesToBase64(bytes: Uint8Array): string {
  let out: string = '';
  let i: number = 0;
  const len: number = bytes.length;
  while (i + 2 < len) {
    const n: number = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    out += B64_ALPHA.charAt((n >>> 18) & 63)
      + B64_ALPHA.charAt((n >>> 12) & 63)
      + B64_ALPHA.charAt((n >>> 6) & 63)
      + B64_ALPHA.charAt(n & 63);
    i += 3;
  }
  const rem: number = len - i;
  if (rem === 1) {
    const n: number = bytes[i] << 16;
    out += B64_ALPHA.charAt((n >>> 18) & 63)
      + B64_ALPHA.charAt((n >>> 12) & 63) + '==';
  } else if (rem === 2) {
    const n: number = (bytes[i] << 16) | (bytes[i + 1] << 8);
    out += B64_ALPHA.charAt((n >>> 18) & 63)
      + B64_ALPHA.charAt((n >>> 12) & 63)
      + B64_ALPHA.charAt((n >>> 6) & 63) + '=';
  }
  return out;
}

function concatBytes(parts: Uint8Array[]): Uint8Array {
  let total: number = 0;
  for (const part of parts) {
    total += part.length;
  }
  const out: Uint8Array = new Uint8Array(total);
  let offset: number = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

function readU64LE(buf: Uint8Array, offset: number): bigint {
  let v: bigint = 0n;
  for (let i: number = 7; i >= 0; i--) {
    v = (v << 8n) | BigInt(buf[offset + i]);
  }
  return v;
}

function writeU64LE(buf: Uint8Array, offset: number, val: bigint): void {
  let v: bigint = val & MASK64;
  for (let i: number = 0; i < 8; i++) {
    buf[offset + i] = Number(v & 0xffn);
    v >>= 8n;
  }
}

function randomBytes(len: number): Uint8Array {
  try {
    const rand: cryptoFramework.Random = cryptoFramework.createRandom();
    const blob: cryptoFramework.DataBlob = rand.generateRandomSync(len);
    if (blob !== null && blob !== undefined && blob.data !== undefined && blob.data.length === len) {
      return blob.data;
    }
  } catch (_err) {
    // 回退 Math.random
  }
  const fallback: Uint8Array = new Uint8Array(len);
  for (let i: number = 0; i < len; i++) {
    fallback[i] = Math.floor(Math.random() * 256) & 0xff;
  }
  return fallback;
}

export function fqRandomDigits(len: number): string {
  const bytes: Uint8Array = randomBytes(len);
  let out: string = '';
  for (let i: number = 0; i < len; i++) {
    const digit: number = i === 0 ? (1 + (bytes[i] % 9)) : (bytes[i] % 10);
    out += digit.toString();
  }
  return out;
}

// ---------------------------------------------------------------------------
// 纯 ArkTS MD5 (RFC 1321)
// ---------------------------------------------------------------------------

const MD5_S: Uint8Array = new Uint8Array([
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
]);

const MD5_K: Uint32Array = new Uint32Array([
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
  0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
  0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
  0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
  0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
  0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
]);

function rotl32(a: number, k: number): number {
  const s: number = k % 32;
  if (s === 0) {
    return a >>> 0;
  }
  return ((a << s) | (a >>> (32 - s))) >>> 0;
}

function md5Digest(msg: Uint8Array): Uint8Array {
  const origLen: number = msg.length;
  const padLen: number = ((56 - ((origLen + 1) % 64)) + 64) % 64;
  const totalLen: number = origLen + 1 + padLen + 8;
  const buf: Uint8Array = new Uint8Array(totalLen);
  buf.set(msg, 0);
  buf[origLen] = 0x80;
  const bitLen: bigint = BigInt(origLen) * 8n;
  writeU64LE(buf, totalLen - 8, bitLen);

  let a0: number = 0x67452301;
  let b0: number = 0xefcdab89;
  let c0: number = 0x98badcfe;
  let d0: number = 0x10325476;
  const m: Uint32Array = new Uint32Array(16);

  for (let off: number = 0; off < totalLen; off += 64) {
    for (let i: number = 0; i < 16; i++) {
      const p: number = off + i * 4;
      m[i] = (buf[p] | (buf[p + 1] << 8) | (buf[p + 2] << 16) | (buf[p + 3] << 24)) >>> 0;
    }
    let a: number = a0;
    let b: number = b0;
    let c: number = c0;
    let d: number = d0;
    for (let i: number = 0; i < 64; i++) {
      let f: number = 0;
      let g: number = 0;
      if (i < 16) {
        f = ((b & c) | ((~b) & d)) >>> 0;
        g = i;
      } else if (i < 32) {
        f = ((d & b) | ((~d) & c)) >>> 0;
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = (b ^ c ^ d) >>> 0;
        g = (3 * i + 5) % 16;
      } else {
        f = (c ^ (b | (~d))) >>> 0;
        g = (7 * i) % 16;
      }
      const sum: number = (a + f + MD5_K[i] + m[g]) >>> 0;
      a = d;
      d = c;
      c = b;
      b = (b + rotl32(sum, MD5_S[i])) >>> 0;
    }
    a0 = (a0 + a) >>> 0;
    b0 = (b0 + b) >>> 0;
    c0 = (c0 + c) >>> 0;
    d0 = (d0 + d) >>> 0;
  }

  const out: Uint8Array = new Uint8Array(16);
  const words: Uint32Array = new Uint32Array([a0, b0, c0, d0]);
  for (let i: number = 0; i < 4; i++) {
    const w: number = words[i];
    out[i * 4] = w & 0xff;
    out[i * 4 + 1] = (w >>> 8) & 0xff;
    out[i * 4 + 2] = (w >>> 16) & 0xff;
    out[i * 4 + 3] = (w >>> 24) & 0xff;
  }
  return out;
}

export function fqMd5HexLower(bytes: Uint8Array): string {
  return bytesToHexLower(md5Digest(bytes));
}

export function fqMd5HexUpper(bytes: Uint8Array): string {
  return fqMd5HexLower(bytes).toUpperCase();
}

// ---------------------------------------------------------------------------
// 纯 ArkTS AES-128-CBC (NoPadding, FIPS-197)
// ---------------------------------------------------------------------------

const AES_SBOX: Uint8Array = new Uint8Array([
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
]);

const AES_RCON: Uint8Array = new Uint8Array([0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36]);

function xtime(a: number): number {
  return ((a << 1) ^ ((a & 0x80) !== 0 ? 0x1b : 0)) & 0xff;
}

function aesExpandKey128(key: Uint8Array): Uint8Array {
  const rk: Uint8Array = new Uint8Array(176);
  rk.set(key, 0);
  for (let i: number = 16; i < 176; i += 4) {
    let t0: number = rk[i - 4];
    let t1: number = rk[i - 3];
    let t2: number = rk[i - 2];
    let t3: number = rk[i - 1];
    if ((i % 16) === 0) {
      const tmp: number = AES_SBOX[t0];
      t0 = AES_SBOX[t1] ^ AES_RCON[(i >> 4) - 1];
      t1 = AES_SBOX[t2];
      t2 = AES_SBOX[t3];
      t3 = tmp;
    }
    rk[i] = rk[i - 16] ^ t0;
    rk[i + 1] = rk[i - 15] ^ t1;
    rk[i + 2] = rk[i - 14] ^ t2;
    rk[i + 3] = rk[i - 13] ^ t3;
  }
  return rk;
}

function aesEncryptBlock(s: Uint8Array, rk: Uint8Array): void {
  for (let i: number = 0; i < 16; i++) {
    s[i] ^= rk[i];
  }
  for (let round: number = 1; round <= 10; round++) {
    for (let i: number = 0; i < 16; i++) {
      s[i] = AES_SBOX[s[i]];
    }
    // ShiftRows (column-major state)
    let t: number = s[1];
    s[1] = s[5];
    s[5] = s[9];
    s[9] = s[13];
    s[13] = t;

    t = s[2];
    s[2] = s[10];
    s[10] = t;
    t = s[6];
    s[6] = s[14];
    s[14] = t;

    t = s[15];
    s[15] = s[11];
    s[11] = s[7];
    s[7] = s[3];
    s[3] = t;

    if (round < 10) {
      for (let c: number = 0; c < 16; c += 4) {
        const a0: number = s[c];
        const a1: number = s[c + 1];
        const a2: number = s[c + 2];
        const a3: number = s[c + 3];
        const xorAll: number = a0 ^ a1 ^ a2 ^ a3;
        s[c] = a0 ^ xorAll ^ xtime(a0 ^ a1);
        s[c + 1] = a1 ^ xorAll ^ xtime(a1 ^ a2);
        s[c + 2] = a2 ^ xorAll ^ xtime(a2 ^ a3);
        s[c + 3] = a3 ^ xorAll ^ xtime(a3 ^ a0);
      }
    }
    const rOff: number = round * 16;
    for (let i: number = 0; i < 16; i++) {
      s[i] ^= rk[rOff + i];
    }
  }
}

function aesCbcNoPadEncrypt(plain: Uint8Array): Uint8Array {
  if (cachedAesRoundKey === null) {
    cachedAesRoundKey = aesExpandKey128(hexToBytes(ARGUS_AES_KEY_HEX));
  }
  const iv: Uint8Array = hexToBytes(ARGUS_AES_IV_HEX);
  const out: Uint8Array = new Uint8Array(plain.length);
  const state: Uint8Array = new Uint8Array(16);
  const prev: Uint8Array = new Uint8Array(16);
  prev.set(iv, 0);

  for (let off: number = 0; off < plain.length; off += 16) {
    for (let i: number = 0; i < 16; i++) {
      state[i] = plain[off + i] ^ prev[i];
    }
    aesEncryptBlock(state, cachedAesRoundKey);
    out.set(state, off);
    prev.set(state, 0);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Go url.Values.Encode() 风格查询串排序与转义
// ---------------------------------------------------------------------------

function goEscape(text: string): string {
  const bytes: Uint8Array = fqUtf8Bytes(text);
  const hex: string = '0123456789ABCDEF';
  let out: string = '';
  for (let i: number = 0; i < bytes.length; i++) {
    const b: number = bytes[i];
    if ((b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57)
      || b === 45 || b === 95 || b === 46 || b === 126) {
      out += String.fromCharCode(b);
    } else if (b === 32) {
      out += '+';
    } else {
      out += '%' + hex.charAt((b >>> 4) & 0x0f) + hex.charAt(b & 0x0f);
    }
  }
  return out;
}

export class FqQueryPair {
  readonly key: string;
  readonly value: string;

  constructor(key: string, value: string) {
    this.key = key;
    this.value = value;
  }
}

export function fqSortedQuery(pairs: FqQueryPair[]): string {
  const copy: FqQueryPair[] = pairs.slice();
  copy.sort((a: FqQueryPair, b: FqQueryPair): number => {
    if (a.key < b.key) {
      return -1;
    }
    if (a.key > b.key) {
      return 1;
    }
    return 0;
  });
  const parts: string[] = [];
  for (const pair of copy) {
    parts.push(`${goEscape(pair.key)}=${goEscape(pair.value)}`);
  }
  return parts.join('&');
}

function queryParam(query: string, name: string): string {
  if (query.length === 0) {
    return '';
  }
  const segs: string[] = query.split('&');
  for (const seg of segs) {
    const eq: number = seg.indexOf('=');
    const rawKey: string = eq >= 0 ? seg.substring(0, eq) : seg;
    if (rawKey === name) {
      const rawVal: string = eq >= 0 ? seg.substring(eq + 1) : '';
      try {
        return decodeURIComponent(rawVal.replace(/\+/g, '%20'));
      } catch (_err) {
        return rawVal;
      }
    }
  }
  return '';
}

// ---------------------------------------------------------------------------
// SM3
// ---------------------------------------------------------------------------

function sm3P0(x: number): number {
  return (x ^ rotl32(x, 9) ^ rotl32(x, 17)) >>> 0;
}

function sm3P1(x: number): number {
  return (x ^ rotl32(x, 15) ^ rotl32(x, 23)) >>> 0;
}

function sm3FF(x: number, y: number, z: number, j: number): number {
  return (j < 16 ? (x ^ y ^ z) : ((x & y) | (x & z) | (y & z))) >>> 0;
}

function sm3GG(x: number, y: number, z: number, j: number): number {
  return (j < 16 ? (x ^ y ^ z) : ((x & y) | ((~x) & z))) >>> 0;
}

function sm3Cf(v: Uint32Array, block: Uint8Array, offset: number): Uint32Array {
  const w: Uint32Array = new Uint32Array(68);
  for (let i: number = 0; i < 16; i++) {
    const p: number = offset + i * 4;
    w[i] = ((block[p] << 24) | (block[p + 1] << 16) | (block[p + 2] << 8) | block[p + 3]) >>> 0;
  }
  for (let j: number = 16; j < 68; j++) {
    w[j] = (sm3P1((w[j - 16] ^ w[j - 9] ^ rotl32(w[j - 3], 15)) >>> 0)
      ^ rotl32(w[j - 13], 7) ^ w[j - 6]) >>> 0;
  }
  const w1: Uint32Array = new Uint32Array(64);
  for (let j: number = 0; j < 64; j++) {
    w1[j] = (w[j] ^ w[j + 4]) >>> 0;
  }

  let a: number = v[0];
  let b: number = v[1];
  let c: number = v[2];
  let d: number = v[3];
  let e: number = v[4];
  let f: number = v[5];
  let g: number = v[6];
  let h: number = v[7];

  for (let j: number = 0; j < 64; j++) {
    const tj: number = j < 16 ? 0x79cc4519 : 0x7a879d8a;
    const ss1: number = rotl32((rotl32(a, 12) + e + rotl32(tj, j)) >>> 0, 7);
    const ss2: number = (ss1 ^ rotl32(a, 12)) >>> 0;
    const tt1: number = (sm3FF(a, b, c, j) + d + ss2 + w1[j]) >>> 0;
    const tt2: number = (sm3GG(e, f, g, j) + h + ss1 + w[j]) >>> 0;
    d = c;
    c = rotl32(b, 9);
    b = a;
    a = tt1;
    h = g;
    g = rotl32(f, 19);
    f = e;
    e = sm3P0(tt2);
  }

  return new Uint32Array([
    (a ^ v[0]) >>> 0, (b ^ v[1]) >>> 0, (c ^ v[2]) >>> 0, (d ^ v[3]) >>> 0,
    (e ^ v[4]) >>> 0, (f ^ v[5]) >>> 0, (g ^ v[6]) >>> 0, (h ^ v[7]) >>> 0,
  ]);
}

function sm3Hash(msg: Uint8Array): Uint8Array {
  const origLen: number = msg.length;
  const reserve: number = (origLen % 64) + 1;
  let rangeEnd: number = 56;
  if (rangeEnd < reserve) {
    rangeEnd += 64;
  }
  const padZero: number = rangeEnd - reserve;
  const padded: Uint8Array = new Uint8Array(origLen + 1 + padZero + 8);
  padded.set(msg, 0);
  padded[origLen] = 0x80;

  const bitLen: bigint = BigInt(origLen) * 8n;
  const lenPos: number = origLen + 1 + padZero;
  for (let i: number = 0; i < 8; i++) {
    padded[lenPos + i] = Number((bitLen >> BigInt((7 - i) * 8)) & 0xffn);
  }

  let v: Uint32Array = new Uint32Array(SM3_IV);
  for (let i: number = 0; i < padded.length; i += 64) {
    v = sm3Cf(v, padded, i);
  }

  const out: Uint8Array = new Uint8Array(32);
  for (let i: number = 0; i < 8; i++) {
    const word: number = v[i];
    out[i * 4] = (word >>> 24) & 0xff;
    out[i * 4 + 1] = (word >>> 16) & 0xff;
    out[i * 4 + 2] = (word >>> 8) & 0xff;
    out[i * 4 + 3] = word & 0xff;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Simon-128/256 (64-bit BigInt)
// ---------------------------------------------------------------------------

function rotl64(v: bigint, n: number): bigint {
  const sn: bigint = BigInt(n);
  const inv: bigint = BigInt(64 - n);
  return ((v << sn) | (v >> inv)) & MASK64;
}

function rotr64(v: bigint, n: number): bigint {
  const sn: bigint = BigInt(n);
  const inv: bigint = BigInt(64 - n);
  return ((v >> sn) | (v << inv)) & MASK64;
}

function simonKeyExpansion(k: bigint[]): bigint[] {
  const key: bigint[] = new Array<bigint>(72);
  for (let i: number = 0; i < 4; i++) {
    key[i] = k[i] & MASK64;
  }
  for (let i: number = 4; i < 72; i++) {
    let tmp: bigint = rotr64(key[i - 1], 3);
    tmp ^= key[i - 3];
    tmp ^= rotr64(tmp, 1);
    const notVal: bigint = (~key[i - 4]) & MASK64;
    const bitVal: bigint = (SIMON_Z >> BigInt((i - 4) % 62)) & 1n;
    key[i] = (notVal ^ tmp ^ bitVal ^ 3n) & MASK64;
  }
  return key;
}

function simonEnc(pt0: bigint, pt1: bigint, k: bigint[]): bigint[] {
  const key: bigint[] = simonKeyExpansion(k);
  let xi: bigint = pt0 & MASK64;
  let xi1: bigint = pt1 & MASK64;
  for (let i: number = 0; i < 72; i++) {
    const tmp: bigint = xi1;
    const f: bigint = rotl64(xi1, 1) & rotl64(xi1, 8);
    xi1 = (xi ^ f ^ rotl64(xi1, 2) ^ key[i]) & MASK64;
    xi = tmp;
  }
  return [xi, xi1];
}

// ---------------------------------------------------------------------------
// x-ladon
// ---------------------------------------------------------------------------

function ladonExpandHashTable(md5Hex: string): Uint8Array {
  const ht: Uint8Array = new Uint8Array(288);
  const bytes: Uint8Array = fqUtf8Bytes(md5Hex);
  const copyLen: number = Math.min(32, bytes.length);
  for (let i: number = 0; i < copyLen; i++) {
    ht[i] = bytes[i];
  }
  const temp: bigint[] = [];
  for (let i: number = 0; i < 4; i++) {
    temp.push(readU64LE(ht, i * 8));
  }
  let bufB0: bigint = temp[0];
  let bufB8: bigint = temp[1];
  temp.splice(0, 2);
  for (let i: number = 0; i < 34; i++) {
    const x9: bigint = bufB0;
    let x8: bigint = bufB8;
    x8 = rotr64(x8, 8);
    x8 = (x8 + x9) & MASK64;
    x8 ^= BigInt(i);
    temp.push(x8);
    x8 ^= rotl64(x9, 3);
    writeU64LE(ht, (i + 1) * 8, x8);
    bufB0 = x8;
    const next: bigint | undefined = temp.shift();
    bufB8 = next !== undefined ? next : 0n;
  }
  return ht;
}

function ladonEncryptBlock(ht: Uint8Array, block: Uint8Array, offset: number): Uint8Array {
  let d0: bigint = readU64LE(block, offset);
  let d1: bigint = readU64LE(block, offset + 8);
  for (let i: number = 0; i < 34; i++) {
    const h: bigint = readU64LE(ht, i * 8);
    d1 = (h ^ ((d0 + rotr64(d1, 8)) & MASK64)) & MASK64;
    d0 = (d1 ^ rotl64(d0, 3)) & MASK64;
  }
  const out: Uint8Array = new Uint8Array(16);
  writeU64LE(out, 0, d0);
  writeU64LE(out, 8, d1);
  return out;
}

function ladonEncryptRaw(md5Hex: string, data: Uint8Array): Uint8Array {
  const ht: Uint8Array = ladonExpandHashTable(md5Hex);
  const pad: number = 16 - (data.length % 16);
  const input: Uint8Array = new Uint8Array(data.length + pad);
  input.set(data, 0);
  for (let i: number = data.length; i < input.length; i++) {
    input[i] = pad;
  }
  const out: Uint8Array = new Uint8Array(input.length);
  for (let i: number = 0; i < input.length; i += 16) {
    const encBlock: Uint8Array = ladonEncryptBlock(ht, input, i);
    out.set(encBlock, i);
  }
  return out;
}

function ladonEncrypt(khronos: number, lcId: number, aid: number, rand4: Uint8Array): string {
  const data: Uint8Array = fqUtf8Bytes(`${khronos}-${lcId}-${aid}`);
  const keygen: Uint8Array = concatBytes([rand4, fqUtf8Bytes(`${aid}`)]);
  const md5Hex: string = fqMd5HexLower(keygen);
  const enc: Uint8Array = ladonEncryptRaw(md5Hex, data);
  return bytesToBase64(concatBytes([rand4, enc]));
}

// ---------------------------------------------------------------------------
// Encode-only ProtoBuf (32-bit masked varint)
// ---------------------------------------------------------------------------

class ProtoField {
  readonly idx: number;
  readonly typ: number;
  readonly v: bigint;
  readonly buf: Uint8Array;

  constructor(idx: number, typ: number, v: bigint, buf: Uint8Array) {
    this.idx = idx;
    this.typ = typ;
    this.v = v;
    this.buf = buf;
  }
}

function writeVarint(out: number[], val: bigint): void {
  let n: bigint = val & MASK32_BIG;
  while (n >= 128n) {
    out.push(Number((n & 127n) | 128n));
    n >>= 7n;
  }
  out.push(Number(n & 127n));
}

class ProtoBuf {
  private readonly fields: ProtoField[] = [];

  public putVarint(idx: number, v: bigint): void {
    this.fields.push(new ProtoField(idx, 0, v, new Uint8Array(0)));
  }

  public putBytes(idx: number, buf: Uint8Array): void {
    this.fields.push(new ProtoField(idx, 2, 0n, buf));
  }

  public putUtf8(idx: number, s: string): void {
    this.putBytes(idx, fqUtf8Bytes(s));
  }

  public putProtobuf(idx: number, pb: ProtoBuf): void {
    this.putBytes(idx, pb.toBuf());
  }

  public toBuf(): Uint8Array {
    const out: number[] = [];
    for (const f of this.fields) {
      writeVarint(out, (BigInt(f.idx) << 3n) | BigInt(f.typ & 7));
      if (f.typ === 0) {
        writeVarint(out, f.v);
      } else if (f.typ === 2) {
        writeVarint(out, BigInt(f.buf.length));
        for (let i: number = 0; i < f.buf.length; i++) {
          out.push(f.buf[i]);
        }
      }
    }
    return new Uint8Array(out);
  }
}

// ---------------------------------------------------------------------------
// x-argus 551
// ---------------------------------------------------------------------------

function pkcs7Align(buf: Uint8Array): Uint8Array {
  const pad: number = 16 - (buf.length % 16);
  const out: Uint8Array = new Uint8Array(buf.length + pad);
  out.set(buf, 0);
  for (let i: number = buf.length; i < out.length; i++) {
    out[i] = pad;
  }
  return out;
}

function simonEncryptPadded(pb: Uint8Array): Uint8Array {
  if (cachedSignKeyWords === null) {
    const keyBytes: Uint8Array = hexToBytes(ARGUS_SIGN_KEY_HEX);
    cachedSignKeyWords = [
      readU64LE(keyBytes, 0),
      readU64LE(keyBytes, 8),
      readU64LE(keyBytes, 16),
      readU64LE(keyBytes, 24),
    ];
  }
  const out: Uint8Array = new Uint8Array(pb.length);
  for (let i: number = 0; i < pb.length; i += 16) {
    const ct: bigint[] = simonEnc(readU64LE(pb, i), readU64LE(pb, i + 8), cachedSignKeyWords);
    writeU64LE(out, i, ct[0]);
    writeU64LE(out, i + 8, ct[1]);
  }
  return out;
}

function argusBodyHash(stubHex: string): Uint8Array {
  if (stubHex.length === 0) {
    return sm3Hash(new Uint8Array(16)).slice(0, 6);
  }
  return sm3Hash(hexToBytes(stubHex)).slice(0, 6);
}

function argusQueryHash(query: string): Uint8Array {
  if (query.length === 0) {
    return sm3Hash(new Uint8Array(16)).slice(0, 6);
  }
  return sm3Hash(fqUtf8Bytes(query)).slice(0, 6);
}

function reverseInPlace(buf: Uint8Array): void {
  let lo: number = 0;
  let hi: number = buf.length - 1;
  while (lo < hi) {
    const tmp: number = buf[lo];
    buf[lo] = buf[hi];
    buf[hi] = tmp;
    lo++;
    hi--;
  }
}

function argusEncryptLegacyBytes(rawBean: Uint8Array): string {
  const pb: Uint8Array = pkcs7Align(rawBean);
  const encPb: Uint8Array = simonEncryptPadded(pb);
  const length: number = pb.length + 8;
  const bBuf: Uint8Array = new Uint8Array(length);
  bBuf.set(encPb, 0);
  for (let i: number = 8; i < length; i++) {
    const src: number = i < encPb.length ? encPb[i] : 0;
    bBuf[i] = src ^ encPb[i % 8];
  }
  reverseInPlace(bBuf);
  const padded: Uint8Array = pkcs7Align(concatBytes([bBuf, fqUtf8Bytes('ao')]));
  return bytesToBase64(aesCbcNoPadEncrypt(padded));
}

function argusEncrypt551(bean: ProtoBuf): string {
  const pb: Uint8Array = pkcs7Align(bean.toBuf());
  const encPb: Uint8Array = simonEncryptPadded(pb);
  const un: Uint8Array = concatBytes([ARGUS_551_MAGIC8, encPb, ARGUS_551_TAIL9]);
  const buf: Uint8Array = new Uint8Array(un.length);
  buf.set(ARGUS_551_MAGIC8, 0);
  for (let i: number = 8; i < un.length; i++) {
    buf[i] = un[i] ^ ARGUS_551_MAGIC8[i % 8];
  }
  reverseInPlace(buf);
  const padded: Uint8Array = pkcs7Align(concatBytes([buf, fqUtf8Bytes('ao')]));
  const out: Uint8Array = aesCbcNoPadEncrypt(padded);
  return bytesToBase64(concatBytes([ARGUS_551_PREFIX, out]));
}

function buildArgusBean551(query: string, stubHex: string, ts: number, aid: number,
  licenseId: number, deviceId: string, randField: number): ProtoBuf {
  const bean: ProtoBuf = new ProtoBuf();
  bean.putVarint(1, 1077940818n);
  bean.putVarint(2, 2n);
  bean.putVarint(3, BigInt(randField));
  bean.putUtf8(4, `${aid}`);
  bean.putUtf8(5, deviceId);
  bean.putUtf8(6, `${licenseId}`);
  bean.putUtf8(7, queryParam(query, 'version_name'));
  bean.putUtf8(8, 'v04.04.05-ov-android');
  bean.putVarint(9, 134744640n);
  bean.putBytes(10, new Uint8Array(8));
  bean.putVarint(11, 0n);
  bean.putVarint(12, BigInt(ts) << 1n);
  bean.putBytes(13, argusBodyHash(stubHex));
  bean.putBytes(14, argusQueryHash(query));

  const sub15: ProtoBuf = new ProtoBuf();
  sub15.putVarint(1, 1n);
  sub15.putVarint(2, 1n);
  sub15.putVarint(3, 1n);
  sub15.putVarint(7, 0xC792ECCCn);
  bean.putProtobuf(15, sub15);

  bean.putUtf8(16, '');
  bean.putUtf8(20, 'none');
  bean.putVarint(21, 738n);

  const sub23: ProtoBuf = new ProtoBuf();
  sub23.putUtf8(1, 'NX551J');
  sub23.putVarint(2, 8196n);
  sub23.putVarint(4, 0x80E0D800n);
  bean.putProtobuf(23, sub23);

  bean.putVarint(25, 2n);
  return bean;
}

// ---------------------------------------------------------------------------
// 公开入口：签名头生成 & 启动自检
// ---------------------------------------------------------------------------

/** 为上游 fqnovel API 生成带 x-argus / x-ladon / x-khronos / x-ss-req-ticket 的完整请求头。 */
export function fqSignUpstreamHeaders(query: string, cookie: string, stubHex: string = ''): Record<string, string> {
  const ts: number = Math.floor(Date.now() / 1000);
  const rand4: Uint8Array = randomBytes(4);
  const randFieldBytes: Uint8Array = randomBytes(4);
  const randField: number = ((randFieldBytes[0] << 24) | (randFieldBytes[1] << 16)
    | (randFieldBytes[2] << 8) | randFieldBytes[3]) | 0;
  const deviceId: string = queryParam(query, 'device_id');

  const bean: ProtoBuf = buildArgusBean551(
    query, stubHex, ts, FQ_FANQIE_AID, FQ_FANQIE_LICENSE_ID, deviceId, randField,
  );
  const headers: Record<string, string> = {};
  headers['User-Agent'] = FQ_FANQIE_UA;
  headers['x-ss-req-ticket'] = `${ts * 1000}`;
  headers['x-khronos'] = `${ts}`;
  headers['x-ladon'] = ladonEncrypt(ts, FQ_FANQIE_LICENSE_ID, FQ_FANQIE_AID, rand4);
  headers['x-argus'] = argusEncrypt551(bean);
  if (stubHex.length > 0) {
    headers['x-ss-stub'] = stubHex;
  }
  if (cookie.length > 0) {
    headers['Cookie'] = cookie;
  }
  return headers;
}

/** 用上游 vectors.json 黄金测试向量自检 MD5 / SM3 / Simon / Ladon / AES-Argus 是否逐字节一致。 */
export function fqVerifySignerSelfTest(): boolean {
  if (cachedSelfTestOk !== null) {
    return cachedSelfTestOk;
  }
  try {
    if (fqMd5HexLower(fqUtf8Bytes('abc')) !== '900150983cd24fb0d6963f7d28e17f72') {
      cachedSelfTestOk = false;
      return false;
    }
    const hAbc: string = bytesToHexLower(sm3Hash(fqUtf8Bytes('abc')));
    if (hAbc !== '66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0') {
      cachedSelfTestOk = false;
      return false;
    }
    const ct: bigint[] = simonEnc(
      1234567890123456789n, 9876543210987654321n,
      [1111111111111111111n, 2222222222222222222n, 3333333333333333333n, 4444444444444444444n],
    );
    if (ct[0] !== 6071150433487837324n || ct[1] !== 2027321285990159935n) {
      cachedSelfTestOk = false;
      return false;
    }
    const lad: string = ladonEncrypt(1700000000, 1611921764, 1967, hexToBytes('01020304'));
    if (lad !== 'AQIDBKM7Y7bWnOIUXmTybD6/MpGbuge4sBwUJsyHVivhtMsH') {
      cachedSelfTestOk = false;
      return false;
    }
    const beanHex: string =
      '08d2a4808204100218f8acd191012204313936372a0e746573745f6465766963655f6964320a31363131393231373634' +
      '3a004200480052005a006080c49fd50c6a06106e34a2b8c77206ac5095fc674e7a0c08011001180138ccd9cbbc0c8201' +
      '00a201046e6f6e65a801e205ba01110a064e583535314a1084402080b0838708c80102';
    const expectedArgus: string =
      'CenCagJvoxTUWE5EKHSREum5XvTccRUiQ6zMVQ+ukI60LEAcPfL4G+G7JQ+PQUf1N/GhJZfgDbrDQz6bB5hu2WHD6Jhk+ZJa' +
      '5OVOITddXAmdw03KsxjyGgg59eQAw/3C77PsT/y36u1YWD9aqegf30VVgrG4doDhNoPZoaTbx4qAzXrwY/gAsrW3zXEgEP2R' +
      'gepRfPugDCNZPoqFu76/8g==';
    const gotArgus: string = argusEncryptLegacyBytes(hexToBytes(beanHex));
    cachedSelfTestOk = gotArgus === expectedArgus;
    return cachedSelfTestOk;
  } catch (_err) {
    cachedSelfTestOk = false;
    return false;
  }
}
