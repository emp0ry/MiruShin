import geist from "../assets/Geist.woff2";
import logo from "../assets/mirushin.png";
import { readJsonObject } from './json-request';
import { PROTOCOL, PROTOCOL_VERSION, SERVICE, randomToken, sha256 } from "./protocol";
import { WatchPartyRoom } from "./room";
import type { Env } from "./types";

export { WatchPartyRoom };

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (request.method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: corsHeaders(),
      });
    }
    if (isJoinPath(url.pathname)) {
      if (request.method !== "GET") {
        return json(
          { code: "method_not_allowed", message: "Use GET for invite links." },
          405,
          { Allow: "GET" },
        );
      }
      return inviteLandingPage(url, request.headers.get("Accept-Language"));
    }
    if (request.method === "GET" && url.pathname === "/health") {
      return json({
        service: SERVICE,
        protocol: PROTOCOL,
        protocolVersion: PROTOCOL_VERSION,
        status: "ok",
      });
    }
    if (request.method === "GET" && url.pathname === "/capabilities") {
      return json({
        service: SERVICE,
        protocolVersion: PROTOCOL_VERSION,
        transports: ["websocket"],
        features: [
          "owner-hmac-v1",
          "ordered-state",
          "multi-guest",
          "host-authority",
          "reconnection",
          "targeted-state",
          "stream-selection",
        ],
      });
    }
    if (request.method === "GET" && url.pathname === "/probe") {
      if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
        return json({ code: "upgrade_required" }, 426);
      }
      const pair = new WebSocketPair();
      const [client, server] = Object.values(pair) as [WebSocket, WebSocket];
      server.accept();
      server.send(
        JSON.stringify({ v: PROTOCOL_VERSION, type: "probeOk", data: {} }),
      );
      server.close(1000, "probe complete");
      return new Response(null, { status: 101, webSocket: client });
    }
    if (request.method === "POST" && ["/rooms", "/pair"].includes(url.pathname)) {
      const limit = await env.PAIR_LIMIT.limit({
        key: url.pathname + ":" + (request.headers.get("CF-Connecting-IP") ?? "local"),
      });
      if (!limit.success) return json({ code: "rate_limited" }, 429);
      if (
        !env.PAIRING_KEY ||
        !/^[a-f0-9]{64}$/.test(env.PAIRING_KEY) ||
        new Set(env.PAIRING_KEY).size < 8
      )
        return json({ code: "owner_not_configured" }, 503);
      if (url.protocol !== "https:" || url.search)
        return json({ code: "invalid_request" }, 400);
      const body = await readJsonObject(request, 1024);
      if (body === null) {
        return json({ code: "invalid_request", message: "Invalid JSON." }, 400);
      }
      if (body.protocol !== PROTOCOL || body.version !== PROTOCOL_VERSION) {
        return json(
          { code: "protocol_mismatch", message: "Unsupported protocol version." },
          409,
        );
      }
      const signature = request.headers.get("X-Party-Signature") ?? "";
      const { time, nonce } = body;
      if (
        typeof time !== "number" ||
        !Number.isSafeInteger(time) ||
        typeof nonce !== "string" ||
        !/^[0-9a-f]{32}$/.test(nonce) ||
        !/^[0-9a-f]{64}$/.test(signature) ||
        Object.keys(body).length !== 4
      )
        return json({ code: "pairing_required" }, 401);
      const utf8 = new TextEncoder();
      const key = await crypto.subtle.importKey(
        "raw",
        utf8.encode(env.PAIRING_KEY),
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["sign", "verify"],
      );
      const signed = [
        PROTOCOL,
        PROTOCOL_VERSION,
        "POST",
        url.origin + url.pathname,
        time,
        nonce,
      ].join("\n");
      const bytes = Uint8Array.from(signature.match(/../g)!, (x) => parseInt(x, 16));
      if (!(await crypto.subtle.verify("HMAC", key, bytes, utf8.encode(signed)))) {
        return json({ code: "invalid_pairing" }, 401);
      }
      if (Math.abs(Date.now() - time) > 90_000) return json({ code: "clock" }, 401);
      if (url.pathname === "/pair") {
        const proof = await crypto.subtle.sign(
          "HMAC",
          key,
          utf8.encode("paired\n" + signature),
        );
        return json({
          proof: Array.from(new Uint8Array(proof), (b) => b.toString(16).padStart(2, "0")).join(
            "",
          ),
        });
      }
      // Retries reach the same Durable Object even across Worker instances.
      const roomId = (await sha256("create:" + nonce)).slice(0, 24);
      const hostToken = randomToken(32);
      const joinToken = randomToken(32);
      const stub = env.ROOMS.getByName(roomId);
      const created = await stub.fetch("https://room.internal/create", {
        method: "POST",
        body: JSON.stringify({
          replayUntil: time + 90_000,
          hostTokenHash: await sha256(hostToken),
          joinTokenHash: await sha256(joinToken),
        }),
      });
      if (!created.ok) return withCors(created);
      return json({ roomId, hostToken, joinToken }, 201);
    }

    const match = /^\/rooms\/([A-Za-z0-9_-]{8,64})\/connect$/.exec(
      url.pathname,
    );
    if (request.method === "GET" && match?.[1]) {
      const roomId = match[1];
      const stub = env.ROOMS.getByName(roomId);
      return stub.fetch(new Request("https://room.internal/connect", request));
    }
    return json({ code: "not_found", message: "Not found." }, 404);
  },
} satisfies ExportedHandler<Env>;

