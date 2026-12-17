# Gopay iOS SDK — Example App

A self-contained demo of the whole Payments 4.0 flow. It fakes the merchant backend in-app, and
shows the SDK two ways: as a realistic e-shop checkout, and as a raw call-by-call console.

## Prerequisites

- Xcode 16.2 or later and an iOS 18.2+ simulator: the demo's project format and its iOS 18.2
  deployment target need them. The SDK itself needs only Xcode 14 (Swift 5.7); for the App Store
  you need Xcode 26, see the [main README](../README.md#requirements).
- Merchant credentials for the gateway you point the demo at.

## Running

From the repo root:

```bash
cp example/Config/Local.xcconfig.example example/Config/Local.xcconfig
open example/example.xcodeproj
```

Fill in `example/Config/Local.xcconfig` (see [Configuration](#configuration)), pick the `example`
scheme and Run (⌘R). You may also need to set your own signing team.

The `example` scheme is shared, so the app builds without opening Xcode:
`xcodebuild -project example/example.xcodeproj -scheme example -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' build`.

The demo uses the SDK from this checkout. `./scripts/demo-sdk-source.sh released` points it at the
released Swift package (the version in `GopaySDK.podspec`) and `./scripts/demo-sdk-source.sh local`
back; commit the project in `local`. `released` builds only while the demo uses nothing but
released API, so before a release that adds API it fails on the missing symbols. See
[the main README](../README.md#demo-app-against-the-released-sdk).

## Configuration

`example/Config/Local.xcconfig` is gitignored and holds the five values the demo needs.
[`Config/Demo.xcconfig`](Config/Demo.xcconfig) declares them with empty defaults and includes the
local file; the values reach the app through its Info.plist and are read in
[`DemoConfig.swift`](example/DemoConfig.swift).

```
GOPAY_DEMO_BASE_URL =
GOPAY_DEMO_CLIENT_ID =
GOPAY_DEMO_SHAREABLE_KEY =
GOPAY_DEMO_CLIENT_SECRET =
GOPAY_DEMO_GOID =
```

`GOPAY_DEMO_BASE_URL` picks the gateway. Leave it empty for the SDK's sandbox host, or set one of:

| Gateway | Base URL |
| --- | --- |
| Sandbox | `https:/$()/gw.sandbox.gopay.com/gp-gw/api/4.0/` |
| Production | `https:/$()/gate.gopay.com/gp-gw/api/4.0/` |

In an xcconfig a `//` starts a comment, even inside a value, hence the `$()` between the slashes.
A value runs to the end of the line; a missing trailing `/` is added.

`GOPAY_DEMO_CLIENT_SECRET` is a merchant secret, used here only by the in-app
`MerchantBackendSimulator`; never ship one in a real app.

## The launcher

The app opens on `RootView`: two destinations, and an environment badge.

- **Demo checkout** → `CheckoutView` — see below.
- **Developer sandbox** → `ContentView` — the four-section console.
- **3DS challenge on charge** picks the `challengePreference` every charge of both surfaces sends:
  Auto (default), Challenge or No challenge. A preference, not an order: the issuer decides.
- **Payment amount** picks what every payment of both surfaces charges: 1 Kč (default) or
  1 000 Kč. The checkout's demo discount follows it. Both amounts end in `00`, which the sandbox
  authorises; an amount ending in `04` it declines. GoPay told us that the sandbox asks for a 3DS
  challenge on the card `5443 2280 0024 0128` (12/28, 123) on a payment of more than 800 CZK or
  30 EUR, so try 1 000 Kč with that card (see "Testing on the sandbox" in the SDK README).
- The **environment badge** at the bottom shows the active gateway (`● SANDBOX
  gw.sandbox.gopay.com`). It is a read-only indicator: the environment comes from
  `GOPAY_DEMO_BASE_URL` and is fixed for the whole run, so point the demo somewhere else by
  editing `Local.xcconfig` and launching again. A value equal to the SDK's sandbox or production
  host reads as that environment; any other URL reads as Development.

## Demo checkout

A deliberately ordinary-looking checkout (`CheckoutView` / `CheckoutViewModel`) for a fictional
shop, with a real cart total, that exercises every payment method the SDK offers:

- **Credit or debit card** — `PaymentCardForm` (themed to match the shop) → `submitCardForm()` → a
  JWE → `chargeWithEncryptedCard(_:)`. The PAN never touches this app's code.
- **Apple Pay** — `chargeWithWallet()`, the wallet name shared with the Android demo. The row
  follows the device check alone (`canUseApplePay()`, the synchronous check a view body can
  read). The checkout does not ask for the wallet's configuration when it
  opens: `chargeWithWallet()` fetches it once the customer has picked Apple Pay, and a payment the
  wallet cannot pay is a banner on the same payment.
- **Saved card** — a known test card encrypted with `encryptCardData(_:)`, tokenized by
  `MerchantBackendSimulator` (simulating your server's `POST /cards/tokens`), then charged with
  `chargeWithCardToken(_:)`.
- **Bank transfer** — `getQrPaymentInfo(format: .png)` rendered as a scannable QR code plus account
  details, with a **Share** button that hands the QR image and a text summary to
  `UIActivityViewController`.

The checkout creates its payment and starts the session **when it opens**, as the web does, so
the SDK has the payment ready before the customer pays. Until then **Pay** is disabled, and it never
creates a payment itself; if opening fails, a banner with **Try again** opens it again. Leaving
without paying closes the session and nothing else: the payment stays `CREATED` and the gateway
times it out after an hour.

**Pay** runs every card-based method on the checkout's session through the same tail: charge,
then `awaitChargeState()`, which polls `getChargeState()` once a second, presents the verification
WebView whenever the charge carries a new 3DS `action.redirectUrl`, and returns the charge once it
is `SUCCEEDED`. A charge that ended `FAILED` arrives as `PAYMENT_006` with the charge attached;
one still undecided after 30 seconds as `PAYMENT_007`. The result screen shows success, failure
(with "Try another method"), or pending (with a manual refresh that waits again), plus a
collapsible "Developer details" JSON dump of the last `ChargePaymentResponse`.

A payment is single-use. After a decline the checkout closes the session and opens a new payment
at once, behind the result screen; the footer shows the number of the payment the checkout holds.
An error from before a charge existed, such as a closed Apple Pay sheet or a refused charge call,
is a banner on the same payment. After a closed 3DS challenge or a charge call whose answer was
lost, the checkout reads `getPaymentOutcome()` before it offers anything: a paid payment is the
result, a charge still waiting for 3DS is finished with `awaitChargeState()`, and only a failed
charge or a challenge the customer closed themselves gets a new payment. The bank transfer details
are read on the same payment, which can still be paid by card afterwards.

The **language picker** for the card form's labels sits inside the "Credit or debit card" row.
Twenty built-in languages plus a custom locale (`"xx"`, registered in `exampleApp.swift`) are
selectable there.

## Developer sandbox

Four sections, top to bottom. Sections 3 and 4 only appear once a session is live.

1. **Merchant backend (simulated)** — *Create payment on "server"* acquires a merchant token and
   creates a 1 CZK payment (`amount: 100`, minor units), filling in `payment_id`,
   `payment_secret` and `return_url`, the address the payment was created with, which 3DS
   verification watches for.
2. **Payment session** — *Start session* exchanges that pair for a payment-scoped JWT.
   *Close session* wipes the secret and token. *Restart session* closes the session first and
   drops its card token, JWE and 3DS link, so a start that fails leaves no session behind.
3. **Operations** — *Get status*, *Get Apple Pay info*, *Charge with Apple Pay*,
   *Get test card token (server)*, *Charge a payment*, *Get charge state*, *Await charge state*,
   *Handle 3DS verification*, *Get QR payment info*.
4. **Card form → JWE** — a **Theme** picker, a locale picker, `PaymentCardForm`,
   *Encrypt card → JWE*, and *Charge with encrypted card (JWE)*. *Encrypt card → JWE + metadata*
   makes the same JWE with `submitCardFormWithMetadata` and logs what the gateway knows about the
   card, or `cardMetadata: no metadata`. **Card details (BIN lookup)** submits the card form with
   `submitCardFormWithMetadata` and shows what the gateway knows about the card, corporate or not
   first; the form is emptied as by any submit, and the JWE is not used.

A 3DS redirect URL in the charge response enables **Handle 3DS verification**, which opens the
managed WebView. The gateway does not always answer the charge with the action: when it does not,
the console polls `getChargeState()` once a second for 20 seconds and enables the button as soon
as the action turns up, so the challenge window is not lost to hand-refreshing. An action without
a `redirect_url` keeps the watch going. A poll that fails
is logged and the watch carries on. After the verification returns, the gateway still answers
`PROCESSING` for a while, so the console polls the same way until the charge reaches `SUCCEEDED`
or `FAILED`, with the same cap. The link stays armed after a failed or dismissed verification, so
a refused presentation can be retried.

**Await charge state** is the SDK's own polling, `awaitChargeState()`, with the 3DS challenge run
automatically: every state read goes to the console, and so does the result, or `PAYMENT_006`
for a charge that ended `FAILED` and `PAYMENT_007` for one still undecided after 30 seconds.

The **Theme** picker switches between the themes in
[`ThemeShowcase.swift`](example/ThemeShowcase.swift). `Dark` and `Red` carry the palettes the web
card form ships, written out parameter for parameter; `Default` is the SDK untouched. The Android
demo carries the same three with the same values, so a parameter can be read side by side across
iOS, Android and the web. The web ships both palettes with an underlined field, which neither
mobile SDK carries, so the demos show the same colors and spacing in a bordered field.

Every result, or a `GopaySDKError` with its code, is logged into the **Response** box at the bottom.
A response is printed without its `payment_secret` and without the customer's `email` and
`phone_number`: each shows as `(hidden)`.
Each charge also logs the `browser_data` it sent, with the `ip` and `accept_header` the SDK fetched
from the gateway for it; the address is cut to its first two groups.

Apple Pay needs the Apple Pay capability and a Merchant ID entitlement added in Xcode, plus Apple
Pay in-app enabled for the merchant on the gateway. Completing a real authorization needs a
physical device with a test card in Wallet.

## Code references

- App entry: [`exampleApp.swift`](example/exampleApp.swift)
- Launcher + environment badge: [`RootView.swift`](example/RootView.swift)
- Gateway and credentials: [`DemoConfig.swift`](example/DemoConfig.swift),
  [`Config/Demo.xcconfig`](Config/Demo.xcconfig)
- Demo checkout: [`Checkout/CheckoutView.swift`](example/Checkout/CheckoutView.swift),
  [`Checkout/CheckoutViewModel.swift`](example/Checkout/CheckoutViewModel.swift),
  [`Checkout/BankTransferSheet.swift`](example/Checkout/BankTransferSheet.swift),
  [`Checkout/CheckoutResultView.swift`](example/Checkout/CheckoutResultView.swift)
- Developer sandbox: [`ContentView.swift`](example/ContentView.swift)
- Simulated backend (token, create payment, card tokenization):
  [`MerchantBackendSimulator.swift`](example/MerchantBackendSimulator.swift)

For SDK API details see the top-level [README.md](../README.md).
