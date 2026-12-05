/* Audio Hooks 서비스 워커
 * - 페이지 뼈대(html, 아이콘, 세트 목록): 네트워크 우선, 실패하면 캐시. 온라인이면 늘 최신을 본다.
 * - mp3: 페이지의 "오프라인 저장"으로 캐시에 넣은 파일만 캐시에서 준다. 나머지는 그대로 네트워크로 보낸다.
 *   Safari는 오디오를 Range 요청으로 읽으므로, 캐시에서 줄 때도 206 응답으로 잘라서 준다.
 */
const VERSION = 'v1';
const SHELL = 'hooks-shell-' + VERSION;
const AUDIO = 'hooks-audio'; // index.html의 AUDIO_CACHE와 같은 이름
const PRECACHE = [
  './',
  'index.html',
  'app.webmanifest',
  'icons/icon-192.png',
  'icons/icon-512.png',
  'icons/apple-touch-icon.png',
  'sets/index.json',
];

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(SHELL);
    await cache.addAll(PRECACHE.map((url) => new Request(url, { cache: 'reload' })));
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key.startsWith('hooks-shell-') && key !== SHELL) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname.toLowerCase().endsWith('.mp3')) event.respondWith(audioResponse(req, url));
  else event.respondWith(networkFirst(req));
});

async function audioResponse(req, url) {
  const cache = await caches.open(AUDIO);
  const hit = await cache.match(url.origin + url.pathname);
  if (!hit) return fetch(req);

  const range = req.headers.get('range');
  const m = range ? /^bytes=(\d*)-(\d*)$/.exec(range.trim()) : null;
  if (!m || (m[1] === '' && m[2] === '')) return hit;

  const buf = await hit.arrayBuffer();
  const size = buf.byteLength;
  let start;
  let end;
  if (m[1] === '') { // bytes=-N : 끝에서 N바이트
    start = Math.max(0, size - Number(m[2]));
    end = size - 1;
  } else {
    start = Number(m[1]);
    end = m[2] === '' ? size - 1 : Math.min(Number(m[2]), size - 1);
  }
  if (start >= size || start > end) {
    return new Response(null, { status: 416, headers: { 'Content-Range': 'bytes */' + size } });
  }
  return new Response(buf.slice(start, end + 1), {
    status: 206,
    statusText: 'Partial Content',
    headers: {
      'Content-Type': hit.headers.get('Content-Type') || 'audio/mpeg',
      'Content-Length': String(end - start + 1),
      'Content-Range': 'bytes ' + start + '-' + end + '/' + size,
      'Accept-Ranges': 'bytes',
    },
  });
}

async function networkFirst(req) {
  const cache = await caches.open(SHELL);
  const net = fetch(req).then((res) => {
    if (res.ok && res.type === 'basic') cache.put(req, res.clone()).catch(() => {});
    return res;
  });
  net.catch(() => {}); // 아래에서 캐시로 답한 뒤 늦게 실패해도 경고가 남지 않게
  const slow = new Promise((resolve) => setTimeout(resolve, 4000, null));
  try {
    const first = await Promise.race([net, slow]);
    if (first) return first;
  } catch (_) {
    // 오프라인: 아래에서 캐시로 답한다
  }
  const hit = (await cache.match(req, { ignoreSearch: true }))
    || (req.mode === 'navigate' ? await cache.match('index.html') : undefined);
  return hit || net;
}
