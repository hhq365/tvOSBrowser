// Legacy WebM MIME strings often omit the level. Bound both picture size
// and luma samples per second for the profiles exposed by the adapter.
function tvBroVP9Level(w, h, fps) {
    const pixels = w * h, rate = pixels * fps;
    if (pixels <= 983040 && rate <= 36864000) return 31;
    if (pixels <= 2228224) return rate <= 83558400 ? 40 : 41;
    return rate <= 311951360 ? 50 : 51;
}

// Repackage a clear, single-track VP9 WebM stream for the local fMP4 HLS
// player. Keep the coded frames intact and use their original timestamps.
function tvBroVP9(onInit, onMedia, codec) {
    // Keep each base64 message within 16 MiB, including on UHD video.
    const maxPart = 12 * 1024 * 1024;
    const maxElement = 32 * 1024 * 1024;
    const check = ok => {
        if (!ok) throw new Error('Unsupported VP9 WebM stream');
    };
    const number = bytes => {
        check(bytes?.length && bytes.length <= 8);
        let value = 0;
        for (const byte of bytes) value = value * 256 + byte;
        check(Number.isSafeInteger(value));
        return value;
    };
    // EBML element IDs retain the marker bit. Sizes and track numbers do not.
    const width = byte => Math.clz32(byte) - 23;
    function header(bytes, i) {
        const idSize = width(bytes[i]);
        check(idSize <= 4);
        if (i + idSize >= bytes.length) return;
        const j = i + idSize, sizeWidth = width(bytes[j]);
        check(sizeWidth <= 8);
        const start = j + sizeWidth;
        if (start > bytes.length) return;
        const id = number(bytes.subarray(i, j));
        let size = bytes[j] & (255 >> sizeWidth);
        for (let n = j + 1; n < start; ++n) size = size * 256 + bytes[n];
        check(id === 0x18538067 || (Number.isSafeInteger(size) && size < 2 ** (7 * sizeWidth) - 1));
        return { id, start, size };
    }
    function each(bytes, visit) {
        for (let i = 0; i < bytes.length; ) {
            const h = header(bytes, i);
            check(h);
            i = h.start + h.size;
            check(i <= bytes.length);
            visit(h.id, bytes.subarray(h.start, i));
        }
    }
    function fields(bytes) {
        check(bytes && bytes.length <= 1024 * 1024);
        const map = Object.create(null);
        each(bytes, (id, value) => {
            if (id === 0xae) check(!map[id]); // Only one TrackEntry.
            map[id] = value;
        });
        return map;
    }
    const zeros = length => new Uint8Array(length);
    function words(...values) {
        const out = zeros(values.length * 4), view = new DataView(out.buffer);
        values.forEach((v, i) => view.setUint32(4 * i, v));
        return out;
    }
    function join(...parts) {
        const out = zeros(parts.reduce((n, p) => n + p.length, 0));
        let i = 0;
        for (const p of parts) {
            out.set(p, i);
            i += p.length;
        }
        return out;
    }
    const tag = s => Uint8Array.from(s, ch => ch.charCodeAt(0));
    function box(type, ...parts) {
        const out = join(zeros(4), tag(type), ...parts);
        new DataView(out.buffer).setUint32(0, out.length);
        return out;
    }
    // YouTube WebM uses millisecond timestamps. Track 1 remains separate
    // from the AAC rendition, with all sample metadata in the fragments.
    function init(w, h, config) {
        const matrix = words(65536, 0, 0, 0, 65536, 0, 0, 0, 0x40000000);
        const mvhd = box('mvhd', words(0, 0, 0, 1000, 0, 65536, 0x1000000, 0, 0), matrix, zeros(24), words(2));
        const tkhd = box('tkhd', words(3, 0, 0, 1, 0, 0, 0, 0, 0, 0), matrix, words(w << 16, h << 16));
        const mdhd = box('mdhd', words(0, 0, 0, 1000, 0, 0x55c40000));
        const hdlr = box('hdlr', words(0, 0), tag('vide'), zeros(13));
        const dinf = box('dinf', box('dref', words(0, 1), box('url ', words(1))));
        const entry = box('vp09', words(0, 1), zeros(16), words((w << 16) | h, 0x480000, 0x480000, 0),
            Uint8Array.of(0, 1), zeros(32), words(0x18ffff), box('vpcC', config));
        const stbl = box('stbl', box('stsd', words(0, 1), entry), box('stts', zeros(8)), box('stsc', zeros(8)),
            box('stsz', zeros(12)), box('stco', zeros(8)));
        const minf = box('minf', box('vmhd', words(1, 0, 0)), dinf, stbl);
        const trak = box('trak', tkhd, box('mdia', mdhd, hdlr, minf));
        const mvex = box('mvex', box('trex', words(0, 1, 1, 0, 0, 0)));
        return join(box('ftyp', tag('iso6'), words(512), tag('iso6mp41')), box('moov', mvhd, trak, mvex));
    }
    let track, frameDuration;
    function tracks(bytes) {
        const t = fields(fields(bytes)[0xae]);
        check(!t[0x6d80] && number(t[0x83]) === 1 && t[0x86]?.length === 5 &&
            String.fromCharCode(...t[0x86]) === 'V_VP9');
        track = number(t[0xd7]);
        check(track > 0 && track <= 126);
        const video = fields(t[0xe0]), w = number(video[0xb0]), h = number(video[0xba]);
        check(w && h && w <= 3840 && h <= 3840 && w * h <= 3840 * 2160 && !video[0x53c0]);
        const color = video[0x55b0] ? fields(video[0x55b0]) : {};
        const value = (key, fallback = 2) => color[key] ? number(color[key]) : fallback;
        const transfer = value(0x55ba);
        check(value(0x55b2, 8) === 8 && transfer !== 16 && transfer !== 18);
        frameDuration = t[0x23e383] ? number(t[0x23e383]) / 1e6 : 0;
        const fps = frameDuration ? Math.round(1000 / frameDuration) : 60;
        check(fps > 0 && fps <= 60);
        const match = /^vp09\.00\.(\d\d)\.08(?:\.|$)/i.exec(codec);
        check(match || /^(vp9|vp09)$/i.test(codec));
        const level = match ? Number(match[1]) : tvBroVP9Level(w, h, fps);
        const config = Uint8Array.of(1, 0, 0, 0, 0, level, value(0x55b9) === 2 ? 0x83 : 0x82,
            value(0x55bb), transfer, value(0x55b1), 0, 0);
        onInit(init(w, h, config), { kind: 'video', trackID: 1, timescale: 1000, codec: 'vp09.00.' + level + '.08' });
    }
    // One trun per fragment: duration, byte count and dependency flags.
    // Use a stable sequence number for retransmits and absolute tfdt on seek.
    function emit(samples, size, end) {
        const { time, sync } = samples[0];
        const table = zeros(12 * samples.length), view = new DataView(table.buffer);
        samples.forEach((s, i) => {
            view.setUint32(i * 12, (samples[i + 1]?.time ?? end) - s.time);
            view.setUint32(i * 12 + 4, s.data.length);
            view.setUint32(i * 12 + 8, s.sync ? 0x02000000 : 0x01010000);
        });
        const tfhd = box('tfhd', words(0x20000, 1));
        const tfdt = box('tfdt', words(0x1000000, Math.floor(time / 4294967296), time));
        const trun = box('trun', words(0x701, samples.length, 0), table);
        const moof = box('moof', box('mfhd', words(0, time + 1)), box('traf', tfhd, tfdt, trun));
        new DataView(moof.buffer).setUint32(moof.length - table.length - 4, moof.length + 8);
        const out = zeros(moof.length + 8 + size);
        out.set(moof);
        out.set(words(8 + size, 0x6d646174), moof.length); // mdat
        let pos = moof.length + 8;
        for (const s of samples) {
            out.set(s.data, pos);
            pos += s.data.length;
        }
        onMedia(out, { start: time / 1000, duration: (end - time) / 1000, sync });
    }
    function cluster(bytes) {
        check(track);
        let base, size = 0, samples = [];
        each(bytes, (id, block) => {
            if (id === 0xe7) {
                base = number(block);
                return;
            }
            if (id !== 0xa3) {
                check(id !== 0xa0 && id !== 0xaf); // No BlockGroup or EncryptedBlock.
                return;
            }
            check(block.length > 4 && block[0] === (0x80 | track) && !(block[3] & 6) && (block[4] & 0xf0) === 0x80);
            const time = base + new DataView(block.buffer, block.byteOffset).getInt16(1);
            check(Number.isSafeInteger(time) && time >= 0 && (!samples.length || time > samples[samples.length - 1].time));
            const data = block.subarray(4);
            // Leave room for the MP4 headers and split oversized clusters only
            // between complete VP9 frames. No second copy of the cluster.
            check(data.length <= maxPart - 128);
            if (size + data.length + samples.length * 12 + 128 > maxPart) {
                emit(samples, size, time);
                samples = [];
                size = 0;
            }
            check(samples.length < 4096);
            samples.push({ time, data, sync: !!(block[3] & 128) });
            size += data.length;
        });
        if (samples.length) {
            const last = samples[samples.length - 1].time;
            const duration = frameDuration || (samples.length > 1 ? (last - samples[0].time) / (samples.length - 1) : 33);
            emit(samples, size, last + Math.max(1, Math.round(duration)));
        }
    }
    function element(id, bytes) {
        if (id === 0x1549a966) {
            const scale = fields(bytes)[0x2ad7b1];
            check(!scale || number(scale) === 1000000);
        } else if (id === 0x1654ae6b) tracks(bytes);
        else if (id === 0x1f43b675) cluster(bytes);
    }
    // A Segment can span the entire film. Consume only its header. Reuse
    // complete elements in place and save just the one cut by an append.
    const prefix = zeros(12);
    let pending, used = 0;
    function append(input) {
        check(input instanceof Uint8Array);
        let i = 0;
        while (i < input.length) {
            if (!pending) {
                prefix[used++] = input[i++];
                pending = header(prefix.subarray(0, used), 0);
                if (!pending) continue;
                used = 0;
                if (pending.id === 0x18538067 || !pending.size) {
                    pending = null;
                    continue;
                }
                check(pending.size <= maxElement);
                if (input.length - i >= pending.size) {
                    element(pending.id, input.subarray(i, i + pending.size));
                    i += pending.size;
                    pending = null;
                    continue;
                }
                pending.bytes = zeros(pending.size);
            }
            const n = Math.min(pending.size - used, input.length - i);
            pending.bytes.set(input.subarray(i, i + n), used);
            used += n;
            i += n;
            if (used === pending.size) {
                element(pending.id, pending.bytes);
                pending = null;
                used = 0;
            }
        }
    }
    append.reset = () => {
        pending = null;
        used = 0;
    };
    return append;
}
