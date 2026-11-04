/** Binary STL from non-indexed triangle positions. */
export function binaryStl(positions: Float32Array): ArrayBuffer {
  const n = positions.length / 9
  const buf = new ArrayBuffer(84 + 50 * n)
  const v = new DataView(buf)
  v.setUint32(80, n, true)
  for (let t = 0; t < n; t++) {
    const p = positions.subarray(9 * t, 9 * t + 9)
    const ux = p[3] - p[0], uy = p[4] - p[1], uz = p[5] - p[2]
    const wx = p[6] - p[0], wy = p[7] - p[1], wz = p[8] - p[2]
    let nx = uy * wz - uz * wy, ny = uz * wx - ux * wz, nz = ux * wy - uy * wx
    const len = Math.hypot(nx, ny, nz) || 1
    nx /= len; ny /= len; nz /= len
    const o = 84 + 50 * t
    ;[nx, ny, nz, ...p].forEach((x, i) => v.setFloat32(o + 4 * i, x, true))
  }
  return buf
}

const CRC = Array.from({ length: 256 }, (_, n) => {
  for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1
  return n >>> 0
})
export function crc32(b: Uint8Array) {
  let c = ~0
  for (const x of b) c = CRC[(c ^ x) & 255] ^ (c >>> 8)
  return ~c >>> 0
}

/** A .zip of the files, each deflated with the platform's CompressionStream. UTF-8 names, no
 *  ZIP64 (fine below 4 GB). `now` stamps the entries. */
export async function zip(files: { name: string; data: Uint8Array<ArrayBuffer> }[], now = new Date()): Promise<Blob> {
  const time = (now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1)
  const date = ((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate()
  const body: BlobPart[] = [], dir: BlobPart[] = []
  let at = 0, dirSize = 0
  for (const f of files) {
    const name = new TextEncoder().encode(f.name)
    const packed = new Uint8Array(await new Response(new Blob([f.data]).stream().pipeThrough(new CompressionStream('deflate-raw'))).arrayBuffer())
    const crc = crc32(f.data)
    // fields the local header and the central directory entry share: version 2.0, UTF-8 name, deflate
    const shared = (v: DataView, o: number) => {
      ;[20, 0x0800, 8, time, date].forEach((x, i) => v.setUint16(o + 2 * i, x, true))
      ;[crc, packed.length, f.data.length].forEach((x, i) => v.setUint32(o + 10 + 4 * i, x, true))
      v.setUint16(o + 22, name.length, true)
    }
    const local = new DataView(new ArrayBuffer(30))
    local.setUint32(0, 0x04034b50, true)
    shared(local, 4)
    const entry = new DataView(new ArrayBuffer(46))
    entry.setUint32(0, 0x02014b50, true)
    entry.setUint16(4, 20, true)
    shared(entry, 6)
    entry.setUint32(42, at, true)
    body.push(local, name, packed)
    dir.push(entry, name)
    at += 30 + name.length + packed.length
    dirSize += 46 + name.length
  }
  const end = new DataView(new ArrayBuffer(22))
  end.setUint32(0, 0x06054b50, true)
  end.setUint16(8, files.length, true)
  end.setUint16(10, files.length, true)
  end.setUint32(12, dirSize, true)
  end.setUint32(16, at, true)
  return new Blob([...body, ...dir, end], { type: 'application/zip' })
}

/** Triangle positions from a binary or ASCII STL. */
export function parseStl(buf: ArrayBuffer): Float32Array {
  const v = new DataView(buf)
  const n = buf.byteLength >= 84 ? v.getUint32(80, true) : -1
  if (84 + 50 * n === buf.byteLength) {
    const out = new Float32Array(9 * n)
    for (let t = 0; t < n; t++) for (let i = 0; i < 9; i++) out[9 * t + i] = v.getFloat32(84 + 50 * t + 12 + 4 * i, true)
    return out
  }
  const text = new TextDecoder().decode(buf)
  if (!/^\s*solid/.test(text)) throw new Error('not an STL file')
  const nums = [...text.matchAll(/vertex\s+(\S+)\s+(\S+)\s+(\S+)/g)].flatMap(m => [+m[1], +m[2], +m[3]])
  return new Float32Array(nums)
}
