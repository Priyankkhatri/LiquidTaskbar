export const BACKDROP_BINARY_HEADER_BYTES = 24;

export interface ParsedBackdropBinary {
  seq: number;
  width: number;
  height: number;
  avgLuma: number;
  captureUs: number;
  rgba: Uint8Array | null;
}

/**
 * Decodes the 24-byte LE binary packet emitted by `get_backdrop_binary`.
 * Returns `rgba: null` when `width === 0` (desktop pixels unchanged since `lastSeq`).
 */
export function parseBackdropBinaryPacket(buf: ArrayBuffer): ParsedBackdropBinary | null {
  if (!(buf instanceof ArrayBuffer) || buf.byteLength < BACKDROP_BINARY_HEADER_BYTES) {
    return null;
  }
  const view = new DataView(buf);
  const seqLo = view.getUint32(0, true);
  const seqHi = view.getUint32(4, true);
  const seq = seqHi * 4294967296 + seqLo;
  const width = view.getUint32(8, true);
  const height = view.getUint32(12, true);
  const avgLuma = view.getFloat32(16, true);
  const captureUs = view.getUint32(20, true);

  if (width === 0 || height === 0) {
    return { seq, width: 0, height: 0, avgLuma, captureUs, rgba: null };
  }
  const expected = BACKDROP_BINARY_HEADER_BYTES + width * height * 4;
  if (buf.byteLength < expected) {
    return null;
  }
  return {
    seq,
    width,
    height,
    avgLuma,
    captureUs,
    rgba: new Uint8Array(buf, BACKDROP_BINARY_HEADER_BYTES, width * height * 4),
  };
}
