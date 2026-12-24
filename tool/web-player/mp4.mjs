// WebKit switches progressive files to keyframe-only playback at high rates.
// Feed the same compressed samples to MediaSource, in short fMP4 fragments.
import {createFile} from 'mp4box';

const block = 512 * 1024;
const ahead = 24;
const behind = 15;

async function readRange(url, offset, signal) {
  const response = await fetch(url, {
    headers: {Range: 'bytes=' + offset + '-' + (offset + block - 1)},
    signal,
  });
  // A server ignoring Range could otherwise deliver an entire movie.
  const size = Number(response.headers.get('content-length'));
  if (response.status !== 206 || !(size > 0 && size <= block)) {
    await response.body?.cancel();
    throw new Error('MP4 range unavailable');
  }
  const bytes = await response.arrayBuffer();
  if (bytes.byteLength !== size) throw new Error('Incomplete MP4 range');
  bytes.fileStart = offset;
  return bytes;
}

export function attach(video, url, fallback, transition) {
  const Source = window.MediaSource || window.ManagedMediaSource;
  const media = new Source();
  const objectUrl = URL.createObjectURL(media);
  const file = createFile(true);
  const tracks = [];
  let offset = 0, request, closed = false, seek = null;
  const events = new AbortController();
  function listen(target, name, fn) {
    target.addEventListener(name, fn, {signal: events.signal});
  }
  function destroy() {
    if (closed) return;
    closed = true;
    events.abort();
    request?.abort();
    file.stop();
    URL.revokeObjectURL(objectUrl);
  }
  function fail() {
    if (!closed) fallback({destroy});
  }
  function bufferedAt(time) {
    const ranges = video.buffered;
    for (let i = 0; i < ranges.length; ++i) {
      if (ranges.start(i) <= time && time < ranges.end(i)) return ranges.end(i);
    }
    return 0;
  }
  file.onError = fail;
  file.onReady = info => {
    if (info.isFragmented || info.videoTracks.length !== 1 || info.audioTracks.length > 1 ||
        !Number.isFinite(info.duration / info.timescale) || info.duration <= 0) {
      throw new Error('Use native playback for this MP4 layout');
    }
    media.duration = info.duration / info.timescale;
    for (const track of [...info.videoTracks, ...info.audioTracks]) {
      const type = (track.video ? 'video' : 'audio') + '/mp4; codecs="' + track.codec + '"';
      const buffer = media.addSourceBuffer(type);
      const state = {buffer, type, video: track.video, queue: [], done: false};
      listen(buffer, 'updateend', pump);
      listen(buffer, 'error', fail);
      tracks.push(state);
      file.setSegmentOptions(track.id, state, {nbSamples: 32, rapAlignement: false});
    }
    for (const {user, buffer} of file.initializeSegmentation('per-track')) {
      if (user.video) transition?.start(user.type, buffer);
      user.queue.push(buffer);
    }
    file.start();
  };
  file.onSegment = (id, track, bytes, next, last) => {
    if (transition && track.video) {
      const sample = file.getTrackSamplesInfo(id)[next - 1];
      if (sample) {
        const end = (sample.dts + sample.duration) / sample.timescale;
        transition.append(bytes, track.end ?? 0, end);
        track.end = end;
      }
    }
    track.queue.push(bytes);
    track.done = last;
    file.releaseUsedSamples(id, next);
  };

  // One in-flight range. Wait for both SourceBuffers to drain before fetching
  // another block. Bound the decoded timeline even when the tab is paused.
  async function pump() {
    if (closed || request || media.readyState === 'closed') return;
    try {
      if (tracks.some(t => t.buffer.updating)) return;
      if (seek !== null) {
        const time = seek;
        seek = null;
        offset = file.seek(time, true).offset;
        for (const t of tracks) {
          t.end = time;
          t.queue.length = 0;
          t.done = false;
          if (t.buffer.buffered.length) t.buffer.remove(0, Infinity);
        }
        if (tracks.some(t => t.buffer.updating)) return;
      }
      for (const t of tracks) {
        if (t.queue.length) t.buffer.appendBuffer(t.queue.shift());
      }
      if (tracks.some(t => t.buffer.updating)) return;
      if (tracks.length && tracks.every(t => t.done)) {
        if (media.readyState === 'open') media.endOfStream();
        return;
      }
      const time = video.currentTime;
      if (bufferedAt(time) - time >= ahead) return;
      for (const {buffer} of tracks) {
        if (buffer.buffered.length && buffer.buffered.start(0) + behind + 8 < time) {
          buffer.remove(0, time - behind);
        }
      }
      if (tracks.some(t => t.buffer.updating)) return;
      const current = request = new AbortController();
      const timeout = setTimeout(() => current.abort(), 7000);
      let bytes;
      try {
        bytes = await readRange(url, offset, current.signal);
      } finally {
        clearTimeout(timeout);
        if (request === current) request = null;
      }
      if (closed) return;
      if (seek !== null) return pump();
      if (current.signal.aborted) return fail();
      const next = file.appendBuffer(bytes);
      if ((!Number.isSafeInteger(next) || next < 0 || next === offset) &&
          (!tracks.length || !tracks.every(t => t.done))) {
        throw new Error('Cannot advance MP4 stream');
      }
      offset = next;
      pump();
    } catch {
      if (seek !== null) pump();
      else fail();
    }
  }
  listen(media, 'sourceopen', pump);
  listen(media, 'startstreaming', pump);
  listen(video, 'timeupdate', pump);
  listen(video, 'seeking', () => {
    if (!tracks.length || bufferedAt(video.currentTime) || video.currentTime >= media.duration) return;
    seek = video.currentTime;
    if (request) request.abort();
    else pump();
  });
  if (!window.MediaSource) video.disableRemotePlayback = true;
  video.src = objectUrl;
  return {destroy};
}
