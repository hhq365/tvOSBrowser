(() => {
    // tvOS WebKit can play native MP4 files but may lack Media Source Extensions.
    // Only bridge clear, on-demand MP4 in the official foreground embed. The
    // site still chooses the representations and fetches the data itself.
    if (
        window.MediaSource ||
        window.ManagedMediaSource ||
        window.WebKitMediaSource ||
        location.hash === '#tvbro-standard' ||
        location.origin !== 'https://www.youtube.com' ||
        !/^\/embed\/[\w-]{11}$/.test(location.pathname)
    )
        return;

    // Parse one unencrypted audio or video track. Accept partial and concatenated
    // ISO BMFF boxes. Emit owned bytes so later appends cannot overwrite them.
    function tvBroFragments(onInit, onMedia) {
        const maxBox = 64 * 1024 * 1024;
        let buffer = new Uint8Array(4096),
            length = 0,
            ftyp,
            track,
            moof,
            timing;
        const check = ok => {
            if (!ok) throw new Error('Invalid or unsupported fragmented MP4');
        };
        const u32 = (d, offset) => d.getUint32(offset);
        const u64 = (d, offset) => {
            const n = u32(d, offset) * 4294967296 + u32(d, offset + 4);
            check(Number.isSafeInteger(n));
            return n;
        };
        const tag = (d, i) => String.fromCharCode(d.getUint8(i), d.getUint8(i + 1), d.getUint8(i + 2), d.getUint8(i + 3));
        function box(d, i) {
            if (d.byteLength - i < 8) return;
            let size = u32(d, i),
                h = 8;
            if (size === 1) {
                if (d.byteLength - i < 16) return;
                size = u64(d, i + 8);
                h = 16;
            }
            check(size >= h && size <= maxBox);
            if (d.byteLength - i < size) return;
            const type = tag(d, i + 4);
            check(!['pssh', 'encv', 'enca', 'senc', 'sinf', 'saiz', 'saio'].includes(type));
            return { type, size, data: new DataView(d.buffer, d.byteOffset + i + h, size - h) };
        }
        function children(d, offset = 0) {
            const result = Object.create(null);
            for (let i = offset; i < d.byteLength; ) {
                const b = box(d, i);
                check(b && i < maxBox);
                (result[b.type] ||= []).push(b.data);
                i += b.size;
            }
            return result;
        }
        function one(parent, key) {
            check(parent[key]?.length === 1);
            return parent[key][0];
        }
        function initInfo(d) {
            const movie = children(d),
                trak = children(one(movie, 'trak'));
            const media = children(one(trak, 'mdia')),
                tkhd = one(trak, 'tkhd'),
                mdhd = one(media, 'mdhd');
            const kind = { soun: 'audio', vide: 'video' }[tag(one(media, 'hdlr'), 8)];
            const stbl = children(one(children(one(media, 'minf')), 'stbl'));
            children(one(stbl, 'stsd'), 8); // Reject protected sample entries.
            const timescale = u32(mdhd, mdhd.getUint8(0) ? 20 : 12);
            const trackID = u32(tkhd, tkhd.getUint8(0) ? 20 : 12);
            const trex = one(children(one(movie, 'mvex')), 'trex');
            check(kind && timescale && trackID && trackID === u32(trex, 4));
            return { kind, timescale, trackID, defaultDuration: u32(trex, 12) };
        }
        function mediaInfo(d) {
            const traf = children(one(children(d), 'traf'));
            const head = one(traf, 'tfhd'),
                dt = one(traf, 'tfdt'),
                flags = u32(head, 0);
            check(track && u32(head, 4) === track.trackID && dt.getUint8(0) <= 1 && traf.trun);
            const start = dt.getUint8(0) ? u64(dt, 4) : u32(dt, 4);
            const offset = 8 + (flags & 1 ? 8 : 0) + (flags & 2 ? 4 : 0);
            const perSample = flags & 8 ? u32(head, offset) : track.defaultDuration;
            let duration = 0;
            for (const run of traf.trun) {
                const f = u32(run, 0),
                    count = u32(run, 4);
                const first = 8 + (f & 1 ? 4 : 0) + (f & 4 ? 4 : 0);
                const step = [256, 512, 1024, 2048].filter(flag => f & flag).length * 4;
                check(first + count * step <= run.byteLength);
                if (f & 256) {
                    for (let n = 0; n < count; ++n) duration += u32(run, first + n * step);
                } else duration += count * perSample;
            }
            check(duration > 0 && Number.isSafeInteger(start + duration));
            return { start: start / track.timescale, duration: duration / track.timescale };
        }
        function join(a, b) {
            const bytes = new Uint8Array(a.length + b.length);
            bytes.set(a);
            bytes.set(b, a.length);
            return bytes;
        }
        return function append(input) {
            check(input instanceof Uint8Array && length + input.length <= 2 * maxBox);
            if (buffer.length < length + input.length) {
                const grown = new Uint8Array(Math.max(length + input.length, buffer.length * 2));
                grown.set(buffer.subarray(0, length));
                buffer = grown;
            }
            buffer.set(input, length);
            length += input.length;
            const d = new DataView(buffer.buffer, 0, length);
            let i = 0;
            for (let b; (b = box(d, i)); i += b.size) {
                const bytes = buffer.subarray(i, i + b.size);
                if (b.type === 'ftyp') {
                    check(!moof);
                    ftyp = bytes.slice();
                } else if (b.type === 'moov') {
                    check(!moof);
                    track = initInfo(b.data);
                    const { kind, timescale, trackID } = track;
                    onInit(ftyp ? join(ftyp, bytes) : bytes.slice(), { kind, timescale, trackID });
                    ftyp = null;
                } else if (b.type === 'moof') {
                    check(!moof);
                    timing = mediaInfo(b.data);
                    moof = bytes.slice();
                } else if (b.type === 'mdat') {
                    check(moof);
                    const fragment = join(moof, bytes);
                    moof = null;
                    onMedia(fragment, timing);
                }
            }
            if (i) buffer.copyWithin(0, i, length);
            length -= i;
            // Release large scratch allocations once the fragment has been emitted.
            if (buffer.length > 4 * 1024 * 1024 && length < 256 * 1024) {
                buffer = buffer.slice(0, Math.max(4096, length));
            }
        };
    }

    // Join unencrypted single-track fragments without rewriting sample data.
    // The returned Blob's timeBase is the absolute time of its local time zero.
    function tvBroMux(video, audio, start, duration) {
        const valid = ok => {
            if (!ok) throw new Error('Invalid fragmented MP4 window');
        };
        const view = bytes => new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
        const copy = bytes => new Uint8Array(bytes);
        function child(bytes, key, offset = 8) {
            const data = view(bytes);
            while (offset < bytes.length) {
                const n = data.getUint32(offset);
                valid(n >= 8 && offset + n <= bytes.length);
                if (String.fromCharCode(...bytes.subarray(offset + 4, offset + 8)) === key)
                    return bytes.subarray(offset, offset + n);
                offset += n;
            }
            throw new Error('Missing MP4 box ' + key);
        }
        function header(type, ...parts) {
            const bytes = new Uint8Array(8);
            view(bytes).setUint32(
                0,
                parts.reduce((n, p) => n + p.length, 8)
            );
            for (let i = 0; i < 4; i++) bytes[i + 4] = type.charCodeAt(i);
            return bytes;
        }
        function putTime(bytes, at, value) {
            valid(Number.isSafeInteger(value) && value >= 0);
            const d = view(bytes);
            if (bytes[8] === 1) {
                d.setUint32(at, Math.floor(value / 4294967296));
                at += 4;
            } else valid(value < 4294967296);
            d.setUint32(at, value);
        }
        const tracks = [video, audio].filter(t => t && t.parts.length);
        valid(tracks[0] === video);
        const entries = [];
        let timeBase = start,
            end = start;
        tracks.forEach((track, index) => {
            for (const part of track.parts) {
                timeBase = Math.min(timeBase, part.start);
                end = Math.max(end, part.start + part.duration);
                entries.push({ part, index });
            }
        });
        const movie = child(video.init, 'moov', 0);
        const mvhd = copy(child(movie, 'mvhd'));
        const movieScale = view(mvhd).getUint32(mvhd[8] ? 28 : 20);
        const span = Math.min(duration > 0 ? duration : Infinity, end) - timeBase;
        valid(span > 0 && movieScale > 0);
        const offsets = [];
        // All samples live in the fragments. AVFoundation adds non-zero header
        // durations to the fragment timeline, so keep the initial movie empty.
        putTime(mvhd, mvhd[8] ? 32 : 24, 0);
        view(mvhd).setUint32(mvhd.length - 4, tracks.length + 1);
        const traks = [],
            trexs = [],
            scales = [];
        tracks.forEach((track, i) => {
            const moov = child(track.init, 'moov', 0);
            const trak = copy(child(moov, 'trak')),
                tkhd = child(trak, 'tkhd');
            const mdhd = child(child(trak, 'mdia'), 'mdhd');
            const trex = copy(child(child(moov, 'mvex'), 'trex'));
            const scale = view(mdhd).getUint32(mdhd[8] ? 28 : 20);
            valid(scale > 0);
            view(tkhd).setUint32(tkhd[8] ? 28 : 20, i + 1);
            view(trex).setUint32(12, i + 1);
            putTime(tkhd, tkhd[8] ? 36 : 28, 0);
            putTime(mdhd, mdhd[8] ? 32 : 24, 0);
            // AVFoundation normalizes each track's first tfdt independently.
            // An empty edit preserves the relative start of the later track.
            const origin = track.parts.reduce((n, p) => Math.min(n, p.start), Infinity);
            offsets.push(origin);
            const items = [tkhd],
                ticks = Math.round((origin - timeBase) * movieScale);
            if (ticks > 0) {
                valid(ticks < 4294967296);
                const list = new Uint8Array(32),
                    dv = view(list);
                dv.setUint32(4, 2);
                dv.setUint32(8, ticks);
                dv.setInt32(12, -1);
                dv.setUint32(16, 65536);
                dv.setUint32(28, 65536);
                const elst = header('elst', list);
                items.push(header('edts', elst, list), elst, list);
            }
            items.push(child(trak, 'mdia'));
            traks.push(header('trak', ...items), ...items);
            trexs.push(trex);
            scales.push(scale);
        });
        const fields = [mvhd, ...traks, header('mvex', ...trexs), ...trexs];
        const chunks = [child(video.init, 'ftyp', 0), header('moov', ...fields), ...fields];
        let position = chunks.reduce((n, b) => n + b.length, 0);
        entries.sort((a, b) => a.part.start - b.part.start || a.index - b.index);
        entries.forEach(({ part, index }, sequence) => {
            const bytes = part.bytes;
            const moof = copy(child(bytes, 'moof', 0));
            const traf = child(moof, 'traf'),
                head = child(traf, 'tfhd');
            const dt = child(traf, 'tfdt');
            view(child(moof, 'mfhd')).setUint32(12, sequence + 1);
            view(head).setUint32(12, index + 1);
            if (head[11] & 1) {
                // An explicit base_data_offset pointed to the original moof.
                view(head).setUint32(16, Math.floor(position / 4294967296));
                view(head).setUint32(20, position);
            }
            putTime(dt, 12, Math.round((part.start - offsets[index]) * scales[index]));
            chunks.push(moof, bytes.subarray(moof.length));
            position += bytes.length;
        });
        const blob = new Blob(chunks, { type: 'video/mp4' });
        Object.defineProperty(blob, 'timeBase', { value: timeBase });
        return blob;
    }

    // A codec name alone is insufficient. Test the exact profile and level
    // requested by the site with the decoder that will play the combined Blob.
    const probe = document.createElement('video');
    const avcOnly = location.hash === '#tvbro-avc';
    const advanced = /^(?:vp09|av01|hvc1|hev1)(?:\.|$)/i;
    function mp4Type(type) {
        if (typeof type !== 'string') return null;
        const match = /^(video|audio)\/mp4\s*(?:;\s*codecs\s*=\s*(?:"([^"]+)"|([\w.-]+)))?$/i.exec(type.trim());
        if (!match) return null;
        const kind = match[1].toLowerCase();
        const codec = (match[2] || match[3] || '').trim();
        if (codec) {
            // Each SourceBuffer holds one track. In particular an AAC token
            // must not cause a second, unsupported codec to be accepted.
            if (!/^[\w-]+(?:\.[\w-]+)*$/.test(codec)) return null;
            if (kind === 'audio') {
                if (!/^mp4a(?:\.40(?:\.\d+)?)?$/i.test(codec)) return null;
            } else if (!/^avc[13](?:\.|$)/i.test(codec) && (avcOnly || !advanced.test(codec))) return null;
        }
        const support = probe.canPlayType(type);
        if (!support || (advanced.test(codec) && support !== 'probably')) return null;
        return { kind, codec };
    }

    let failed = false;
    function fallback(source) {
        if (failed) return;
        failed = true;
        // Keep the H.264 quality choices if an advertised decoder fails at
        // runtime. A fragment makes each retry one-shot and local to this view.
        const retryAVC = !avcOnly && source?.sourceBuffers.some(b => advanced.test(b.codec));
        history.replaceState(history.state, '', retryAVC ? '#tvbro-avc' : '#tvbro-standard');
        location.reload();
    }

    const media = HTMLMediaElement.prototype;
    const native = Object.getOwnPropertyDescriptors(media);
    const create = URL.createObjectURL.bind(URL),
        revoke = URL.revokeObjectURL.bind(URL);
    const sources = new Map(),
        attached = new WeakMap();
    const previous = new WeakMap();
    function remember(v) {
        const id = document.querySelector('#movie_player')?.getVideoData?.()?.video_id;
        if (id && !v.ended && !v.closest('.ad-showing'))
            previous.set(v, { id, time: v.currentTime, when: performance.now() });
        else previous.delete(v);
    }
    const event = (target, name) => target.dispatchEvent(new Event(name));
    function ranges(items) {
        return { length: items.length, start: i => items[i][0], end: i => items[i][1] };
    }
    class SourceBuffer extends EventTarget {
        constructor(source, type) {
            super();
            this.source = source;
            this.updating = false;
            this.mode = 'segments';
            this.timestampOffset = this.appendWindowStart = 0;
            this.appendWindowEnd = Infinity;
            this.parts = [];
            this.changeType(type);
        }
        reset() {
            this.parse = tvBroFragments(
                (init, track) => {
                    if (track.kind !== this.kind) throw new Error('MP4 track type changed');
                    this.init = init;
                },
                (bytes, { start, duration }) => {
                    start += this.timestampOffset;
                    const end = start + duration;
                    if (end <= this.appendWindowStart || start >= this.appendWindowEnd) return;
                    this.parts = this.parts.filter(p => Math.abs(p.start - start) > 0.001);
                    this.parts.push({ start, duration, end, bytes, init: this.init });
                    this.parts.sort((a, b) => a.start - b.start);
                    this.source.trimBuffers();
                    this.source.schedule();
                }
            );
        }
        get buffered() {
            const merged = [];
            for (const p of this.parts) {
                const last = merged[merged.length - 1];
                if (last && last[1] + 0.05 >= p.start) last[1] = Math.max(last[1], p.end);
                else merged.push([p.start, p.end]);
            }
            return ranges(merged);
        }
        changeType(type) {
            const info = mp4Type(type);
            if (!info || (this.kind && this.kind !== info.kind)) {
                throw new DOMException('Unsupported MP4 track', 'NotSupportedError');
            }
            this.kind = info.kind;
            this.codec = info.codec;
            this.reset();
        }
        finish() {
            this.updating = true;
            this.updateTimer = setTimeout(() => {
                if (!this.updating) return;
                this.updating = false;
                event(this, 'update');
                event(this, 'updateend');
            });
        }
        appendBuffer(data) {
            try {
                this.parse(
                    ArrayBuffer.isView(data)
                        ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength)
                        : new Uint8Array(data)
                );
            } catch {
                fallback(this.source);
            }
            this.finish();
        }
        abort() {
            clearTimeout(this.updateTimer);
            this.updating = false;
            this.reset();
        }
        close() {
            clearTimeout(this.updateTimer);
            this.parts = [];
            this.init = this.parse = null;
        }
        remove(start, end) {
            this.parts = this.parts.filter(p => p.start < start || p.start >= end);
            this.finish();
        }
    }
    class MediaSource extends EventTarget {
        static isTypeSupported(type) {
            return !!mp4Type(type);
        }
        constructor() {
            super();
            this.readyState = 'closed';
            this.duration = NaN;
            this.sourceBuffers = [];
            this.activeSourceBuffers = this.sourceBuffers;
            this.base = 0;
            this.until = 0;
        }
        addSourceBuffer(type) {
            const s = new SourceBuffer(this, type);
            this.sourceBuffers.push(s);
            return s;
        }
        removeSourceBuffer(s) {
            const i = this.sourceBuffers.indexOf(s);
            if (i < 0) return;
            this.sourceBuffers.splice(i, 1);
            s.close();
        }
        endOfStream() {
            this.readyState = 'ended';
            setTimeout(() => event(this, 'sourceended'));
        }
        schedule() {
            if (this.timer || !this.video) return;
            this.timer = setTimeout(() => {
                this.timer = 0;
                this.render();
            }, 450);
        }
        trimBuffers() {
            // A fixed number of seconds can exceed the entire budget at UHD
            // bitrates. Evict old data first, then the most distant future
            // fragments. Never drop the fragment currently being decoded.
            const now = this.video?.currentTime || 0;
            const buffers = this.sourceBuffers;
            let size = 0;
            for (const b of buffers) {
                b.parts = b.parts.filter(p => p.end >= now - 20 && p.start <= now + 90);
                for (const p of b.parts) size += p.bytes.length;
            }
            while (size > 64 * 1024 * 1024) {
                const past = buffers
                    .filter(b => b.parts[0]?.end <= now)
                    .sort((a, b) => a.parts[0].end - b.parts[0].end)[0];
                if (past) {
                    size -= past.parts.shift().bytes.length;
                    continue;
                }
                const future = buffers
                    .filter(b => b.parts[b.parts.length - 1]?.start > now + 0.04)
                    .sort((a, b) => b.parts[b.parts.length - 1].start - a.parts[a.parts.length - 1].start)[0];
                if (!future) return fallback(this);
                size -= future.parts.pop().bytes.length;
            }
        }
        get buffered() {
            // A time range is playable only when both tracks cover it.
            const a = this.sourceBuffers.find(s => s.kind === 'audio')?.buffered;
            const v = this.sourceBuffers.find(s => s.kind === 'video')?.buffered;
            if (!a || !v) return ranges([]);
            const both = [];
            let i = 0,
                j = 0;
            while (i < a.length && j < v.length) {
                const start = Math.max(a.start(i), v.start(j)),
                    end = Math.min(a.end(i), v.end(j));
                if (end > start) both.push([start, end]);
                if (a.end(i) <= v.end(j)) i++;
                else j++;
            }
            return ranges(both);
        }
        partAt(buffer, time) {
            if (!buffer) return;
            let i = buffer.parts.findIndex(p => p.start <= time + 0.04 && p.end > time + 0.001);
            if (i < 0) return;
            const init = buffer.parts[i].init,
                parts = [buffer.parts[i]];
            let bytes = parts[0].bytes.length;
            while (++i < buffer.parts.length) {
                const next = buffer.parts[i];
                if (next.start > parts[parts.length - 1].end + 0.05 || next.init !== init) break;
                // Allow at least one more fragment so playback can cross a boundary.
                if (parts.length >= 2 && bytes + next.bytes.length > 28 * 1024 * 1024) break;
                parts.push(next);
                bytes += next.bytes.length;
            }
            return { init, parts, end: parts[parts.length - 1].end };
        }
        // A Blob has a finite duration. Do not let the end of a temporary
        // playback window reach YouTube as the end of the entire video.
        hasMore() {
            return !Number.isFinite(this.duration) || this.until < this.duration - 0.15;
        }
        hold(time) {
            const v = this.video;
            this.pending = time;
            if (!v.paused || v.ended) this.playPending = true;
            this.holding = true;
            if (!native.paused.get.call(v)) native.pause.value.call(v);
            this.waitForData();
        }
        waitForData() {
            if (!this.watchdog) this.watchdog = setTimeout(() => fallback(this), 25000);
        }
        render() {
            const v = this.video;
            if (!v || this.loading || failed) return;
            if (this.duration === Infinity) return fallback();
            const time = this.pending ?? v.currentTime;
            if (this.url && this.pending == null && time < this.until - 0.6) return;
            const video = this.partAt(
                this.sourceBuffers.find(s => s.kind === 'video'),
                time
            );
            const audio = this.partAt(
                this.sourceBuffers.find(s => s.kind === 'audio'),
                time
            );
            const end = Math.min(video?.end || 0, audio?.end || 0);
            if (!video || !audio || (this.url && this.pending == null && end <= this.until + 0.05)) {
                if (this.url && this.hasMore() && this.pending == null && time >= this.until - 0.1) {
                    this.hold(this.until);
                    this.schedule();
                }
                return;
            }
            const start = video.parts[0].start;
            // The two tracks often use different segment lengths.
            video.parts = video.parts.filter(p => p.start < end);
            audio.parts = audio.parts.filter(p => p.start < end);
            let blob;
            try {
                blob = tvBroMux(video, audio, start, this.duration);
            } catch {
                return fallback(this);
            }
            const url = create(blob);
            this.playPending = !v.paused || this.playPending;
            if (this.url) revoke(this.url);
            this.url = url;
            this.from = Math.max(video.parts[0].start, audio.parts[0].start);
            this.base = blob.timeBase;
            this.until = end;
            this.pending = time;
            this.loading = true;
            this.holding = false;
            this.waitForData();
            v.addEventListener(
                'loadedmetadata',
                () => {
                    if (attached.get(v) !== this) return;
                    this.loading = false;
                    if (this.pending < this.from - 0.05 || this.pending >= this.until) {
                        this.schedule();
                        return;
                    }
                    clearTimeout(this.watchdog);
                    this.watchdog = 0;
                    const offset = this.pending - this.base;
                    this.pending = null;
                    if (offset > 0) native.currentTime.set.call(v, offset);
                    if (this.playPending) native.play.value.call(v).catch(() => {});
                    this.playPending = false;
                },
                { once: true }
            );
            native.src.set.call(v, url);
        }
        seek(t) {
            if (!this.loading && this.url && t >= this.from && t < this.until) {
                this.pending = null;
                this.holding = false;
                clearTimeout(this.watchdog);
                this.watchdog = 0;
                native.currentTime.set.call(this.video, t - this.base);
                if (this.playPending) native.play.value.call(this.video).catch(() => {});
                this.playPending = false;
            } else {
                this.hold(t);
                event(this.video, 'seeking');
                this.schedule();
            }
        }
    }
    URL.createObjectURL = function (x) {
        if (!(x instanceof MediaSource)) return create(x);
        const url = create(new Blob([]));
        sources.set(url, x);
        return url;
    };
    URL.revokeObjectURL = function (url) {
        sources.delete(url);
        return revoke(url);
    };
    function detach(v) {
        const x = attached.get(v);
        if (!x) return;
        remember(v);
        attached.delete(v);
        x.video = null;
        if (x.url) revoke(x.url);
        sources.delete(x.src);
        for (const b of x.sourceBuffers) b.close();
        x.sourceBuffers.length = 0;
        clearTimeout(x.timer);
        clearTimeout(x.watchdog);
        x.readyState = 'closed';
        setTimeout(() => event(x, 'sourceclose'));
    }
    function attach(v, val) {
        const x = sources.get(val);
        detach(v);
        if (!x) return false;
        // A quality switch creates a new MediaSource on the same video element.
        // Keep its absolute time until a new window replaces the previous one.
        const last = previous.get(v);
        previous.delete(v);
        if (
            last &&
            performance.now() - last.when < 1500 &&
            !v.closest('.ad-showing') &&
            last.id === document.querySelector('#movie_player')?.getVideoData?.()?.video_id
        ) {
            x.pending = last.time;
        }
        x.video = v;
        x.src = val;
        attached.set(v, x);
        if (x.pending != null) x.hold(x.pending);
        setTimeout(() => {
            if (x.video) {
                x.readyState = 'open';
                event(x, 'sourceopen');
            }
        });
        return true;
    }
    for (const [key, read] of Object.entries({
        src: x => x.src,
        currentSrc: x => x.src,
        duration: x => x.duration,
        buffered: x => x.buffered,
        seekable: x => ranges(x.duration > 0 ? [[0, x.duration]] : []),
        paused: (x, v) => (x.holding ? !x.playPending : native.paused.get.call(v)),
        currentTime: (x, v) => x.pending ?? x.base + native.currentTime.get.call(v)
    })) {
        const desc = {
            ...native[key],
            get() {
                const x = attached.get(this);
                return x ? read(x, this) : native[key].get.call(this);
            }
        };
        if (key === 'src')
            desc.set = function (val) {
                if (!attach(this, val)) native.src.set.call(this, val);
            };
        if (key === 'currentTime')
            desc.set = function (t) {
                const x = attached.get(this);
                if (x) x.seek(t);
                else native.currentTime.set.call(this, t);
            };
        Object.defineProperty(media, key, desc);
    }
    const remove = media.removeAttribute,
        set = media.setAttribute;
    media.removeAttribute = function (k) {
        if (k === 'src') detach(this);
        return remove.call(this, k);
    };
    media.setAttribute = function (k, val) {
        if (k !== 'src' || !attach(this, val)) return set.call(this, k, val);
    };
    media.play = function () {
        const x = attached.get(this);
        if (x && (!x.url || x.loading || x.holding)) {
            x.playPending = true;
            x.waitForData();
            if (x.holding) return Promise.resolve();
        }
        return native.play.value.call(this);
    };
    media.pause = function () {
        const x = attached.get(this);
        if (x) x.playPending = false;
        return native.pause.value.call(this);
    };
    for (const name of ['timeupdate', 'ended', 'error', 'pause']) {
        document.addEventListener(
            name,
            e => {
                const v = e.target,
                    x = attached.get(v);
                if (!x) return;
                if (name === 'pause' && x.holding && x.playPending) {
                    e.stopImmediatePropagation();
                    return;
                }
                if (name === 'ended' && x.url && x.hasMore()) {
                    e.stopImmediatePropagation();
                    x.hold(x.pending ?? x.until);
                    x.schedule();
                    return;
                }
                if (name === 'error' && x.url) return fallback(x);
                if (name === 'timeupdate') {
                    if (x.url && x.pending == null && v.currentTime >= x.until - 0.6) x.render();
                    return;
                }
            },
            true
        );
    }
    window.MediaSource = MediaSource;
    window.SourceBuffer = SourceBuffer;
})();
