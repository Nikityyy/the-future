# The Future

**See what your money becomes.** The Future reads your Bitpanda portfolio, your ETFs and your crypto, and shows what they grow into if you keep investing the way you do now. Slide the monthly amount and watch the years move. Free, no account, installable as an app.

- **App:** https://nikity.is-a.dev/the-future/app/
- **Landing page:** https://nikity.is-a.dev/the-future/

## What it does

- **Portfolio.** Total value, what you put in and what it returned, and how the value moved over a day, week, month, six months, a year or all time (Bitpanda's own history; for funds, crypto or metals alone the line is built from their prices and the units you held; the change leaves out money you added). Switch on a comparison with MSCI World: what the same money, put in on the same days, would be worth in Amundi Core MSCI World (Acc), dividends included. Split into funds and stocks, crypto and metals, with a filter that is remembered, and the fees you paid. Tap a holding for its price over a day up to five years (straight from Bitpanda's public charts), your average buy price, its fees and every transaction in it, by year. An eye hides every amount.
- **Polymarket.** Add the address of your Polymarket wallet under You, and it sits next to your Bitpanda portfolio with its own tab, in the total, the charts, the MSCI World comparison, the fees and the export. It is read live from Polymarket's public Data API every time the app opens and when you pull to refresh: deposits and withdrawals, and Polymarket's own books for the result so far (wins, losses, fees, open positions at market prices), so the value is deposits minus withdrawals plus that result. Checked against the wallet's cash and positions on the chain, it matched to within 0.06%. Dollars become euros at the ECB rate of each day (through Frankfurter). The plan holds it at 0% a year until you set your own return: a trading record is too short to plan on. The address only reads the wallet; never enter a private key.
- **Future.** A growth curve with a cautious, an expected and a hopeful case, a ruler for what you add each month, one-time additions ("€2,000 in March") and a yearly raise. The result shows what your account will say and what that is worth in today's money, and when you pass round amounts like €100k.
- **Goal.** Set an amount and a year: the app says what it takes a month next to what you add, marks the goal on the chart at its year, and plans with that amount in one tap. It counts the tab you are on, so on funds and stocks only your funds and what goes into them count.
- **Export.** One Markdown file with every holding, every asset over all time, the performance per period and at each month end, every transaction to the last digit with its local time, the money added each month and your plan with a year-by-year projection, enough for a spreadsheet or an AI to analyse.
- **Starting point from your trades.** The monthly amount starts at your average net buying over the last six months. Change it and everything moves.
- **Lock.** A six digit PIN, or Face ID, Touch ID or a fingerprint. The app locks itself when you have been away for as long as you choose: always, 2 minutes, 15 minutes or an hour. Ten wrong PINs, even across reloads, erase the keys on that phone; your plan stays, and the passphrase connects it again.
- Pull to refresh, which reads every price again from Bitpanda (holdings still sync every three hours), bouncing scroll, sheets that push the page back, haptics on iPhone and Android, offline after the first visit.

## How it stays private

Bitpanda's API does not allow calls from a browser, and a key in a browser is a key at risk. So the app never sees the key.

```
Bitpanda  <-- read-only key, in a GitHub secret --  GitHub Actions (every 3 hours)
                                                         |
                                  seals the portfolio with your passphrase
                                  (AES-256-GCM, PBKDF2-SHA256, 600,000 rounds)
                                                         v
                                              app/data.enc on GitHub Pages
                                                         |
          your phone downloads the sealed file and opens it with your passphrase
```

- The key has the **Read** scope only: it cannot buy, sell or withdraw.
- `data.enc` is public, because GitHub Pages is. It is useless without the passphrase, so use a long one (four random words).
- On your phone the passphrase is sealed under your PIN and then under a key the browser keeps and never lets out (a non-extractable WebCrypto key), so a copy of the phone's storage cannot be tried against all million PINs elsewhere. Optionally it is also sealed under a passkey that Face ID unlocks (WebAuthn with the PRF extension; iOS 18 or later).
- No server of its own, no account, no analytics. The only other addresses the app asks are Bitpanda's public price chart, for the holdings you own, the one you open and MSCI World when you compare, and, once you add a Polymarket wallet, Polymarket's public Data API with that address and Frankfurter for the euro's rate. No key and nothing else about you goes with them.

## Set it up

1. Fork this repository. In **Settings, Pages**, set the source to **GitHub Actions**, and allow workflows in the **Actions** tab. Your app lives at `yourname.github.io/the-future/app/`.
2. In Bitpanda, **Account, API keys**, create a key with the **Read** scope only.
3. In your fork, **Settings, Secrets and variables, Actions**, add:
   - `BITPANDA_API_KEY`: the key
   - `SYNC_PASSPHRASE`: a passphrase of at least 12 characters
4. Run **Actions, Test and deploy to GitHub Pages, Run workflow** once. After that it runs every three hours and on every push to `main`. Each run also keeps the value history from the last one, so it reaches back further than Bitpanda's one year.
5. Open your copy of the app, tap **Connect Bitpanda**, enter the passphrase, choose a PIN.

Without the two secrets the workflow still deploys; the app then offers the demo with made-up numbers.

## Structure

```
lib/        the Flutter app
  projection.dart   the maths (monthly steps, returns per asset kind, raises, one-offs, inflation)
  snapshot.dart     what Bitpanda returned, and the usual monthly amount derived from it
  polymarket.dart   the Polymarket wallet, read live from Polymarket's Data API, in euros
  vault.dart        PBKDF2 and AES-GCM, shared with tools/snapshot.mjs
  state.dart        the plan, the lock, the filter, saved in the browser
  ui/, screens/     the interface
web/        the page shell: haptics.js (iPhone ticks), biometrics.js (passkey), devicekey.js (the browser's own key), manifest, icons
landing/    the landing page and the 404
tools/      sync.mjs (reads Bitpanda, seals), snapshot.mjs (the parsing), serve.mjs (local preview)
tests/      Node tests for the parsing and the sealing
test/       Dart tests for the maths, the vault and the state
docs/       the design direction and critique
```

## Develop

```bash
npm test                 # Node tests
flutter test             # Dart tests
flutter analyze
MSYS_NO_PATHCONV=1 flutter build web --release --base-href /the-future/app/ --no-web-resources-cdn
node tools/serve.mjs     # http://localhost:4173/the-future/  (landing) and /app/ (app)
```

## Good to know

- The projection is a calculation, not a forecast: the returns are assumptions you can change, taxes and fees are not included, and you can lose money. Not financial advice.
- The monthly amount is derived from your trades: what your buys cost, fees included, less what your sells brought, per calendar month in your time zone. It assumes a EUR account and may differ from your real deposits; the ruler overrides it.
- Not affiliated with Bitpanda.

## Licence

MIT, see [LICENSE](LICENSE).
