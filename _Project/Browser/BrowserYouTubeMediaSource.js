(() => {
    // tvOS WebKit can play native MP4 files but may lack Media Source Extensions.
    // The native host opts in a browsing tab separately from a foreground
    // embed. The site still chooses the representations and fetches the data.
    const watch = typeof tvBroWatch !== 'undefined' && tvBroWatch === true;
    const listPath = /^\/(?:$|results$|playlist$|feed(?:\/|$)|@|channel\/|c\/|user\/)/;
    function videoID() {
        if (!watch) return location.pathname.slice('/embed/'.length);
        if (location.pathname !== '/watch') return;
        const url = new URL(location.href), ids = url.searchParams.getAll('v');
        if (!url.username && !url.password && ids.length === 1 && /^[\w-]{11}$/.test(ids[0])) return ids[0];
    }
    if (location.origin !== 'https://www.youtube.com' ||
        (watch ? !videoID() && !listPath.test(location.pathname) : !/^\/embed\/[\w-]{11}$/.test(location.pathname)))
        return;

    // Inspect player metadata once, even on systems with native MediaSource.
    // A prefetch on a list can become the next watch page without a reload.
    const ads = window[Symbol.for('com.hhq365.tvbro.youtubeAds')];
    let rankTracks;
    function inspect(value) {
        const player = value?.streamingData ? value : value?.playerResponse ??
            value?.endpoint?.watchEndpoint?.unserializedPrefetchData?.playerResponse;
        if (player?.streamingData) {
            try {
                ads?.filter(player);
                rankTracks?.(player);
            } catch {
                // Never prevent playback on unexpected page data or a failed capability probe.
            }
        }
        return value;
    }
    const parse = JSON.parse;
    JSON.parse = function (text, reviver) {
        const value = parse.apply(this, arguments);
        return typeof reviver === 'function' ? value : inspect(value);
    };
    // Direct desktop loads can assign the first response as an inline literal.
    if (watch && videoID() && !('ytInitialPlayerResponse' in window)) {
        Object.defineProperty(window, 'ytInitialPlayerResponse', {
            configurable: true,
            set(value) {
                Object.defineProperty(window, 'ytInitialPlayerResponse', {
                    configurable: true, enumerable: true, writable: true, value
                });
                inspect(value);
            }
        });
    }
    if (window.MediaSource || window.ManagedMediaSource || window.WebKitMediaSource ||
        (!watch && location.hash === '#tvbro-standard')) return;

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
    const allowAV1 = false;
    const avcOnly = !watch && location.hash === '#tvbro-avc';
    const useAV1 = allowAV1 && !avcOnly && (watch || location.hash !== '#tvbro-vp9');
    const advanced = /^(?:vp09|av01|hvc1|hev1)(?:\.|$)/i;
    const isVP9 = codec => /^vp09\./i.test(codec);
    // A VP9 resolution switch can change the level while keeping the same
    // SDR profile. Publish a new initialization map on the same playlist.
    const compatibleCodecs = (a, b) => a === b || (isVP9(a) && isVP9(b));
    const hlsHandler = window.webkit?.messageHandlers?.tvBroHLS;
    const canStream = !!hlsHandler && !!probe.canPlayType('application/vnd.apple.mpegurl');
    function playable(codec) {
        return probe.canPlayType('video/mp4; codecs="' + codec + '"') === 'probably';
    }
    function canUseVP9(codec = 'vp09.00.31.08') {
        // tvOS may accept VP9 in a native HLS rendition but reject the
        // very same samples in a WebM file or a muxed MP4 Blob.
        return !avcOnly && canStream && playable(codec);
    }
    function withinVideoLimits(values) {
        // Bound capability reports to UHD60 and leave room for AAC in
        // the 64 MiB buffer at ten seconds of lookahead.
        const limits = { width: 3840, height: 3840, framerate: 60, bitrate: 50000000 };
        for (const [key, value] of Object.entries(values)) {
            if (!Number.isFinite(value) || value <= 0 || value > limits[key] ||
                (key !== 'framerate' && !Number.isInteger(value))) return false;
        }
        // Allow a portrait frame with the same pixel budget as UHD.
        return !(values.width && values.height && values.width * values.height > 3840 * 2160);
    }
    function supportsVideoHints(hints) {
        const values = Object.create(null);
        for (const hint of hints.split(';')) {
            const match = /^\s*(width|height|framerate|bitrate)\s*=\s*(\d+(?:\.\d+)?)\s*$/i.exec(hint);
            if (!match) return false;
            const key = match[1].toLowerCase();
            if (key in values) return false;
            values[key] = Number(match[2]);
        }
        return withinVideoLimits(values);
    }
    function trackType(type) {
        if (typeof type !== 'string') return null;
        const match = /^(video|audio)\/(mp4|webm)\s*(?:;\s*codecs\s*=\s*(?:"([^"]+)"|([\w.-]+))(?:\s*;(.*))?)?$/i.exec(type.trim());
        if (!match) return null;
        const kind = match[1].toLowerCase(), webm = match[2].toLowerCase() === 'webm';
        const codec = (match[3] || match[4] || '').trim();
        if (match[5] !== undefined && (kind !== 'video' || !codec || avcOnly || !supportsVideoHints(match[5]) ||
            !((useAV1 && playable('av01.0.09M.08')) || canUseVP9()))) return null;

        if (webm || /^vp09(?:\.|$)/i.test(codec)) {
            if (kind !== 'video' || (webm && typeof tvBroVP9 !== 'function')) return null;
            // The response normally says "vp9". The actual buffer also
            // carries level, chroma and colour metadata. Accept SDR 4:2:0.
            const generic = webm && /^vp9(?:\.0)?$/i.test(codec);
            const vp9 = /^(vp09\.00\.(?:1[01]|2[01]|3[01]|4[01]|5[01])\.08)(?:\.0[01]\.0[126]\.0[126]\.0[126]\.0[01])?$/i.exec(codec);
            if ((!generic && !vp9) || !canUseVP9(vp9?.[1])) return null;
            return { kind, webm, codec: vp9?.[1].toLowerCase() || 'vp09.00.31.08', generic };
        }
        if (codec) {
            if (!/^[\w-]+(?:\.[\w-]+)*$/.test(codec)) return null;
            if (kind === 'audio') {
                if (!/^mp4a(?:\.40(?:\.\d+)?)?$/i.test(codec)) return null;
            } else if (!/^avc[13](?:\.|$)/i.test(codec) && (avcOnly || !advanced.test(codec))) return null;
            if (!useAV1 && /^av01(?:\.|$)/i.test(codec)) return null;
        }
        const support = probe.canPlayType(codec ? kind + '/mp4; codecs="' + codec + '"' : type);
        if (!support || (advanced.test(codec) && support !== 'probably')) return null;
        return { kind, codec };
    }

    // YouTube often builds the entire menu from one codec. Prefer the
    // ladder reaching the highest resolution, then break ties by codec.
    // Never delete the lower rungs of a higher-resolution ladder.
    let preferredCodec, hasVP9 = false;
    function preferTracks(player) {
        const details = player?.videoDetails, data = player?.streamingData;
        if (!details?.videoId || details.videoId !== videoID() || details.isLive || details.isLiveContent ||
            player.playabilityStatus?.status !== 'OK' || data?.licenseInfos || !Array.isArray(data?.adaptiveFormats))
            return;
        const tracks = new Map(), best = new Map(), unsupported = new Set();
        const higher = (a, b) => !b || a.pixels > b.pixels ||
            (a.pixels === b.pixels && (a.fps > b.fps || (a.fps === b.fps && a.rank > b.rank)));
        let winner, vp9 = false;
        for (const format of data.adaptiveFormats) {
            if (!Number.isSafeInteger(format?.itag) || format.itag <= 0 || format.drmFamilies || format.drmTrackType)
                continue;
            if (!data.serverAbrStreamingUrl && !format.url && !format.signatureCipher && !format.cipher) continue;
            const { width, height, fps, bitrate, quality, qualityLabel, projectionType, colorInfo } = format;
            if (!withinVideoLimits({ width, height, framerate: fps, bitrate })) continue;
            const info = trackType(format.mimeType);
            if (!info || info.kind !== 'video') continue;
            const { codec } = info;
            const rank = /^av01\./i.test(codec) ? 3 : isVP9(codec) ? 2 : /^avc[13]\./i.test(codec) ? 1 : 0;
            if (!rank) continue;
            const transfer = colorInfo?.transferCharacteristics || 'COLOR_TRANSFER_CHARACTERISTICS_BT709';
            if (rank === 2) {
                // A generic "vp9" label alone does not establish that this
                // rendition is compatible. Keep HDR and unavailable levels
                // out of the menu when a playable alternative exists.
                if (/SMPTE2084|ARIB_STD_B67/.test(transfer) || /HDR/i.test(qualityLabel) ||
                    (info.generic && !canUseVP9('vp09.00.' + tvBroVP9Level(width, height, fps) + '.08'))) {
                    unsupported.add(format);
                    continue;
                }
                vp9 = true;
            }
            const group = JSON.stringify([projectionType, transfer, /premium/i.test(qualityLabel)]);
            const key = JSON.stringify([group, width, height, fps, quality, qualityLabel]);
            const track = { group, key, rank, pixels: width * height, fps, codec };
            tracks.set(format, track);
            if (higher(track, winner)) winner = track;
            if (higher(track, best.get(group))) best.set(group, track);
        }
        if (!winner) return;
        const primaryKeys = new Set();
        for (const { group, rank, key } of tracks.values()) {
            if (rank === best.get(group).rank) primaryKeys.add(key);
        }
        const formats = data.adaptiveFormats.filter(format => {
            const track = tracks.get(format);
            if (!track) return !unsupported.has(format);
            const primary = best.get(track.group).rank;
            // Remove a lower ceiling that would take precedence over the
            // highest-quality family, and only exact duplicates below it.
            return track.rank === primary || (track.rank < primary && !primaryKeys.has(track.key));
        });
        if (winner.rank > 1) {
            preferredCodec = winner.codec;
            hasVP9 = vp9;
        }
        if (formats.length !== data.adaptiveFormats.length) data.adaptiveFormats = formats;
    }
    if (!avcOnly) rankTracks = preferTracks;

    // A single local HLS URL follows the two clear tracks already fetched by
    // YouTube. Keep the page's MediaSource, timeline and quality controls.
    // There is no second download and no rewriting of encoded samples.
    const hlsLookahead = 10;
    // A 1080p60 Blob can take over two seconds to seek to the overlap.
    // Budget time for both the seek and the muted decoder to start playing.
    const mp4Lookahead = 6;
    const recoveryTimeout = 25000;
    // The loopback server has a separate 72 MiB store. Leave room for
    // the three playlists, even when the page has evicted older media.
    const hlsMediaBudget = 70 * 1024 * 1024;
    class HLSStream {
        constructor(source, video, audio, target, time) {
            this.source = source;
            this.mediaBytes = 0;
            this.id = crypto.getRandomValues(new Uint32Array(4)).join('');
            this.tracks = [video, audio].map((part, index) => {
                const kind = index ? 'audio' : 'video';
                const buffer = source.sourceBuffers.find(b => b.kind === kind);
                const first = part.parts[0];
                return {
                    buffer, codec: first.codec || buffer.codec, kind, start: first.start,
                    end: first.start, entries: [], index: 0, target
                };
            });
            // WebKit measures HLS time from the first video fragment. If
            // audio begins later, that gap is already on the native timeline.
            // Adding it again here replays speech at a decoder handoff.
            this.base = this.tracks[0].start;
            this.from = Math.max(this.base, this.tracks[1].start);
            this.prerollEnd = Math.max(time, this.from) + Math.max(6, 2 * target);
        }
        async post(op, fields) {
            if (this.closed) throw new Error('Detached HLS stream');
            const message = { op, id: this.id, ...fields };
            if (watch) message.videoID = this.source.videoID;
            return hlsHandler.postMessage(message);
        }
        put(name, bytes) {
            let data;
            if (typeof bytes === 'string') data = btoa(bytes);
            else {
                if (bytes.length > 16 * 1024 * 1024) throw new Error('Oversized HLS fragment');
                if (bytes.toBase64) data = bytes.toBase64();
                else {
                    const chunks = [];
                    for (let i = 0; i < bytes.length; i += 24576)
                        chunks.push(String.fromCharCode(...bytes.subarray(i, i + 24576)));
                    data = btoa(chunks.join(''));
                }
            }
            return this.post('put', { name, data });
        }
        configurePlayer(player) {
            // The local playlist is cross-origin. Use the CORS grant for
            // YouTube already sent by the loopback server. Some embeds reject
            // a no-cors media request before WebKit can read the playlist.
            if (!player.hasAttribute('crossorigin')) {
                player.crossOrigin = 'anonymous';
                this.corsPlayer = player;
            }
        }
        close() {
            if (this.closed) return;
            clearInterval(this.timer);
            if (this.corsPlayer?.getAttribute('crossorigin') === 'anonymous')
                this.corsPlayer.removeAttribute('crossorigin');
            this.corsPlayer = null;
            this.post('close').catch(() => {});
            this.closed = true;
        }
        covers(buffer, part) {
            const track = this.tracks.find(t => t.buffer === buffer);
            return track && part.start < (track.pendingEnd ?? track.end) - 0.001 &&
                part.end > Math.max(track.start, this.source.video.currentTime + 0.05);
        }
        // Reserve space before awaiting either track's IPC. A full cache
        // should delay future data, never tear down a playing decoder.
        async appendTrack(track, now) {
            const { buffer, kind, entries, target } = track;
            for (const part of buffer.parts) {
                if (part.end <= track.end + 0.001) continue;
                if (part.start > track.end + 0.05 || part.start > now + 40) break;
                if (part.start < track.end - 0.05 ||
                    Math.round(part.duration) > target || !compatibleCodecs(part.codec || buffer.codec, track.codec))
                    throw new Error('HLS representation changed');
                const newMap = track.init !== part.init;
                const bytes = part.bytes.length;
                const needed = bytes + (newMap ? part.init.length : 0);
                if (this.mediaBytes + needed > hlsMediaBudget) return false;
                this.mediaBytes += needed;
                track.pendingEnd = part.end;
                if (newMap) {
                    track.map = kind + track.index + '.mp4';
                    await this.put(track.map, part.init);
                    track.init = part.init;
                }
                const name = kind[0] + track.index + '.m4s';
                await this.put(name, part.bytes);
                entries.push({ name, bytes, map: track.map, mapBytes: part.init.length,
                    start: part.start, end: part.end, duration: part.duration });
                track.index++;
                track.end = part.end;
                track.pendingEnd = null;
                // Start promptly even if YouTube supplied a large initial batch.
                if (!this.url && part.end >= this.prerollEnd) break;
            }
            if (!entries.length) throw new Error('No HLS data');
            return true;
        }
        async writePlaylist(track, now, pressure, ended) {
            const { kind, entries, target } = track;
            const removed = [];
            let released = 0;
            const cutoff = pressure ? now : now - 20;
            while (entries.length > (pressure ? 1 : 4) && entries[0].end <= cutoff) {
                const old = entries.shift();
                removed.push(old.name);
                released += old.bytes;
                if (entries[0].map !== old.map) {
                    removed.push(old.map);
                    released += old.mapBytes;
                }
            }
            if (track.published === track.index && track.ended === ended && !removed.length) return;
            track.start = entries[0].start;
            this.from = Math.max(this.from, track.start);
            const lines = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-TARGETDURATION:' + target,
                '#EXT-X-MEDIA-SEQUENCE:' + (track.index - entries.length),
                '#EXT-X-START:TIME-OFFSET=0,PRECISE=YES'];
            let map;
            for (const part of entries) {
                if (map !== part.map) {
                    map = part.map;
                    lines.push('#EXT-X-MAP:URI="' + map + '"');
                }
                lines.push('#EXTINF:' + part.duration.toFixed(6) + ',', part.name);
            }
            if (ended) lines.push('#EXT-X-ENDLIST');
            await this.put(kind + '.m3u8', lines.join('\n') + '\n');
            track.published = track.index;
            track.ended = ended;
            // Stop advertising old resources before deleting them. Reuse
            // the space only after the server confirms the removal.
            if (removed.length) await this.post('remove', { names: removed });
            this.mediaBytes -= released;
        }
        atEnd(track) {
            const { duration, readyState } = this.source;
            const parts = track.buffer.parts, last = parts[parts.length - 1];
            // Rounding tolerance must never swallow a real last fragment.
            // An evicted tail can also be restored after endOfStream().
            if (last && last.end > track.end + 0.001) return false;
            if (duration > 0) return track.end >= duration - (readyState === 'ended' ? 0.15 : 0.08);
            return readyState === 'ended' && !!last;
        }
        async publish() {
            // Leave both final playlists and their files unchanged on timer ticks.
            if (this.tracks.every(t => t.ended && this.atEnd(t))) return;
            const source = this.source, now = source.video.currentTime;
            for (let pass = 0; pass < 2; pass++) {
                const fits = await Promise.all(this.tracks.map(t => this.appendTrack(t, now)));
                if (this.closed) return;
                const pressure = fits.includes(false);
                const ended = !pressure && this.tracks.every(t => this.atEnd(t));
                const before = this.mediaBytes;
                // A seek back may have happened while the bridge was busy.
                const safeTime = Math.min(now, source.video.currentTime);
                await Promise.all(this.tracks.map(t => this.writePlaylist(t, safeTime, pressure, ended)));
                // Retry immediately after making space. If the playhead
                // hasn't passed a fragment yet, the monitor will try later.
                if (this.closed || !pressure || this.mediaBytes >= before) break;
            }
        }
        async update() {
            if (this.busy || this.closed) return;
            this.busy = true;
            const source = this.source;
            try {
                if (!this.url) {
                    const root = await this.post('open');
                    const [v, a] = this.tracks;
                    await this.publish();
                    const codecs = v.codec && a.codec ? ',CODECS="' + v.codec + ',' + a.codec + '"' : '';
                    await this.put('index.m3u8', '#EXTM3U\n#EXT-X-VERSION:7\n' +
                        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Audio",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"\n' +
                        '#EXT-X-STREAM-INF:BANDWIDTH=8000000,AUDIO="aac"' + codecs + '\nvideo.m3u8\n');
                    if (this.closed) return;
                    this.url = root + 'index.m3u8';
                    const playback = { url: this.url, base: this.base, from: this.from, until: Math.min(v.end, a.end) };
                    if (source.warming === this) {
                        source.warming = null;
                        if (!source.canOverlap() || source.until - source.video.currentTime < 0.6) {
                            this.close();
                            return;
                        }
                        source.prepare({ ...playback, stream: this }, this.cue);
                        return;
                    }
                    source.loadWindow(playback);
                }
                await this.publish();
                if (!this.closed) source.until = Math.min(...this.tracks.map(t => t.end));
            } catch {
                this.fail();
            } finally {
                this.busy = false;
            }
        }
        monitor() {
            const source = this.source;
            let last = source.video.currentTime, changed = performance.now();
            this.timer = setInterval(() => {
                const v = source.video;
                if (!v.isConnected) return detach(v);
                const now = v.currentTime, stamp = performance.now();
                if (Math.abs(now - last) > 0.03 || (v.paused && !source.loading && this.url)) {
                    changed = stamp;
                    last = now;
                }
                // If both tracks are back but the system still waits for a
                // live refresh, resume from the already-buffered MP4 data.
                // Don't churn through players when neither has usable data.
                const idle = stamp - changed;
                // Decoding up to a seek target isn't time spent stalled there.
                // Keep the longer watchdogs independent of repeated seek events.
                const waiting = stamp - Math.max(changed, this.seekedAt || 0);
                const ahead = source.until - now;
                if ((waiting > 1900 && ahead > 1 && v.readyState < 3 && !v.seeking) ||
                    (idle > 6000 && (source.loading || !this.url || ahead > 0.25)) || idle > 22000)
                    return this.fail(true);
                this.update();
            }, 1000);
            this.update();
        }
        fail(stalled = false) {
            if (this.closed) return;
            const source = this.source;
            // VP9 has no working Blob decoder. A failed HLS window must
            // restart on a different codec, including after a seek.
            if (isVP9(this.tracks[0].codec)) {
                if (source.hls !== this && source.warming !== this) return this.close();
                this.close();
                return fallback(source);
            }
            if (source.warming === this) {
                source.noHLS = true;
                source.cancelNext();
                source.schedule();
                return;
            }
            if (source.hls !== this) return this.close();
            // A live playlist can stall after a seek even when the fragments
            // are usable. Play one MP4 window and give the next window one
            // chance to return to HLS. Never retry a failed bridge or decoder.
            const retry = stalled && this.url && !source.retriedHLS;
            if (retry) source.retriedHLS = true;
            else source.noHLS = true;
            source.stopHLS(suspendedTime(source) || source.video.currentTime);
            source.render(true);
        }
    }

    function suspendedTime(source) {
        if (!source || source.pendingSeek) return 0;
        return window[Symbol.for('com.hhq365.tvbro.suspendedTime')]?.(source.video) || 0;
    }
    let failed = false;
    function fallback(source) {
        if (failed) return;
        if (watch) {
            // The browsing tab must keep its URL, account session and Back
            // stack. Only its own current main decoder may request a handoff.
            const id = videoID();
            if (!id || !source || source !== watchSource(id)) return;
            failed = true;
            const v = source.video;
            const paused = document.hidden || (!source.playPending && source.playing === false);
            v.pause();
            source.hls?.close();
            document.dispatchEvent(new CustomEvent('tvbro-watch-failed', {
                detail: { videoID: id, paused }
            }));
            return;
        }
        const v = source?.video, root = document.getElementById('movie_player');
        const main = root?.querySelector('video.html5-main-video') || root?.querySelector('video');
        // A retired or secondary decoder must not reload the active video.
        if (source && (!v?.isConnected || (main && main !== v))) return;
        failed = true;
        // Only try VP9 on an AV1 failure if this title actually offered it.
        // Otherwise skip straight to AVC. Each reload removes one option.
        const video = source?.sourceBuffers.find(b => b.kind === 'video');
        const codec = video?.codec || preferredCodec;
        const retry = new URL(location.href);
        const retryVP9 = useAV1 && hasVP9 && /^av01\./i.test(codec);
        retry.hash = !avcOnly && source && advanced.test(codec)
            ? (retryVP9 ? 'tvbro-vp9' : 'tvbro-avc') : 'tvbro-standard';
        const paused = suspendedTime(source);
        // A decoder retry can occur while only the hidden audio clock has
        // advanced. Keep the requested position without forcing autoplay off.
        const startup = window[Symbol.for('com.hhq365.tvbro.startupTime')]?.(v);
        const time = Math.floor(paused || startup || (source?.pending ?? v?.currentTime));
        // A new quality or a Play during a handoff can precede the first
        // native playing event. An explicit pause clears both flags.
        const playing = source?.playPending || source?.playing;
        if (paused || document.hidden || playing === false) retry.searchParams.set('autoplay', '0');
        if (Number.isSafeInteger(time) && !v?.closest('.ad-showing,.ad-interrupting')) {
            // A restored tab opens cued, even after the user subsequently
            // presses Play. The app verifies that action before allowing 0→1.
            if (playing && (source.playPending || !v.paused) && !v.ended && !paused && !document.hidden)
                retry.searchParams.set('autoplay', '1');
            if (time > 0) retry.searchParams.set('start', time);
            // Zero before metadata means the initial resume time still applies.
            else if (time === 0 && source.pendingSeek) retry.searchParams.delete('start');
        }
        history.replaceState(history.state, '', retry);
        location.reload();
    }

    function startPosition(id) {
        const params = new URL(location.href).searchParams;
        let seconds = Number(params.get('start'));
        if (watch) {
            // Match BrowserYouTubeStartSeconds. An explicit position, even
            // zero, supersedes the account's initial fragment offset.
            let raw;
            for (const [key, value] of params) if (key === 't' || key === 'start') raw = value;
            if (raw !== undefined) {
                const match = raw.length <= 12 && /^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)?$/.exec(raw);
                return match ? Number(match[1] || 0) * 3600 + Number(match[2] || 0) * 60 + Number(match[3] || 0) : 0;
            }
            const player = document.getElementById('movie_player')?.getPlayerResponse?.() || window.ytInitialPlayerResponse;
            const config = player?.videoDetails?.videoId === id && player?.playerConfig?.playbackStartConfig;
            seconds = Math.floor(config?.startSeconds ?? config?.startPosition?.streamTimeMillis / 1000);
            if (!(seconds < Number(player?.videoDetails?.lengthSeconds))) return 0;
        }
        return Number.isSafeInteger(seconds) && seconds > 0 ? seconds : 0;
    }
    const containsTime = (part, time) => part.start <= time + 0.04 && part.end > time + 0.001;
    const media = HTMLMediaElement.prototype;
    const native = Object.getOwnPropertyDescriptors(media);
    const create = URL.createObjectURL.bind(URL),
        revoke = URL.revokeObjectURL.bind(URL);
    const sources = new Map(),
        attached = new WeakMap();
    // currentTime can expose a scrub target before the new window has
    // decoded anything. Never use such a target as a watch-history sample.
    window[Symbol.for('com.hhq365.tvbro.pendingPosition')] = video => {
        const source = attached.get(video);
        return !!source && (source.pending != null || !!source.pendingSeek || !!source.switching);
    };
    const previous = new WeakMap();
    const previews = 'ytd-miniplayer,ytd-video-preview,#video-preview,yt-lockup-view-model,ytd-rich-item-renderer,ytd-video-renderer,ytd-playlist-video-renderer';
    const watchSources = new Set();
    let watchOwner;
    function watchSource(id) {
        const root = document.querySelector('ytd-watch-flexy[video-id="' + id + '"] #movie_player') ||
            document.getElementById('movie_player');
        if (!root || root.closest(previews) || root.matches('.ad-showing,.ad-interrupting')) return;
        const v = root.querySelector('video.html5-main-video') || root.querySelector('video');
        const source = attached.get(v);
        if (!v?.isConnected || source?.videoID !== id) return;
        const owner = root.closest('ytd-watch-flexy[video-id]');
        const data = root.getVideoData?.(), response = root.getPlayerResponse?.(), details = response?.videoDetails;
        if ((owner && owner.getAttribute('video-id') !== id) || (data?.video_id && data.video_id !== id) ||
            (details?.videoId && details.videoId !== id) || data?.isLive || details?.isLive || details?.isLiveContent ||
            response?.streamingData?.licenseInfos || window[Symbol.for('com.hhq365.tvbro.protection')]?.protectedOnly(response, id)) return;
        return source;
    }
    function releaseWatchSource(source) {
        const v = source.video;
        v.pause();
        detach(v);
        previous.delete(v);
        if (source.url?.startsWith('blob:')) {
            remove.call(v, 'src');
            v.load();
        }
    }
    function changeWatchVideo() {
        const id = videoID();
        if (watchOwner === id) return id;
        watchOwner = id;
        failed = false;
        // YouTube reuses both the document and sometimes the video element.
        // A detached playlist must not keep a timer or an audio decoder alive.
        for (const source of watchSources) releaseWatchSource(source);
        for (const [url, source] of sources) {
            if (source.videoID === id) continue;
            sources.delete(url);
            revoke(url);
        }
        return id;
    }
    function remember(v, source) {
        const id = document.querySelector('#movie_player')?.getVideoData?.()?.video_id;
        if (id && (!watch || (source.videoID === id && id === videoID())) && !v.ended && !v.closest('.ad-showing,.ad-interrupting'))
            previous.set(v, { id, time: v.currentTime, playing: !v.paused, pausedAt: source.pausedAt, when: performance.now() });
        else previous.delete(v);
    }
    const event = (target, name) => target.dispatchEvent(new Event(name));
    function ranges(items) {
        return { length: items.length, start: i => items[i][0], end: i => items[i][1] };
    }
    function sameBytes(a, b) {
        if (!a || a.length !== b.length) return false;
        for (let i = 0; i < a.length; ++i) if (a[i] !== b[i]) return false;
        return true;
    }
    // Trim complete groups of frames. The second half of a split VP9
    // cluster needs the first half to start a decoder after a seek.
    function groupStart(parts, i) {
        while (i > 0 && parts[i].sync === false) --i;
        return i;
    }
    function firstGroupLength(parts) {
        let n = 1;
        while (parts[n]?.sync === false) ++n;
        return n;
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
        setInit(init) {
            // Some appends repeat an identical initialization segment.
            // A real track or codec change still starts a new window.
            if (!sameBytes(this.init, init)) this.init = init;
        }
        reset() {
            const parse = this.webm ? tvBroVP9 : tvBroFragments;
            this.parse = parse(
                (init, track) => {
                    if (track.kind !== this.kind) throw new Error('MP4 track type changed');
                    if (this.webm) {
                        if (!canUseVP9(track.codec)) throw new Error('Unsupported VP9 profile');
                        this.codec = track.codec;
                    }
                    this.setInit(init);
                },
                (bytes, { start, duration, sync }) => {
                    start += this.timestampOffset;
                    const end = start + duration;
                    if (end <= this.appendWindowStart || start >= this.appendWindowEnd) return;
                    // A retransmission must not tear down the visible decoder.
                    const existing = this.parts.find(p => p.start === start);
                    if (existing && existing.end === end && existing.init === this.init &&
                        sameBytes(existing.bytes, bytes)) return;
                    const part = { start, duration, end, bytes, init: this.init, codec: this.codec, sync };
                    const next = this.source.next;
                    this.parts = this.parts.filter(p => {
                        if (Math.abs(p.start - start) > 0.001) return true;
                        if (next && p.start < next.until && p.end > next.from) this.source.cancelNext();
                        this.source.invalidateHLS(this, p, part);
                        return false;
                    });
                    this.parts.push(part);
                    this.parts.sort((a, b) => a.start - b.start);
                    this.source.trimBuffers();
                    this.source.schedule();
                },
                this.webm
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
            const info = trackType(type);
            if (!info || (this.kind && this.kind !== info.kind)) {
                throw new DOMException('Unsupported media track', 'NotSupportedError');
            }
            if (this.kind) this.source.cancelNext();
            this.kind = info.kind;
            this.codec = info.codec;
            this.webm = info.webm && (info.generic ? 'vp9' : info.codec);
            this.init = null;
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
            // A late append to a removed track belongs to the old quality.
            // Never let it trigger a page reload for the active player.
            if (!this.parse) throw new DOMException('SourceBuffer removed', 'InvalidStateError');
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
            if (!this.parse) throw new DOMException('SourceBuffer removed', 'InvalidStateError');
            this.source.cancelNext();
            clearTimeout(this.updateTimer);
            if (this.updating) {
                this.updating = false;
                setTimeout(() => {
                    event(this, 'abort');
                    event(this, 'updateend');
                });
            }
            // Discard an incomplete box, not the validated track metadata.
            this.appendWindowStart = 0;
            this.appendWindowEnd = Infinity;
            if (this.webm) return this.parse.reset();
            this.reset();
            if (this.init) this.parse(this.init);
        }
        close() {
            this.source.cancelNext();
            clearTimeout(this.updateTimer);
            this.updating = false;
            this.parts = [];
            this.init = this.parse = null;
        }
        remove(start, end) {
            const next = this.source.next;
            if (next && start < next.until && end > next.from) this.source.cancelNext();
            let removed = false;
            this.parts = this.parts.filter(p => {
                removed = (removed && p.sync === false) || (p.start >= start && p.start < end);
                if (!removed) return true;
                this.source.invalidateHLS(this, p);
                return false;
            });
            this.finish();
        }
    }
    class MediaSource extends EventTarget {
        static isTypeSupported(type) {
            return (!watch || !!videoID()) && !!trackType(type);
        }
        constructor() {
            super();
            if (watch) Object.defineProperty(this, 'videoID', { value: changeWatchVideo() });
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
            if (this.hls) this.stopHLS(this.video.currentTime);
            this.sourceBuffers.splice(i, 1);
            s.close();
        }
        endOfStream() {
            this.readyState = 'ended';
            if (this.hls) this.schedule();
            setTimeout(() => event(this, 'sourceended'));
        }
        schedule() {
            if (this.timer || !this.video) return;
            // Batch the initial burst, but never impose the startup delay
            // again when playback is already waiting for the next fragment.
            const delay = this.hls ? 0 : canStream && !this.noHLS ? 75 : this.holding ? 0 : 450;
            this.timer = setTimeout(() => {
                this.timer = 0;
                this.render();
            }, delay);
        }
        trimBuffers() {
            const buffers = this.sourceBuffers;
            const requestedStart = this.requestedStart ??= startPosition(this.videoID);
            // For a resume link YouTube can send only fragments around start,
            // then wait for metadata before setting currentTime. Anchor the
            // first window before eviction, even for starts beyond 90 seconds.
            // A seek or a quality handoff already has its own pending time.
            if (requestedStart && !this.url && this.pending == null && this.video?.currentTime === 0 &&
                !this.video.closest('.ad-showing,.ad-interrupting') &&
                buffers.some(b => b.parts[0]?.start > 0.04 && b.parts.some(p => containsTime(p, requestedStart)))) {
                this.pending = requestedStart;
            }
            // A fixed number of seconds can exceed the entire budget at UHD
            // bitrates. Evict old data first, then the most distant future
            // fragments. Never drop the fragment currently being decoded.
            const now = this.pending ?? (this.video?.currentTime || 0);
            let size = 0;
            for (const b of buffers) {
                // Dropping fetched media at a fixed 90-second horizon causes
                // YouTube to request the same future fragments over and over.
                // Bound the queue by fragment count and the byte budget below.
                const parts = b.parts;
                const first = parts.findIndex(p => p.end >= now - 20);
                if (first < 0) parts.length = 0;
                else if (first) parts.splice(0, groupStart(parts, first));
                while (parts.length > 256) {
                    const count = firstGroupLength(parts);
                    if (parts[count - 1].end <= now) parts.splice(0, count);
                    else parts.length = groupStart(parts, parts.length - 1);
                }
                for (const p of parts) size += p.bytes.length;
            }
            while (size > 64 * 1024 * 1024) {
                const past = buffers
                    .filter(b => b.parts[firstGroupLength(b.parts) - 1]?.end <= now)
                    .sort((a, b) => a.parts[0].end - b.parts[0].end)[0];
                if (past) {
                    for (const p of past.parts.splice(0, firstGroupLength(past.parts))) size -= p.bytes.length;
                    continue;
                }
                const future = buffers
                    .filter(b => b.parts[groupStart(b.parts, b.parts.length - 1)]?.start > now + 0.04)
                    .sort((a, b) => b.parts[b.parts.length - 1].start - a.parts[a.parts.length - 1].start)[0];
                if (!future) return fallback(this);
                const first = groupStart(future.parts, future.parts.length - 1);
                for (const p of future.parts.splice(first)) size -= p.bytes.length;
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
        partAt(buffer, time, forHLS = false) {
            if (!buffer) return;
            let i = buffer.parts.findIndex(p => containsTime(p, time));
            if (i < 0) return;
            // A large WebM cluster can span multiple HLS fragments. A
            // fresh decoder must start at the cluster's keyframe.
            const first = groupStart(buffer.parts, i);
            if (buffer.parts[first].sync === false) return;
            while (i > first) {
                const prev = buffer.parts[i - 1];
                if (prev.init !== buffer.parts[i].init || prev.end < buffer.parts[i].start - 0.05) return;
                --i;
            }
            const init = buffer.parts[i].init,
                parts = [buffer.parts[i]];
            let bytes = parts[0].bytes.length;
            while (++i < buffer.parts.length) {
                const next = buffer.parts[i];
                if (next.start > parts[parts.length - 1].end + 0.05 || next.init !== init) break;
                // Only a muxed Blob needs a contiguous allocation. HLS sends
                // each segment separately and can use the full buffered span.
                if (!forHLS && parts.length >= 2 && bytes + next.bytes.length > 28 * 1024 * 1024) break;
                parts.push(next);
                bytes += next.bytes.length;
            }
            return { init, parts, end: parts[parts.length - 1].end };
        }
        get output() {
            return this.front || this.video;
        }
        // Keep YouTube's video element as the only player visible to the page.
        // A second decoder can start muted in the overlap of two MP4 windows.
        createLayer() {
            const v = this.video;
            const layer = document.createElement('div');
            layer.style.cssText = 'position:absolute;pointer-events:none;opacity:0;background:black;overflow:hidden';
            const aux = document.createElement('video');
            aux.playsInline = true;
            aux.preload = 'auto';
            aux.style.cssText = 'width:100%;height:100%;display:block';
            layer.attachShadow({ mode: 'closed' }).append(aux);
            v.after(layer);
            const layout = () => {
                layer.style.left = v.offsetLeft + 'px';
                layer.style.top = v.offsetTop + 'px';
                layer.style.width = v.offsetWidth + 'px';
                layer.style.height = v.offsetHeight + 'px';
                aux.style.objectFit = getComputedStyle(v).objectFit;
            };
            this.resize = new ResizeObserver(layout);
            this.resize.observe(v);
            layout();
            this.layer = layer;
            this.aux = aux;
            for (const name of playerEvents) {
                aux.addEventListener(name, () => {
                    if (this.output === aux) event(v, name);
                });
            }
            this.removal = new MutationObserver(() => {
                if (attached.get(v) !== this) return;
                if (!v.isConnected) detach(v);
                else if (layer.parentNode !== v.parentNode) this.releaseLayer(true);
            });
            for (let node = v.parentNode; node; node = node.parentNode)
                this.removal.observe(node, { childList: true });
        }
        releaseLayer(recover = false) {
            this.cancelNext();
            if (!this.aux) return;
            this.resize.disconnect();
            this.removal.disconnect();
            const v = this.video;
            const resume = this.output === this.aux;
            const time = v.currentTime, playing = !v.paused;
            if (resume) {
                for (const key of ['volume', 'muted', 'playbackRate']) native[key].set.call(v, v[key]);
            }
            this.front = null;
            this.aux.pause();
            this.aux.removeAttribute('src');
            this.aux.load();
            this.layer.remove();
            this.layer = this.aux = null;
            if (resume && recover) {
                this.pending = time;
                this.playPending = playing;
                this.loading = false;
                this.schedule();
            }
        }
        cancelNext() {
            this.warming?.close();
            this.warming = null;
            const next = this.next;
            if (!next) return;
            this.next = null;
            cancelAnimationFrame(next.tick);
            native.pause.value.call(next.player);
            remove.call(next.player, 'src');
            next.player.load();
            if (next.rate && next.rate !== 1) native.playbackRate.set.call(next.player, 1);
            if (next.stream) next.stream.close();
            else revoke(next.url);
        }
        canOverlap() {
            const v = this.video;
            return v.isConnected && !document.hidden && !v.paused && !v.seeking &&
                v.playbackRate === 1 && v.videoWidth > 0 && !v.closest('.ad-showing,.ad-interrupting');
        }
        overlapExpired(now) {
            // A local MP4 is already assembled. Let it finish preparing right
            // up to the edge, even if the final append schedules another render.
            return now >= this.until - (this.warming || this.next?.stream ? 0.2 : 0);
        }
        captureFrame() {
            const player = this.output;
            if (!player.videoWidth || !player.videoHeight || player.readyState < 2 || player.seeking) return;
            const still = document.createElement('canvas');
            const scale = Math.min(1, 1920 / player.videoWidth, 1080 / player.videoHeight);
            still.width = Math.round(player.videoWidth * scale);
            still.height = Math.round(player.videoHeight * scale);
            try {
                still.getContext('2d').drawImage(player, 0, 0, still.width, still.height);
            } catch {
                return;
            }
            return still;
        }
        // A waiting decoder can lose its picture before the stall monitor
        // intervenes. Reuse the visible frame through any subsequent reload.
        holdLastFrame(saved = this.still) {
            const v = this.video;
            if (!v.isConnected || !v.offsetWidth || !v.offsetHeight ||
                v.closest('.ad-showing,.ad-interrupting')) return;
            const still = saved || this.captureFrame();
            if (!still) return;
            this.clearStill?.();
            this.still = still;
            Object.assign(still.style, {
                position: 'absolute', pointerEvents: 'none', objectFit: getComputedStyle(v).objectFit,
                left: v.offsetLeft + 'px', top: v.offsetTop + 'px',
                width: v.offsetWidth + 'px', height: v.offsetHeight + 'px'
            });
            (this.layer || v).after(still);
            let frame, offset, target, firstTime;
            const release = () => {
                if (this.clearStill !== release) return;
                this.still = this.clearStill = this.revealStill = null;
                clearTimeout(timeout);
                if (frame != null) target.cancelVideoFrameCallback?.(frame);
                target?.removeEventListener('timeupdate', advanced);
                still.remove();
            };
            const advanced = () => {
                const time = native.currentTime.get.call(target);
                if (target !== this.output || target.seeking || !target.videoWidth || target.readyState < 3 ||
                    time < offset || target.paused || target.error) {
                    firstTime = undefined;
                    return;
                }
                // Some WebKit HLS restarts never deliver the requested frame.
                // Require sustained progress, not a single clock jump on seek.
                if (firstTime == null || time < firstTime) firstTime = time;
                if (time - firstTime >= 0.25) release();
            };
            this.clearStill = release;
            const timeout = setTimeout(release, recoveryTimeout);
            this.revealStill = (start, waiting = false) => {
                this.revealStill = null;
                target = this.output;
                offset = start;
                // 'playing' and even the audio clock can precede the picture.
                // A seek may also present a frame from local time zero first.
                const presented = (_, info) => {
                    if (this.clearStill !== release || target !== this.output) return;
                    if (!target.seeking && target.readyState >= 2 && target.videoWidth &&
                        (waiting ? info.mediaTime > start : info.mediaTime >= start - 0.05))
                        release();
                    else frame = target.requestVideoFrameCallback(presented);
                };
                target.addEventListener('timeupdate', advanced);
                frame = target.requestVideoFrameCallback?.(presented);
            };
        }
        prepare(next, cue) {
            if (!this.aux) this.createLayer();
            const v = this.video, current = this.output;
            const player = current === v ? this.aux : v;
            // A short live playlist can be playable before it is seekable.
            // Start at its first frame if both tracks cover that point and
            // the visible decoder hasn't reached it yet.
            if (next.stream && next.from === next.base && next.base - v.currentTime > 0.2) {
                cue = next.base;
                next.primed = true;
            }
            this.next = next;
            next.player = player;
            native.muted.set.call(player, true);
            next.stream?.configurePlayer(player);
            native.src.set.call(player, next.url);
            const deadline = performance.now() + (next.stream ? 3600 : mp4Lookahead * 1000);
            const tick = () => {
                if (this.next !== next) return;
                const now = v.currentTime;
                if (!this.canOverlap() || !this.layer.isConnected || native.error.get.call(player) ||
                    this.overlapExpired(now) || performance.now() > deadline) {
                    this.cancelNext();
                    return;
                }
                next.tick = requestAnimationFrame(tick);
                const ready = native.readyState.get.call(player);
                if (!next.primed && ready >= (next.stream ? 3 : 1)) {
                    native.currentTime.set.call(player, cue - next.base);
                    next.primed = true;
                    return;
                }
                // Give WebKit time to start the clock before the overlap.
                if (now < cue - (next.stream ? 0.075 : 0.13) || ready < 3 || native.seeking.get.call(player)) return;
                if (!next.started) {
                    next.started = true;
                    native.play.value.call(player).catch(() => {
                        if (this.next === next) this.cancelNext();
                    });
                    return;
                }
                // Wait for the standby clock to settle before comparing it.
                const actual = native.currentTime.get.call(player) + next.base;
                if (native.paused.get.call(player) || actual < cue + 0.18) return;
                // Rate changes can force another seek on a local MP4. Only
                // correct the muted HLS clock and restore it before promotion.
                const skew = actual - now;
                if (next.stream) {
                    const rate = Math.abs(skew) <= 0.025 ? 1 : skew < 0 ? 1.2 : 0.8;
                    if ((next.rate ?? 1) !== rate) {
                        native.playbackRate.set.call(player, rate);
                        next.rate = rate;
                    }
                    if (rate !== 1) return;
                }
                if (Math.abs(skew) > 0.05) return;
                const muted = v.muted, volume = v.volume;
                native.muted.set.call(current, true);
                native.pause.value.call(current);
                native.volume.set.call(player, volume);
                native.muted.set.call(player, muted);
                this.front = player;
                this.layer.style.opacity = player === v ? '0' : '1';
                this.clearStill?.();
                cancelAnimationFrame(next.tick);
                this.next = null;
                this.useWindow(next);
                if (current === this.aux) {
                    current.removeAttribute('src');
                    current.load();
                }
            };
            next.tick = requestAnimationFrame(tick);
        }
        useWindow(next) {
            if (this.url) revoke(this.url);
            this.audioOnly = null;
            this.resumeFloor = null;
            this.url = next.url;
            this.from = next.from;
            this.base = next.base;
            this.until = next.until;
            if (next.stream) {
                this.hls = next.stream;
                this.hls.monitor();
            }
        }
        // An audio clock can keep the stall monitor satisfied even when the
        // decoder never reports a picture. Sample only the active window,
        // never the absolute resume time exposed while a seek is pending.
        missingPicture(time, now) {
            const v = this.video;
            if (!this.url || this.loading || this.holding || this.pending != null ||
                !v.isConnected || document.hidden || v.paused || v.seeking || v.ended || v.error ||
                v.readyState < 2 || v.videoWidth || !Number.isFinite(time) ||
                !this.sourceBuffers.some(b => b.kind === 'video') ||
                !this.sourceBuffers.some(b => b.kind === 'audio') ||
                v.closest('.ad-showing,.ad-interrupting')) {
                this.audioOnly = null;
                return false;
            }
            const sample = this.audioOnly;
            if (!sample || time <= sample.time || time - sample.time > 1.5 || now - sample.now > 1500) {
                this.audioOnly = { start: time, since: now, time, now };
                return false;
            }
            sample.time = time;
            sample.now = now;
            return time - sample.start >= 2 && now - sample.since >= 2000;
        }
        // Publishing the final playlist doesn't mean the decoder has played
        // it. Use the window edge for scheduling, the playhead for end events.
        hasMore(time = this.until) {
            if (Number.isFinite(this.duration) && this.duration > 0) return time < this.duration - 0.15;
            if (time < this.until - 0.15) return true;
            if (this.hls ? !this.hls.tracks.every(t => t.ended) : this.readyState !== 'ended') return true;
            const ranges = this.buffered;
            return ranges.length > 0 && time < ranges.end(ranges.length - 1) - 0.15;
        }
        interrupted() {
            return this.url && native.ended.get.call(this.output) && this.hasMore(this.video.currentTime);
        }
        // A paused live HLS window can report 'playing' at the right position,
        // then restart from its first segment on the next 'waiting' event.
        // Keep the pause point until the native clock has actually advanced.
        repairResume(beforePlay = false) {
            const target = this.pausedAt, player = this.output;
            if (target == null || !this.url || this.loading || this.holding || this.pending != null ||
                native.seeking.get.call(player) || (!beforePlay && native.paused.get.call(player))) return false;
            const time = this.base + native.currentTime.get.call(player);
            if (time >= target + 0.35 || native.ended.get.call(player) ||
                this.video.closest('.ad-showing,.ad-interrupting')) {
                this.pausedAt = null;
                return false;
            }
            if (!Number.isFinite(time) || time >= target - 0.15) return false;
            this.pausedAt = null;
            if (this.hls) {
                // A live seekable range can be empty even with both tracks
                // buffered. VP9 needs a fresh HLS window at the pause point.
                const forceMP4 = !isVP9(this.hls.tracks?.[0]?.codec);
                this.playPending = true;
                this.stopHLS(target);
                this.render(forceMP4);
                return true;
            }
            native.currentTime.set.call(player, target - this.base);
            return false;
        }
        hold(time) {
            this.cancelNext();
            clearTimeout(this.timer);
            this.timer = 0;
            const v = this.video;
            this.pending = time;
            if (!v.paused || v.ended) this.playPending = true;
            this.holding = true;
            if (!native.paused.get.call(this.output)) native.pause.value.call(this.output);
            this.waitForData();
        }
        waitForData() {
            if (!this.watchdog) this.watchdog = setTimeout(() => fallback(this), recoveryTimeout);
        }
        render(forceMP4 = false) {
            const v = this.video;
            if (!v || failed) return;
            if (this.hls) return this.hls.update();
            if (this.loading) return;
            if (this.duration === Infinity) return fallback(watch ? this : undefined);
            const now = this.pending ?? v.currentTime;
            const advancing = this.url && this.pending == null;
            const left = this.until - now;
            if ((this.next || this.warming) && this.overlapExpired(now)) this.cancelNext();
            const tryHLS = canStream && !forceMP4 && !this.noHLS && !v.closest('.ad-showing,.ad-interrupting');
            if (this.next || this.warming || (advancing && left > (tryHLS ? hlsLookahead : mp4Lookahead))) return;
            const stage = advancing && left > 1.15 && this.hasMore() && this.canOverlap();
            if (advancing && !stage && left > 0.6) return;
            // Long video fragments can begin several seconds before the MP4
            // window ends. Preload just before an upcoming frame boundary.
            const pictures = this.sourceBuffers.find(s => s.kind === 'video');
            const boundary = stage && tryHLS && pictures?.parts.find(p =>
                p.start > now + 0.2 && p.start < now + 1.5 && p.start < this.until - 0.6);
            if (advancing && tryHLS && left > 4 && !boundary) return;
            const time = stage ? boundary?.start ?? (this.until - (left > 2 ? 1.8 : 1)) : now;
            const sound = this.sourceBuffers.find(s => s.kind === 'audio');
            let video = this.partAt(pictures, time, tryHLS);
            let audio = this.partAt(sound, time, tryHLS);
            let end = Math.min(video?.end || 0, audio?.end || 0);
            if (!video || !audio || (advancing && end <= this.until + 0.05)) {
                if (advancing && this.hasMore() && left <= 0.1) {
                    this.hold(this.until);
                    this.schedule();
                }
                return;
            }
            const vp9 = isVP9(video.parts[0].codec || pictures.codec);
            if (vp9 && !tryHLS) return fallback(this);
            if (tryHLS) {
                // Opening an underfilled live playlist can cost a full target
                // duration before WebKit refreshes it. Start the short MP4
                // window if needed, then hand off once HLS can run continuously.
                const peak = Math.max(...video.parts.map(p => p.duration), ...audio.parts.map(p => p.duration));
                const target = !vp9 && peak <= 2.1 ? 2 : Math.max(10, Math.ceil(peak));
                const origin = Math.max(video.parts[0].start, audio.parts[0].start);
                const complete = this.duration > 0 && end >= this.duration - 0.08;
                // YouTube's initial video batch can be slightly shorter than
                // its two AAC fragments. It still covers a playlist refresh.
                const primed = video.parts.length >= 2 && audio.parts.length >= 2 &&
                    end - origin >= Math.max(6, 1.5 * target) - 0.1;
                // A seek into a short live playlist can stay at HAVE_CURRENT_DATA
                // even after seeked. Allow about two refreshes of both tracks
                // beyond the playhead, with one second of segment rounding.
                const shortSeek = time > 0 && target > 2 &&
                    (audio.parts.length < 3 || end - time < 2 * target - 1);
                // VP9 often starts with a 200 ms cluster. Allow time for
                // the next cluster, but never wait for an entire live window
                // when YouTube is waiting for metadata before fetching more.
                if (vp9) this.batchStart ??= performance.now();
                const vp9Ready = vp9 && (end - time >= 5 || performance.now() - this.batchStart >= 1250);
                if (complete || (primed && !shortSeek) || vp9Ready) {
                    const stream = new HLSStream(this, video, audio, target, time);
                    if (stage) {
                        this.warming = stream;
                        stream.cue = time;
                        stream.update();
                    } else {
                        // If the standby clock missed the overlap, reopen on
                        // the current decoder at the end of the MP4 window.
                        if (this.url) {
                            this.hold(time);
                            this.loading = true;
                        }
                        this.playPending = this.playPending || !v.paused;
                        this.pending = time;
                        this.hls = stream;
                        stream.monitor();
                    }
                    return;
                }
                if (vp9) {
                    this.schedule();
                    return;
                }
                if (!this.url) {
                    this.batchStart ??= performance.now();
                    // Keep the original deadline while the last audio or video
                    // fragment arrives. Start on the first complete batch.
                    if (performance.now() - this.batchStart < 1250) {
                        this.schedule();
                        return;
                    }
                }
            }
            if (advancing && tryHLS && left > 2) return;
            if (tryHLS) {
                video = this.partAt(pictures, time);
                audio = this.partAt(sound, time);
                end = Math.min(video.end, audio.end);
                if (advancing && end <= this.until + 0.05) return;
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
            const next = {
                url: create(blob), from: Math.max(video.parts[0].start, audio.parts[0].start),
                base: blob.timeBase, until: end
            };
            if (stage) {
                this.prepare(next, time);
                return;
            }
            this.pending = time;
            this.loadWindow(next);
        }
        invalidateHLS(buffer, part, replacement) {
            if (this.warming?.covers(buffer, part) || this.next?.stream?.covers(buffer, part)) this.cancelNext();
            if (this.hls?.covers(buffer, part)) {
                const now = this.video.currentTime, video = this.hls.tracks[0];
                // YouTube can upgrade a future segment already queued in AVFoundation.
                // Keep its published bytes when the codec and time span still match.
                // appendTrack picks up the new map at the first unpublished segment.
                if (replacement && video.buffer === buffer && video.codec &&
                    compatibleCodecs(video.codec, replacement.codec || buffer.codec) && part.start > now && part.init !== replacement.init &&
                    Math.abs(part.end - replacement.end) <= 0.001) return;
                this.stopHLS(now);
                this.schedule();
            }
        }
        stopHLS(time, keepFrame = true) {
            if (keepFrame && this.url && !this.pendingSeek) this.holdLastFrame();
            this.hold(time);
            if (this.url) this.switching = true;
            this.hls.close();
            this.hls = null;
            this.batchStart = null;
            this.releaseLayer();
            if (this.url?.startsWith('blob:')) revoke(this.url);
            this.url = null;
            this.loading = false;
            remove.call(this.video, 'src');
            this.video.load();
        }
        loadWindow(next) {
            const v = this.video, player = this.output;
            if (this.url && !this.pendingSeek) this.holdLastFrame();
            this.playPending = !v.paused || this.playPending;
            if (this.url || this.pending > next.base) this.switching = true;
            this.useWindow(next);
            this.loading = true;
            this.holding = false;
            this.waitForData();
            player.addEventListener(
                'loadedmetadata',
                () => {
                    if (attached.get(v) !== this || this.url !== next.url || player !== this.output) return;
                    this.loading = false;
                    if (this.pending < this.from - 0.05 || this.pending >= this.until) {
                        if (this.hls) this.stopHLS(this.pending);
                        this.schedule();
                        return;
                    }
                    clearTimeout(this.watchdog);
                    this.watchdog = 0;
                    const target = this.pending, offset = target - this.base;
                    // WebKit can report playing at local time zero while the
                    // replacement decoder is still seeking to the handoff.
                    if (this.switching && offset > 0) this.resumeFloor = target;
                    this.switching = false;
                    this.pending = null;
                    if (offset > 0) native.currentTime.set.call(player, offset);
                    if (this.pendingSeek) {
                        const request = this.pendingSeek;
                        const finish = () => {
                            if (this.pendingSeek !== request || this.url !== next.url ||
                                attached.get(v) !== this || this.output !== player) return;
                            this.pendingSeek = null;
                            event(v, 'seeked');
                        };
                        if (offset <= 0) {
                            // A new decoder starts at zero and doesn't seek by itself.
                            if (player.readyState >= 2) setTimeout(finish);
                            else player.addEventListener('loadeddata', finish, { once: true });
                        } else {
                            // A native seeked clears the request first. Some resumed
                            // windows play without emitting it. Require the active
                            // video clock to advance beyond the requested position.
                            let last;
                            request.progress = () => {
                                const now = v.currentTime;
                                if (this.loading || this.holding || this.pending != null || v.seeking ||
                                    v.paused || v.ended || v.error || v.readyState < 2 || !v.videoWidth || now < target) {
                                    last = undefined;
                                    return;
                                }
                                if (last != null && now > last && now - last <= 1.5) finish();
                                else last = now;
                            };
                        }
                    }
                    this.revealStill?.(offset);
                    if (this.playPending) native.play.value.call(player).catch(() => {});
                    this.playPending = false;
                },
                { once: true }
            );
            this.hls?.configurePlayer(player);
            native.src.set.call(player, next.url);
        }
        seek(t) {
            if (this.hls && !this.loading && this.url && Math.abs(t - this.video.currentTime) < 0.015) return;
            this.pausedAt = null;
            this.clearStill?.();
            this.cancelNext();
            this.audioOnly = null;
            this.resumeFloor = null;
            this.earlyEnd = undefined;
            this.batchStart = null;
            if (this.hls && !this.loading && this.url) {
                const available = native.seekable.get.call(this.output);
                // The native seekable range may lag a playlist eviction.
                if (!available.length || t < this.hls.from || t < this.base + available.start(0) ||
                    t >= this.base + available.end(available.length - 1)) this.stopHLS(t, false);
            }
            if (!this.loading && this.url && t >= this.from && t < this.until) {
                this.pendingSeek = null;
                this.pending = null;
                this.holding = false;
                clearTimeout(this.watchdog);
                this.watchdog = 0;
                native.currentTime.set.call(this.output, t - this.base);
                if (this.playPending) native.play.value.call(this.output).catch(() => {});
                this.playPending = false;
            } else {
                this.hold(t);
                this.pendingSeek = {};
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
        remember(v, x);
        x.clearStill?.();
        if (x.hls) {
            x.hls.close();
            // A new MediaSource must not inherit a running live playlist,
            // its readyState or an error from its now-closed local server.
            if (x.url) {
                remove.call(v, 'src');
                v.load();
            }
        }
        x.releaseLayer();
        attached.delete(v);
        watchSources.delete(x);
        x.video = null;
        if (x.url?.startsWith('blob:')) revoke(x.url);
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
        // Ignore late assignments from a retired player before they can
        // tear down the new video's decoder on the same DOM element.
        if (watch && x && (!x.videoID || x.videoID !== videoID() || v.closest(previews) || x.video)) return true;
        const still = attached.get(v)?.still;
        detach(v);
        if (!x) return false;
        if (watch) {
            for (const source of watchSources) if (!source.video.isConnected) releaseWatchSource(source);
            watchSources.add(x);
        }
        // A quality switch creates a new MediaSource on the same video element.
        // Keep its absolute time until a new window replaces the previous one.
        const last = previous.get(v);
        previous.delete(v);
        if (
            last &&
            performance.now() - last.when < 1500 &&
            !v.closest('.ad-showing,.ad-interrupting') &&
            (!watch || last.id === x.videoID) && last.id === document.querySelector('#movie_player')?.getVideoData?.()?.video_id
        ) {
            x.pending = last.time;
            x.playPending = last.playing;
            x.pausedAt = last.pausedAt;
        }
        x.video = v;
        x.src = val;
        attached.set(v, x);
        // A queued resume can call native play directly after the decoder loads.
        if (watch) window[Symbol.for('com.hhq365.tvbro.beforeWatchPlay')]?.(v);
        if (x.pending != null) {
            x.hold(x.pending);
            // Only carry a waiting frame through an immediate quality change
            // on this title. A real detach or a different video discards it.
            if (still && last?.id === videoID()) x.holdLastFrame(still);
        }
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
        paused: (x, v) => x.holding || x.switching ? !x.playPending :
            native.paused.get.call(v) && !(x.playing && x.interrupted()),
        ended: (x, v) => !x.holding && !x.switching && native.ended.get.call(v) && !x.hasMore(x.video.currentTime),
        currentTime: (x, v) => x.pending ?? Math.max(x.resumeFloor ?? 0, x.pausedAt ?? 0, x.base + native.currentTime.get.call(v))
    })) {
        const desc = {
            ...native[key],
            get() {
                const x = attached.get(this);
                return x ? read(x, x.output) : native[key].get.call(this);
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
    // YouTube retains the original element, including its controls and captions.
    // Expose only the active decoder's state. Keep the standby decoder silent.
    const playerEvents = ['timeupdate', 'play', 'playing', 'pause', 'waiting', 'ended', 'error', 'seeking',
        'seeked', 'ratechange', 'volumechange', 'stalled', 'canplay', 'emptied', 'abort', 'loadedmetadata',
        'loadeddata', 'loadstart', 'canplaythrough', 'durationchange', 'progress', 'suspend'];
    for (const key of ['muted', 'volume', 'playbackRate', 'videoWidth', 'videoHeight', 'readyState', 'seeking', 'error']) {
        const proto = key.startsWith('video') ? HTMLVideoElement.prototype : media;
        const d = Object.getOwnPropertyDescriptor(proto, key);
        if (!d?.get || !d.configurable) continue;
        const desc = { ...d, get() { return d.get.call(attached.get(this)?.output || this); } };
        if (d.set) desc.set = function (value) { d.set.call(attached.get(this)?.output || this, value); };
        Object.defineProperty(proto, key, desc);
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
            if (x.holding || x.switching || x.pending > 0) return Promise.resolve();
        }
        if (x?.repairResume(true)) return Promise.resolve();
        return native.play.value.call(x?.output || this);
    };
    media.pause = function () {
        const x = attached.get(this);
        if (x) {
            if (x.url && !x.loading && !x.holding && !x.pendingSeek && !this.paused &&
                !this.seeking && !this.ended && !this.closest('.ad-showing,.ad-interrupting')) {
                const time = this.currentTime;
                if (time > x.base && time < x.until) x.pausedAt = time;
            }
            x.cancelNext();
            x.playing = false;
            x.playPending = false;
        }
        return native.pause.value.call(x?.output || this);
    };
    for (const name of playerEvents) {
        document.addEventListener(
            name,
            e => {
                const v = e.target,
                    x = attached.get(v);
                if (!x) return;
                if (x.output !== v && e.isTrusted) {
                    e.stopImmediatePropagation();
                    return;
                }
                if (x.pausedAt != null && (name === 'waiting' || name === 'playing' ||
                    name === 'timeupdate' || name === 'stalled') && x.repairResume()) {
                    e.stopImmediatePropagation();
                    return;
                }
                if (name === 'seeked') {
                    x.pendingSeek = null;
                    if (x.hls) x.hls.seekedAt = performance.now();
                }
                if (name === 'pause' || name === 'seeking' || name === 'emptied') x.audioOnly = null;
                // A decoder replacement is internal to the same MediaSource.
                // WebKit sets paused and ended before dispatching either event.
                if (name === 'playing' || name === 'play') x.playing = true;
                if ((x.switching && (name === 'abort' || name === 'emptied' || name === 'loadstart')) ||
                    (name === 'pause' && !v.paused) ||
                    (name === 'ended' && (x.switching || x.holding))) {
                    e.stopImmediatePropagation();
                    return;
                }
                if (name === 'pause') x.playing = false;
                if ((name === 'waiting' || name === 'stalled') && v.readyState < 3 &&
                    x.url && !x.still && !x.loading && !x.holding && !x.pendingSeek && x.pending == null &&
                    !v.paused && !v.seeking && !v.ended) {
                    x.holdLastFrame();
                    x.revealStill?.(native.currentTime.get.call(x.output), true);
                }
                if (x.hls && name === 'error') {
                    e.stopImmediatePropagation();
                    x.hls.fail();
                    return;
                }
                if (name === 'ended' && x.url && x.hasMore(v.currentTime)) {
                    e.stopImmediatePropagation();
                    if (x.hls) return x.hls.fail();
                    // A truncated decoder can stop well before the window edge.
                    // Retry there once, without skipping the rest of the video.
                    const early = v.currentTime < x.until - 0.15;
                    if (early && x.earlyEnd != null && Math.abs(v.currentTime - x.earlyEnd) < 0.15) return fallback(x);
                    x.earlyEnd = early ? v.currentTime : undefined;
                    x.hold(early ? v.currentTime : x.until);
                    x.render();
                    if (!x.loading) x.schedule();
                    return;
                }
                if (name === 'error' && x.url) return fallback(x);
                if (name === 'ended') x.clearStill?.();
                if (name === 'timeupdate') {
                    if (x.resumeFloor != null && x.base + native.currentTime.get.call(x.output) >= x.resumeFloor)
                        x.resumeFloor = null;
                    if (!failed && v instanceof HTMLVideoElement && (x.audioOnly || !v.videoWidth) &&
                        x.missingPicture(native.currentTime.get.call(x.output), performance.now())) {
                        // Prefer the buffered MP4 window before using the existing
                        // one-shot codec retries. Both paths keep absolute time.
                        if (x.hls) x.hls.fail();
                        else fallback(x);
                        return;
                    }
                    x.pendingSeek?.progress?.();
                    if (x.url && !x.hls && x.pending == null && v.currentTime >= x.until - hlsLookahead) x.render();
                    return;
                }
            },
            true
        );
    }
    if (watch) {
        // A same-document navigation may create a player before the next
        // yt-navigate-finish. Keep the constructors unavailable on lists.
        Object.defineProperties(window, {
            MediaSource: { configurable: true, get: () => videoID() ? MediaSource : undefined },
            SourceBuffer: { configurable: true, get: () => videoID() ? SourceBuffer : undefined }
        });
        window[Symbol.for('com.hhq365.tvbro.watchMedia')] = expected => {
            if (!expected || expected !== changeWatchVideo()) return;
            if (failed) return 'failed';
            return watchSource(expected) ? 'attached' : 'ready';
        };
        for (const name of ['popstate', 'pageshow', 'yt-navigate-finish'])
            addEventListener(name, changeWatchVideo, true);
    } else {
        window.MediaSource = MediaSource;
        window.SourceBuffer = SourceBuffer;
    }
})();
