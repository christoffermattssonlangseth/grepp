# getgrepp.app

The website for [Grepp](https://getgrepp.app): a lifting log in a text file you own.

Static pages served by GitHub Pages from this folder. Pushing a change under `site/` to
`main` publishes it (`.github/workflows/pages.yml`).

- `index.html`, `privacy.html`, `support.html`: the pages. The privacy and support text
  follows `docs/privacy.md` and `docs/support.md`; change both together.
- `style.css`: the design, in the app's colours (`LiftLog/Theme.swift`, `Shared/Brand.swift`).
  Light and dark follow the system, with a toggle.
- `site.js`: the theme toggle, scroll reveals, and "try the format", which parses log lines
  the way the app does and draws the estimated 1RM per day.
- `images/`: Simulator screenshots with demo data (`screen-*.jpg`), the app icon and
  `og.png`, the social card.
- `assets/`: the barbell mark and the favicon, drawn from the app icon.
- `fonts/`: Newsreader, DM Sans and Roboto Mono, SIL Open Font License (`fonts/OFL.txt`).
  Apple devices show the app's own New York serif instead of Newsreader.

Preview locally from this folder with `python3 -m http.server` and open
http://localhost:8000.

## Going live

The domain is on Cloudflare, like getstyrman.app and bylta.app, and set up the same way.

### 1. DNS at Cloudflare

Cloudflare ▸ getgrepp.app ▸ DNS ▸ Records. Add these five records, each with **Proxy status:
DNS only** (the grey cloud, not orange) and TTL Auto:

| Type  | Name  | Content                                  |
|-------|-------|------------------------------------------|
| A     | `@`   | `185.199.108.153`                        |
| A     | `@`   | `185.199.109.153`                        |
| A     | `@`   | `185.199.110.153`                        |
| A     | `@`   | `185.199.111.153`                        |
| CNAME | `www` | `christoffermattssonlangseth.github.io`  |

DNS only matters: GitHub issues the HTTPS certificate itself, and it can't while Cloudflare's
proxy sits in front. A `.app` domain only ever loads over HTTPS, so until that certificate
exists the site won't open at all.

Optional, for IPv6: four AAAA records on `@` with `2606:50c0:8000::153`,
`2606:50c0:8001::153`, `2606:50c0:8002::153` and `2606:50c0:8003::153` (also DNS only). The
other two sites don't have them, and work without.

### 2. GitHub Pages

1. Merge the branch with `site/` and `.github/workflows/pages.yml` into `main`.
2. github.com/christoffermattssonlangseth/grepp ▸ Settings ▸ Pages ▸ Build and deployment ▸
   Source: **GitHub Actions**.
3. Actions ▸ Pages ▸ Run workflow (or push any change under `site/`).
4. Settings ▸ Pages ▸ Custom domain: `getgrepp.app` ▸ Save. GitHub checks the DNS; once it
   says the DNS check succeeded, tick **Enforce HTTPS** (it may take a few minutes to an hour
   to become available while the certificate is issued).

### 3. Optional: verify the domain

Verifying stops anyone else's GitHub Pages from claiming the domain. Your GitHub
profile ▸ Settings ▸ Pages ▸ Add a domain ▸ `getgrepp.app`. GitHub shows a TXT record:
add it in Cloudflare (Type TXT, Name `_github-pages-challenge-christoffermattssonlangseth`,
Content the value it shows), then click Verify.

### 4. Then

- Check https://getgrepp.app and https://www.getgrepp.app (www redirects to the bare domain).
- App Store Connect asks for a privacy policy URL and a support URL:
  https://getgrepp.app/privacy.html and https://getgrepp.app/support.html.
- When Grepp is in the App Store, change the "Coming to iPhone" buttons in `index.html` to the
  App Store link.