function json(
  value: unknown,
  status = 200,
  additionalHeaders: Record<string, string> = {},
): Response {
  return Response.json(value, {
    status,
    headers: {
      ...corsHeaders(),
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      ...additionalHeaders,
    },
  });
}

function isJoinPath(pathname: string): boolean {
  return pathname === "/join" || pathname.endsWith("/join");
}

function inlineAsset(asset: ArrayBuffer) {
  const bytes = new Uint8Array(asset);
  let data = "";
  for (let i = 0; i < bytes.length; i += 8192) {
    data += String.fromCharCode(...bytes.subarray(i, i + 8192));
  }
  return btoa(data);
}

const brand = inlineAsset(logo);
const font = inlineAsset(geist);

function inviteLandingPage(url: URL, languages: string | null): Response {
  if (url.search.length > 1024) {
    return json({ code: "invalid_invite", message: "Invalid invite." }, 400);
  }
  const keys: string[] = [];
  url.searchParams.forEach((_value, key) => keys.push(key));
  const roomValues = url.searchParams.getAll("room");
  const tokenValues = url.searchParams.getAll("token");
  if (
    keys.length !== 2 ||
    !keys.every((key) => key === "room" || key === "token") ||
    roomValues.length !== 1 ||
    tokenValues.length !== 1 ||
    !/^[A-Za-z0-9_-]{8,64}$/.test(roomValues[0] ?? "") ||
    !/^[A-Za-z0-9_-]{16,256}$/.test(tokenValues[0] ?? "")
  ) {
    return json({ code: "invalid_invite", message: "Invalid invite." }, 400);
  }

  const invite = new URL(url.origin + url.pathname);
  invite.searchParams.set("room", roomValues[0]!);
  invite.searchParams.set("token", tokenValues[0]!);
  const appLink = new URL("mirushin://watch-party/join");
  appLink.searchParams.set("invite", invite.toString());
  const safeAppLink = escapeHtml(appLink.toString());
  const safeWebLink = escapeHtml(
    "https://mirushin.emp0ry.com/app/#open=" + encodeURIComponent(appLink.toString()),
  );

  const language = languages?.toLowerCase().split(/[-,;]/)[0];
  const lang = language === "ru" || language === "ja" ? language : "en";
  const t = (en: string, ru: string, ja: string) => ({ en, ru, ja })[lang];
  const heading = t("Watch with Friends", "Смотреть с друзьями", "友達と一緒に視聴");
  const html = `<!doctype html>
<html lang="${lang}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <meta name="robots" content="noindex,nofollow">
  <meta name="theme-color" content="#09090d">
  <link rel="icon" href="data:image/png;base64,${brand}">
  <title>${heading} · MiruShin</title>
  <style>
    @font-face{font-family:Geist;src:url(data:font/woff2;base64,${font}) format("woff2");font-weight:100 900;font-display:swap}
    *{box-sizing:border-box}
    :root{color-scheme:dark}
    body{margin:0;background:#09090d;color:#f4f2f7;font:16px/1.5 Geist,system-ui,sans-serif;min-height:100vh;min-height:100dvh;display:grid;place-items:center;padding:36px 22px}
    main{width:min(100%,26rem);min-width:0;text-align:center}
    .brand{display:inline-flex;align-items:center;gap:12px;font-size:21px;letter-spacing:-.045em;font-weight:650}
    img{border-radius:10px}
    h1{font-size:clamp(1.7rem,7vw,2.3rem);letter-spacing:-.045em;font-weight:600;line-height:1.15;margin:36px 0 10px;text-wrap:balance}
    p{margin:0;color:#aaa6b5}
    nav{display:grid;gap:12px;margin:30px 0 22px}
    a{display:grid;grid-template-columns:22px 1fr auto;align-items:center;gap:16px;padding:16px 20px;text-align:left;border:1px solid #c7bcda40;border-radius:5px;color:#f4f2f7;background:#111116;font-size:16px;font-weight:550;text-decoration:none}
    svg{width:22px;height:22px;stroke:currentColor;fill:none;stroke-width:1.6;stroke-linejoin:round;stroke-linecap:round}
    svg,span{color:#b7a0e5}
    span{font:21px/1 system-ui}
    a:hover,a:focus-visible{background:#1a1922;border-color:#b7a0e5}
    a:focus-visible{outline:2px solid #b7a0e5;outline-offset:4px}
    .note{border-top:1px solid #c7bcda25;padding-top:18px;font-size:14px;text-wrap:pretty}
  </style>
</head>
<body>
  <main>
    <div class="brand"><img src="data:image/png;base64,${brand}" width="44" height="44" alt="">MiruShin</div>
    <h1>${heading}</h1>
    <p>${t("Choose how to join the room.", "Выберите, как присоединиться к комнате.", "ルームへの参加方法を選んでください。")}</p>
    <nav>
      <a href="${safeWebLink}" target="_blank" rel="noreferrer noopener">
        <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="2" y="4" width="20" height="16" rx="3"/><path d="M2 9h20M6 6.5h.1m3 0h.1"/></svg>
        ${t("Open on the web", "Открыть в веб-версии", "ウェブ版で開く")}<span aria-hidden="true">↗</span>
      </a>
      <a href="${safeAppLink}" rel="noreferrer">
        <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="3" width="18" height="18" rx="4"/><path d="m10 8 6 4-6 4z"/></svg>
        ${t("Open in the app", "Открыть в приложении", "アプリで開く")}<span aria-hidden="true">→</span>
      </a>
    </nav>
    <p class="note">${t("Opening the web version shares your guest invite with MiruShin Web. Check the relay address before joining.", "Веб-версия получит ваше гостевое приглашение. Проверьте адрес сервера перед входом.", "ウェブ版にはゲストの招待リンクが渡されます。参加前に中継サーバーのアドレスを確認してください。")}</p>
  </main>
</body>
</html>`;

  return new Response(html, {
    status: 200,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
      "X-Frame-Options": "DENY",
      "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
      "Cross-Origin-Resource-Policy": "same-origin",
      "Content-Security-Policy":
        "default-src 'none'; style-src 'unsafe-inline'; font-src data:; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    },
  });
}

function escapeHtml(value: string): string {
  return value
    .replaceAll("&", "&amp;")
    .replaceAll('"', "&quot;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");
}

function corsHeaders(): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "Content-Type, X-Party-Signature",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  };
}

function withCors(response: Response): Response {
  const result = new Response(response.body, response);
  for (const [name, value] of Object.entries(corsHeaders())) {
    result.headers.set(name, value);
  }
  return result;
}
