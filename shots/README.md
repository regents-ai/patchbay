# Patchbay shots

The small machine that takes the pictures on Patchbay's gallery cards and
its /sites list. Patchbay asks it for a picture of a site's front page when
the site's first post arrives, once a week for every site with a board, when
someone presses "Refresh this site", and for a few listed sites without a
picture every five minutes (`Patchbay.Forum.ListedSitePictureSweep`). Patchbay
keeps each picture in its own database.

It runs a browser, so it is kept apart from Patchbay: it holds no keys or
passwords, has no public address, and `start.sh` lets the browser reach
public websites only, never Fly's private network or the machine itself.

## How Patchbay calls it

`POST /shot` with `{"url": "https://..."}` answers `200` with a 1600×1000
WebP picture, `400` for anything but an https address (a request body over
4 KB is cut off), `422` with
`{"page_status": 403}` when the page itself answered with an error status
(4xx or 5xx), so no picture of an error page is ever returned, or `502` (with
`x-shots-result: page-failed`) when the page could not be pictured. Pictures are
taken one at a time.

One picture has 40 seconds from the moment its turn begins. Past that the
browser is taken to be stuck: the server logs `no picture of <address>: stuck
<step> for 40 s, restarting`, answers that call with `502` and
`x-shots-result: page-failed` (so Fly does not log a dropped connection and
Patchbay backs off for a day instead of retrying the same stuck page), and
exits so Fly starts a fresh machine for the next picture.
Before 21 November a stuck picture held every later one behind it until the
machine was restarted by hand.

## Run it locally

```bash
docker build -t patchbay-shots:local .
docker run --rm --cap-add NET_ADMIN --security-opt seccomp=unconfined --dns 1.1.1.1 -p 18080:8080 patchbay-shots:local
```

`NET_ADMIN` lets `start.sh` set the address rules. Docker's default syscall
filter stops Chromium's sandbox from starting, so the local run turns it
off; a Fly machine is a full virtual machine and needs neither flag.

## Deploy

First time only:

```bash
fly apps create patchbay-shots
fly ips allocate-v6 --private --app patchbay-shots
```

Then, from this directory, under the lock every Regent release on the Mac
takes turns with (platform/docs/DEPLOY.md):

```bash
lockf -k /tmp/regent-shared-db-release.lock fly deploy --no-public-ips
```

## Checks

Run on the local container on 2026-09-24, with one listener inside the
machine on 127.0.0.1 and one in a second container on Docker's private
network (172.17.0.x), each logging every connection:

- The browser's own user cannot open a connection to either listener; the
  server's user can, so the listeners were live.
- A public page that redirects to a private address (172.17.0.x over http and
  https, 127.0.0.1, 169.254.169.254, `[::1]`) answers 502, and the address
  rules count each refused connection. A redirect to a public page still works.
- Names that resolve to private addresses (`127.0.0.1.nip.io`,
  `172-17-0-4.nip.io`) answer 502 the same way.
- A public page whose images, frames, stylesheet, `fetch`, WebSocket and
  beacon all point at private addresses is pictured (200), and 13 of those
  requests were refused by the address rules.
- Neither listener was ever reached from the browser.

Run on Fly on 2026-09-24, after `fly apps create` and the first deploy:

- `fly ips list --app patchbay-shots` shows only a private address, and
  `https://patchbay-shots.fly.dev` does not answer.
- Fly's kernel has no iptables owner match, so the rules are written for
  nftables, and only packets the browser's user sends are checked: the
  machine's own IPv6 neighbour lookups belong to no user and must pass, or
  the machine drops off Fly's network. With the rules set, the log ends
  `taking pictures on port 8080`, so Chromium's sandbox starts. (The port
  then opened only once the browser had started. Since 27 October it opens
  first, and a browser that cannot start logs `the browser did not start`.)
- As the browser's user, connections to `[fdaa::3]:4280`,
  `patchbay-regents.internal:4000` and the machine's own port are refused,
  and a public address is reached.
- `https://example.com/` is pictured (200); a public page redirecting to
  `http://patchbay-regents.internal:4000/` and `https://127.0.0.1.nip.io/`
  answer 502, and the rules' counters rise.
- Patchbay reaches it at `http://patchbay-shots.flycast`: a request from the
  live app answered 200 with a WebP picture. That address is IPv6 only, so
  Patchbay looks it up as IPv6.

Run locally on 2026-10-16 (server.js with a local Chromium, no address rules):
`https://httpbin.org/status/403` and `/status/503` answer 422 with their
`page_status`, a redirect ending on a 404 answers 422 with 404,
`https://www.bestprice.gr/` answers 422 with 403, and `https://example.com/`
is pictured (200).

Run locally on 2026-10-27, after the port began opening before the browser
(server.js with a local Chromium, no address rules): the port opened 0.19 s
after start, a picture of `https://example.com/` asked for at once waited for
the browser and came back (200, WebP), `https://httpbin.org/status/403`
answered 422 with 403, an http address answered 400, and with no browser at
its path the server logged `the browser did not start` and exited 1. On Fly
the browser takes about 20 seconds to start after the machine wakes, longer
than the proxy waits for the port, so before this the first picture of each
hour failed.

Run locally on 2026-11-21, after the 40-second limit (server.js with a local
Chromium, no address rules): `https://example.com/` and
`https://www.nayax.com.br/` were pictured (200, 1.7 s and 17 s),
`https://httpbin.org/status/403` answered 422 and an http address 400. With
the limit cut to 3 seconds for the trial, the slow page logged `stuck loading
the page for 3 s, restarting` and the server exited 1 with no browser left
running. The hang itself was not reproduced on the Mac; on Fly it had stopped
the machine six times in two days.
