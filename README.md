# Gopay iOS SDK (`GopaySDK`)

[![semantic-release: angular](https://img.shields.io/badge/semantic--release-angular-e10079)](https://github.com/semantic-release/semantic-release)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

iOS SDK for charging GoPay payments from a mobile app, for the GoPay Payments 4.0 API:
[API documentation](https://api-docs.gopay.com/en/api),
[OpenAPI specification](https://api-docs.gopay.com/spec/en/payments.yaml),
[releases on GitHub](https://github.com/gopaycommunity/gopay-ios-sdk/releases).

## Overview

This repository contains the official **Gopay iOS SDK** and a simple example app.

The SDK implements the **Payments 4.0** per-payment session model:

- **Per-payment authentication** — the merchant backend creates a payment and hands the app a
  `payment_id` + `payment_secret`; the SDK exchanges that pair for a short-lived, payment-scoped
  JWT (`grant_type=payment_credentials`). Credentials and tokens are kept **in memory only** and
  never persisted.
- **Apple Pay** charging with an SDK-managed sheet.
- **3DS / PSD2 verification** via an SDK-managed WebView.
- **JWE card encryption** (RSA-OAEP-256 + A256GCM) — the SDK turns card data into a JWE that your
  backend tokenizes; the SDK never calls the tokenization endpoint itself.
- A secure **SwiftUI card form** (`PaymentCardForm`) that keeps PAN/CVV inside the SDK.
- **Card metadata with the JWE**: `submitCardFormWithMetadata(formId:)` also returns the card's
  scheme, brand, debit or credit, issuer and issuer country.
- **Localized form labels** in 20 languages (device language, falling back to Czech), with
  per-form overrides and custom locale registration.
- **Concurrent payments** — multiple independent `PaymentSession`s, keyed by `payment_id`.
- **One API with the Android SDK** — the card charges, the wallet and the card form have the
  same names and shapes on both platforms since 2.2 (see [Shared API](#shared-api-with-android)).

The public library product is named **`GopaySDK`** and targets **iOS 13+**. The API is built on
Swift **async/await**.

---

## Requirements

- **iOS**: 13.0 or later
- **Swift**: 5.7 or later
- **Xcode**: 14 or later, the first with Swift 5.7

To ship to the App Store you need Xcode 26 anyway: App Store Connect has accepted only apps built
with it since April 28, 2026 ([Apple](https://developer.apple.com/news/upcoming-requirements/)).
The SDK is built and tested with Xcode 26.

---

## Installation

### Swift Package Manager (Xcode GUI)

- **File → Add Packages…**, enter `https://github.com/gopaycommunity/gopay-ios-sdk.git`, choose a
  version rule (e.g. **Up to Next Major**), and add the **`GopaySDK`** product to your app target.

### Swift Package Manager (`Package.swift`)

```swift
dependencies: [
    .package(url: "https://github.com/gopaycommunity/gopay-ios-sdk.git", from: "3.2.0")
],
targets: [
    .target(
        name: "YourApp",
        dependencies: [
            .product(name: "GopaySDK", package: "gopay-ios-sdk")
        ]
    )
]
```

### CocoaPods

The last version on CocoaPods is 3.2.0: CocoaPods Trunk is read-only from December 2, 2026, and
newer versions are released as a Swift package only. Use Swift Package Manager for anything newer.

```ruby
target 'YourApp' do
  use_frameworks!
  pod 'GopaySDK', '~> 3.0'
end
```

```bash
pod repo update
pod install
```

---

## How it works

```
When the checkout opens:

┌────────────┐   1. create payment (merchant creds)   ┌─────────────────┐
│  Your app  │ ─────────────────────────────────────▶ │  Your backend   │
│            │ ◀───────────────────────────────────── │ (merchant only) │
└────────────┘   2. payment_id + payment_secret        └─────────────────┘
      │
      │ 3. GopaySDK.shared.startPaymentSession(paymentId:paymentSecret:)
      ▼
┌──────────────────────────────────────────────────────────────────────┐
│ PaymentSession                                                         │
└──────────────────────────────────────────────────────────────────────┘

When the customer pays:

┌──────────────────────────────────────────────────────────────────────┐
│ PaymentSession  →  chargeWithCardToken / chargeWithEncryptedCard /     │
│                    chargeWithWallet / awaitChargeState /               │
│                    getStatus / getPaymentOutcome / getChargeState /    │
│                    handle3dsVerification / getQrPaymentInfo            │
└──────────────────────────────────────────────────────────────────────┘
```

Create the payment and start its session when the checkout opens, not when the customer taps Pay.
The SDK then has the payment ready before the customer pays, for a card and for a wallet button
alike. The hosted gateway on the web works the same way.

Payment **creation** uses merchant credentials and must happen on **your server** — the mobile SDK
never sees the merchant secret and cannot create payments. The example app includes a
`MerchantBackendSimulator` that fakes this server so the demo is self-contained; do not ship it.

---

## Your backend

The SDK charges a payment your server has created and settles nothing on its own. What your server
does, as the GoPay guide describes it
([Security and credentials](https://api-docs.gopay.com/en/docs/01-security.md),
[Payment states and lifecycle](https://api-docs.gopay.com/en/docs/02-payment-lifecycle.md),
[Saved cards](https://api-docs.gopay.com/en/docs/05-saved-cards.md),
[Events and webhooks](https://api-docs.gopay.com/en/docs/12-events-and-webhooks.md)). The paths are
relative to the gateway host, `https://gw.sandbox.gopay.com/gp-gw/api/4.0/` on the sandbox and
`https://gate.gopay.com/gp-gw/api/4.0/` in production (see [Environments](#environments)), the
same gateway the app talks to. A payment exists only on the gateway it was created on.

1. **Get a merchant access token** with `POST /oauth2/token`: your `client_id:client_secret` as
   HTTP Basic and a form body with `grant_type=client_credentials` and the scopes you need,
   `payment:write` and `payment:read`, plus `card:write` to save cards. The token is a JWT,
   currently valid for 15 minutes. The response gives its lifetime in seconds as `expires_in`, and
   the JWT carries the expiry as its `exp` claim, which the GoPay guide recommends reading to
   schedule the refresh. The client secret stays on your server; the app never sees it.
2. **Create the payment** with `POST /eshops/{goid}/payments`, under that token. The body needs
   `amount`, `currency`, `order_number`, `customer` and `callback`. `amount` is an integer in the
   currency's minor unit: 100.00 CZK is `10000`.
3. **Set `callback.return_url`.** It is required: according to the GoPay guide an absolute `http` or
   `https` URL with a host, at most 512 characters, without a fragment (`#…`). In our checks
   production refused a `return_url` that is not HTTPS with a 403 when the payment was created,
   while the sandbox accepted it. The GoPay
   [overview](https://api-docs.gopay.com/en/docs/00-overview.md) asks for a site on a hostname over
   HTTPS in development and production alike, and for an HTTPS `notification_url`. The 3DS screen
   closes when the challenge comes back to `return_url` (see [3DS verification](#3ds-verification)),
   so the URL does not have to serve anything to the app. A merchant without a website creates the
   payment with `https://gopay.com/sdk/charge-return`, which the SDK exposes as
   `GopaySDK.chargeReturnUrl`: the SDK closes its screen on it and never loads it.
   `callback.notification_url` is optional and gets a simpler notification of its own, a `GET` with
   the payment `id`; without it, that notification goes to the notification URL set up for your
   eshop, if there is one.
4. **Give the app `id`, `payment_secret` and the `callback.return_url`** you created the payment
   with, over your own authenticated HTTPS channel, nothing else; `id` is the payment id the SDK
   calls `paymentId`. The app passes the first two to `startPaymentSession` and the return URL to
   `awaitChargeState` or `handle3dsVerification`. The gateway no longer sends `return_url` with
   the charge, so the app gets it only from you. According to the GoPay guide, `payment_secret`
   must not be stored, logged or put in a URL. It does not expire; an operation the payment's
   state no longer allows, such as charging a paid payment, is refused, mostly with a 409.
5. **Settle the payment on the server.** What the app reports is not proof of payment. GoPay
   delivers `payments.*` events (`payments.paid`, `payments.canceled`, `payments.timeouted`) as
   webhooks: a signed `POST` to the notification endpoint it sets up for your eshop through
   `integration@gopay.com`, not to `notification_url`. It sends as webhooks only the event types set
   up for your eshop, which you name in the same request
   ([Events and webhooks](https://api-docs.gopay.com/en/docs/12-events-and-webhooks.md)).
   Acknowledge with any `2xx`, verify the `X-GoPay-Signature` header as GoPay recommends, skip an
   event whose `id` you have already processed, and read the payment with `GET /payments/{id}`: an
   event carries only identifiers. The GoPay guide treats the webhook as the authoritative signal. A
   payment nobody charges times out, after one hour by default.
6. **Save a card, if you need to,** by exchanging the JWE from the card form for a permanent token
   with `POST /cards/tokens` (merchant scope `card:write`). Tokenization is off until GoPay enables
   it for you through `integration@gopay.com`. A JWE is single-use: it pays one charge or makes one
   token, not both. An Apple Pay payload cannot be tokenized.

The example app's [`MerchantBackendSimulator`](example/example/MerchantBackendSimulator.swift)
makes the token, payment and tokenization calls from the app, so that the demo runs on its own.
Read it as a sketch of these requests; the merchant secret it needs must never ship in an app.

The app can read the outcome too, with `getPaymentOutcome()` (see
[Reading the result](#reading-the-result)): after it comes back to the foreground during a
payment, or after a charge call ended with a network error. That is for the screen the user sees;
what your server learns from the webhook and `GET /payments/{id}` settles the order.

One payment is paid one way: in the app with the SDK, or on GoPay's hosted gateway, the address in
the payment's `gw_url` (`gatewayUrl` in `PaymentDetails`). GoPay does not support both on the same
payment at once. Do not charge from the SDK a payment the customer has opened on the hosted
gateway, and do not send them there with a payment the SDK is charging: the charge can fail, and
its state may not be there to read. To offer the other way, create a new payment.

---

## Quick start

Your backend creates the payment when the checkout opens and hands the app its `id` (the API's
`payment_id`), `payment_secret` and the return URL; the calls it makes are in
[Your backend](#your-backend).
Cards to try are in [Testing on the sandbox](#testing-on-the-sandbox).

### Initialize

Initialize once on app start. `clientId` + `shareableKey` are safe to embed: they authorize only the
public endpoints (`GET /cards/public-key`, `GET /cards/browser-data`) and cannot charge by
themselves. They are still needed to encrypt a card and for every charge whose `BrowserData` does
not already carry both `ip` and `acceptHeader`, because the charge fetches those first; without
them it throws `AUTH_011`.

```swift
import GopaySDK

GopaySDK.shared.initialize(
    with: GopayConfig(
        environment: .sandbox,                 // or .development(baseUrl:) / .production
        clientId: "<your-client-id>",
        shareableKey: "<your-shareable-key>",
        debugLoggingEnabled: true,              // Debug builds only, see "What your app must do"
        errorCallback: { error in print("GopaySDK error:", error) }
    )
)
```

A request to the gateway waits 30 seconds for the next data before it fails with `NETWORK_001`;
pass `requestTimeout`, in seconds, to change that.

**Calling `initialize` again is safe.** React Native does it on every reload. With the same
connection (the environment, including the base URL of a development one, `clientId`,
`shareableKey`, the request timeout and `debugLoggingEnabled`) the SDK keeps its open payment
sessions and sends no second `init` event; only the new `errorCallback`, `locale` and
`customLocales` take effect (the new `customLocales` replace the old ones), for the sessions
started before too. With a different connection the
SDK switches and closes every open payment session, as `closeAllPaymentSessions` does; a call on
such a session fails with `AUTH_013`, as after `close()`, and `startPaymentSession` for the same
payment starts a new one. The old sessions are closed in the background, so a call on one
fails once that close has run; `closeAllPaymentSessions` waits for it.

`GopaySDK.version` returns the SDK's own version (e.g. `"3.0.0"`) — a compiled-in constant rather
than an Info.plist lookup, since under SPM the SDK links statically into the host app and
`Bundle(for:)` would otherwise report the *host app's* version instead.

---

### Show the card form and charge

The first card payment needs the keys above and a payment your backend has created.
`startPaymentSession` opens the payment's session when the checkout appears. When the customer
taps Pay, `submitCardForm` encrypts the card `PaymentCardForm` collected into a JWE,
`chargeWithEncryptedCard` sends the charge and `awaitChargeState` waits for the result: it polls
the charge once a second, as GoPay recommends, runs the 3DS challenge in an SDK-managed WebView
when the bank asks for one, and returns the charge once it is `succeeded`.

```swift
import SwiftUI
import GopaySDK

struct CheckoutView: View {
    // paymentId, paymentSecret and returnUrl (its callback.return_url) come from YOUR backend,
    // which creates the payment when the checkout opens.
    let paymentId: String
    let paymentSecret: String
    let returnUrl: URL
    /// Your navigation away from the checkout.
    let onLeave: () -> Void

    @State private var session: PaymentSession?
    @State private var isOpening = false
    @State private var isPaying = false
    @State private var isClosed = false
    @State private var isCardValid = false
    @State private var status = ""

    var body: some View {
        VStack(spacing: 16) {
            // .live shows a field's localized error once the user is done with it.
            PaymentCardForm(validation: .live, isValid: $isCardValid)
            Button("Pay") { Task { await pay() } }
                .disabled(session == nil || isPaying || !isCardValid)
            Text(status)
            Button("Back") { Task { await leave() } }
                .disabled(isPaying)
        }
        .padding()
        // Every way out goes through leave(), so the system's back button and swipe are off.
        .navigationBarBackButtonHidden()
        // The session starts with the checkout, not with the Pay button. In a task of its own:
        // a screen that covers the checkout cancels a `.task`, and the start with it.
        .onAppear { Task { await open() } }
    }

    /// Starts the session of the checkout's payment, once.
    private func open() async {
        guard session == nil, !isOpening, !isClosed else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            let started = try await GopaySDK.shared.startPaymentSession(
                paymentId: paymentId,
                paymentSecret: paymentSecret
            )
            // The customer left while the session was starting: nothing else would close it.
            guard !isClosed else { return await started.close() }
            session = started
        } catch {
            print("GoPay session failed:", error)   // the code is for your log, not the user
            status = "The payment could not start"
        }
    }

    /// Closes the session once the payment is over and when the customer leaves. Not in
    /// `.onDisappear`: the 3DS screen covers the checkout while the payment is still running.
    private func close() async {
        isClosed = true
        let closing = session
        session = nil
        await closing?.close()   // wipes the secret + token from memory
    }

    private func leave() async {
        await close()
        onLeave()
    }

    /// Runs the payment on the checkout's session and tells the user how it went.
    private func pay() async {
        guard let session, !isPaying else { return }
        isPaying = true   // before the first await, so a second tap finds it set
        defer { isPaying = false }
        status = await charge(session)
    }

    private func charge(_ session: PaymentSession) async -> String {
        let jwe: String
        do {
            // The card the form holds, encrypted into a JWE; the form empties itself.
            jwe = try await GopaySDK.shared.submitCardForm()
        } catch let error as GopaySDKError where error.code == .validationCardFormEmpty {
            return "Enter your card"
        } catch let error as GopaySDKError where error.code == .validationInvalidInput {
            return "Check the card details"
        } catch {
            // Anything else, such as the key not being fetched, leaves the card in the form.
            return "Could not reach GoPay, try again"
        }
        var charged = false
        do {
            _ = try await session.chargeWithEncryptedCard(jwe)
            charged = true
            _ = try await session.awaitChargeState(AwaitChargeOptions(returnUrl: returnUrl))
            await close()   // the payment is over
            return "Paid"
        } catch let error as GopaySDKError {
            // The code is for your log, not the user.
            print("GoPay payment did not complete:", error)
            switch error.code {
            case .paymentDeclined:
                // The charge ended failed. error.chargeState carries it, with failReason when the
                // gateway sends one. The payment is over: paying again needs a new payment, which
                // the parent hands this view as a new paymentId and paymentSecret, with
                // `.id(paymentId)` so the view starts again.
                await close()
                return "Payment declined"
            case .paymentTimeout, .paymentCancelled:
                // Still undecided after 30 s, or the user closed the 3DS screen: the charge was
                // sent, so read its state again or ask your backend before offering a new
                // payment (see Reading the result).
                return "The payment is being processed"
            case _ where error.code.rawValue.hasPrefix("NETWORK_")
                && (charged || (error.httpStatus ?? 500) >= 500):
                // A NETWORK_* after the charge went out, or one without a 4xx answer, leaves
                // the result unknown: see After a network error before offering to pay again.
                return "The payment result is not known yet"
            default:
                return "The payment failed"
            }
        } catch {
            return "The payment was cancelled"   // CancellationError: the task was cancelled
        }
    }
}
```

That is the whole of a card payment in the app. Your backend creates the payment and settles it;
what the app reports is not proof of payment (see [Your backend](#your-backend)). The session
starts when the checkout opens, so the SDK has the payment ready before the customer pays, and a
session that cannot start leaves the card in the form. A wallet button and a saved card charge the
same session. A payment is paid once: after a declined charge, ask your backend for a new payment
and start its session right away. Close the session when the payment is over and when the customer
leaves the checkout, not in `.onDisappear`: the 3DS screen covers the checkout while the payment
is still running on the session. `PaymentCardForm` also works without a payment and a session;
that is for encrypting a card to tokenize and save it (see [Card form → JWE](#card-form--jwe)).
The manual path, `getChargeState()` and `handle3dsVerification`, stays available; both are in
[Reading the result](#reading-the-result).

`startPaymentSession` authenticates eagerly, so invalid credentials throw right away
(`GopaySDKError` with code `AUTH_010`, only when the gateway rejects the pair with a 400, 401 or
403). Any other failure keeps its own code: offline is `NETWORK_004`, a 5xx is `NETWORK_003`, and so on
(see [Error handling](#error-handling)), so do not ask your backend for a new payment over it.
At most one live session per `payment_id` exists at a time; reuse it via
`await GopaySDK.shared.getPaymentSession(paymentId)`. `session.close()` wipes the in-memory secret
and token and unregisters the session.

When a session starts, the SDK also tells GoPay that the iOS SDK, and which version of it,
works with the payment, and GoPay sets the payment's language from the languages set on the
device: the one ranked highest among those GoPay supports, or English. Nothing to configure.
`startPaymentSession` returns once GoPay has been told about the session, so a charge made right
after it never overtakes that request; the start gives up waiting after 10 seconds without an
answer. If the request fails, as it does for a payment that is no longer `CREATED`, nothing throws
and `errorCallback` is not called. This is why the session starts when the checkout opens: the SDK
gets the payment ready while the customer is still choosing how to pay.

#### Charging a saved card token instead

When your backend has saved the card as a token (`POST /cards/tokens`, step 6 under
[Your backend](#your-backend)), the same session charges the token in place of the JWE, and
everything after the charge stays as above:

```swift
_ = try await session.chargeWithCardToken(cardToken)
```

Card tokenization is off until GoPay enables it for you through `integration@gopay.com`. The card
form path above needs no such step.

---

## `PaymentSession` API

All methods are `async throws` and run through the session's payment-scoped token (re-acquired
automatically once on a 401).

```swift
// Status
let details = try await session.getStatus()                 // GET /payments/{id}
print(details.state, details.amount, details.currency)

// Charge state
let charge = try await session.getChargeState()             // GET /payments/{id}/charge

// Charge state polled to a result, with the 3DS challenge run on the way (see Reading the result)
let result = try await session.awaitChargeState(AwaitChargeOptions(returnUrl: returnUrl))

// The payment's outcome in one read, without waiting (see Reading the result)
let outcome = try await session.getPaymentOutcome()          // GET /payments/{id}

// Charges, one call each (see below)                       // POST /payments/{id}/charge
_ = try await session.chargeWithCardToken(token)
_ = try await session.chargeWithEncryptedCard(jwe)
_ = try await session.chargeWithWallet()                    // the Apple Pay sheet
_ = try await session.charge(request)                       // a ChargePaymentRequest built by hand

// QR (bank transfer) info
let qr = try await session.getQrPaymentInfo(format: .png)   // GET /payments/{id}/qr-payment/info

// Wallet config (chargeWithWallet fetches it itself; only for building an Apple Pay sheet manually)
let appInfo = try await session.getWalletInfo()             // GET /payments/{id}/apple-pay/app-info

// Browser data as the charge will send it (charge() runs this step itself)
let browserData = try await session.completeBrowserData(await BrowserData.deviceDefault())
```

According to the GoPay guide ([QR Payment](https://api-docs.gopay.com/en/docs/08-qr-payment.md)),
a QR is available only for payments in CZK and EUR, the gateway refuses it for another currency
with HTTP 409, and requesting it extends the payment's timeout to four days without changing its
state. A transfer creates no charge the app can wait for: GoPay charges the payment when the money
arrives, your backend learns it from the `payments.paid` webhook, and the app reads the state with
`getStatus()`.

`getWalletInfo()` and `chargeWithWallet()` are the wallet's names shared with the Android SDK.
The platform names of 2.x, `getApplePayInfo()` and `chargeWithApplePay()`, do the same and are
deprecated.

The enums the gateway answers with (`ChargeState`, `ChargeActionType`, `Emv3dsState`, `CardScheme`,
`PaymentState`, `Currency`) each have an `unknown` case: a value added after this SDK shipped decodes
as `unknown` instead of failing the response, and the original value goes to the debug log.

### Charging with Apple Pay

```swift
guard await GopaySDK.isWalletAvailable() else { /* hide the Apple Pay button */ return }

do {
    _ = try await session.chargeWithWallet()                 // presents the Apple Pay sheet
    let result = try await session.awaitChargeState(         // polls; presents the 3DS WebView
        AwaitChargeOptions(returnUrl: returnUrl)             // callback.return_url, from your backend
    )
    print("Charge state:", result.state)                     // succeeded
} catch let error as GopaySDKError where error.code == .paymentDeclined {
    print("The charge failed:", error.chargeState?.failReason ?? error.message)
} catch let error as GopaySDKError where error.code == .paymentTimeout {
    print("Still undecided; ask your backend for the payment's state before offering it again")
} catch let error as GopaySDKError where error.code == .paymentVerificationUnreachable {
    print("The 3DS challenge never reached the user; charge again for a fresh redirect")
} catch let error as GopaySDKError where error.code == .paymentCancelled {
    // The sheet or the 3DS screen closed early, but a charge may already be through:
    // read getChargeState() before offering the payment again (see Reading the result).
} catch {
    print("Charge failed:", error.localizedDescription)
}
```

`chargeWithWallet` derives the required `browser_data` from the device automatically; pass your
own `BrowserData` if you have more accurate values. When Apple Pay cannot be used it throws
`PAYMENT_004` (hide the button and offer another method); a token the SDK cannot use, such as the
empty one the iOS Simulator returns, is `PAYMENT_003`. A charge that fails keeps its own code.

Show the Apple Pay button by the device check alone, and ask for the wallet's configuration only
once the customer has picked the wallet. `chargeWithWallet()` fetches it itself, so you do not call
`getWalletInfo()` when the checkout opens. A payment the wallet cannot pay then fails before a
charge exists: show the error and keep the payment and its session.

`isWalletAvailable()` is `async` because its Android counterpart has to ask Play services; on iOS
it answers what `canUseApplePay()` answers, a synchronous check you can keep using from a view
body. It never throws on either platform: where the SDK cannot tell, the answer is `false`. Both say whether the device can pay with Apple Pay; the cards saved in the Wallet are not
checked, and the sheet guides a user without one to add it.

#### Setting up Apple Pay

The sheet works only once your app and GoPay are set up for it. The steps are in the GoPay guide,
[Setting up Apple Pay, In the merchant's application](https://api-docs.gopay.com/en/docs/06-apple-pay-setup.md);
in short, you create two Apple Merchant IDs, one for the sandbox and one for production, send them
to GoPay through `integration@gopay.com`, turn the certificate signing request GoPay sends for each
into a Payment Processing Certificate and send it back, and turn on Apple Pay for the app with both
Merchant IDs, in its App ID and in Xcode under Signing & Capabilities. A certificate is valid for 25
months; before it expires, ask GoPay for a new CSR. How the app pays is in GoPay's
[Paying with Apple Pay](https://api-docs.gopay.com/en/docs/06-apple-pay.md).

The SDK has no Apple Pay settings of its own: the Merchant ID, the card networks and the amounts
on the sheet come from the gateway for each payment (`GET /payments/{id}/apple-pay/app-info`). The
Merchant ID the gateway sends has to be one of those in your app's Apple Pay entitlement, otherwise
the sheet cannot be shown and the call throws `PAYMENT_004`.

In the iOS Simulator the sheet comes back without a usable payment token, so the call ends with
`PAYMENT_003`. Test on a device signed in with an Apple Pay sandbox tester account, see Apple's
[Apple Pay sandbox testing](https://developer.apple.com/apple-pay/sandbox-testing/).

### Browser data / User-Agent

`BrowserData.deviceDefault()` is `async` because `user_agent` is read from a real, hidden
`WKWebView` (`navigator.userAgent`) rather than synthesized — the value the issuer sees in the 3DS
AReq then matches, byte for byte, the WebView that actually renders the challenge
(`GopayChargeVerificationViewController`). The lookup runs once per process: the result is cached,
concurrent callers share one in-flight resolution, and `initialize(with:)` prewarms it so the first
charge doesn't pay the WebView-construction latency. If the lookup ever fails, it falls back to
`BrowserData.syntheticUserAgent()` — a plausible UA built from `UIDevice` — rather than sending
`nil`.

```swift
let browserData = await BrowserData.deviceDefault()
```

The gateway also requires `ip`, and the device cannot know its own public address, so every
`charge(_:)` on a session first calls `GET /cards/browser-data` with the SDK's `clientId` and
`shareableKey` and fills in `ip` and `accept_header` from the answer; `javascript_enabled` is
sent as `true`, because the challenge runs in a WebView with JavaScript on. The request carries
the WebView's User-Agent, so the gateway sees the same browser as the issuer later does in the
AReq and in the challenge. `user_agent` itself never comes from the answer: a `BrowserData` you
build without a `userAgent` gets the WebView's User-Agent filled in before the fetch, with a
warning in the debug log, because the SDK's own HTTP User-Agent would fail that comparison. Only
fields that are still `nil` are filled: a value you set on `BrowserData` stays, and when `ip` and
`accept_header` are both set the gateway is not asked. When the fetch fails the charge is not
sent; the error carries the underlying code (`NETWORK_002` for an HTTP 4xx, `NETWORK_003` for a
5xx, one of the transport codes when no response came, `AUTH_011` when the config has no
`shareableKey`, or whatever else the fetch produced) with the original error as `underlying`.
`session.completeBrowserData(_:)` runs the same step on its own when you want to log what goes
out; pass its result to the charge unchanged.

### Charging with a card token

When the user enters a card, the SDK encrypts it to a JWE (see below) that **your backend**
tokenizes via `POST /cards/tokens`. Your backend returns a card token, which you charge with:

```swift
_ = try await session.chargeWithCardToken(cardToken, challengePreference: .auto)
let result = try await session.awaitChargeState(   // polls, runs the 3DS challenge, returns succeeded
    AwaitChargeOptions(returnUrl: returnUrl)       // callback.return_url, from your backend
)
```

### Charging with an encrypted card (JWE)

If you don't need a reusable card token, charge the JWE directly with the `ENCRYPTED_CARD`
input — this skips the server-side `POST /cards/tokens` round-trip. Encrypt the card (via
`submitCardForm()` or `encryptCardData(_:)`, see below) and pass the resulting JWE:

```swift
let jwe = try await GopaySDK.shared.submitCardForm()   // or encryptCardData(_:)
_ = try await session.chargeWithEncryptedCard(jwe, challengePreference: .auto)
let result = try await session.awaitChargeState(   // polls, runs the 3DS challenge, returns succeeded
    AwaitChargeOptions(returnUrl: returnUrl)       // callback.return_url, from your backend
)
```

Both helpers take an optional `browserData`, derived from the device when left out, and an
optional `challengePreference`, and both return the first charge state, which you can read
instead of waiting: a `redirect_url` in `action` is the 3DS challenge for `handle3dsVerification`,
the manual path below. They are `charge(_:)` with the request built for you; to set anything the
helpers do not take, build a `ChargePaymentRequest` with `.cardToken(...)` or
`.encryptedCard(...)` and pass it to `charge(_:)`:

```swift
let request = ChargePaymentRequest.encryptedCard(
    jwe,
    browserData: await BrowserData.deviceDefault(),
    challengePreference: .auto
)
_ = try await session.charge(request)
```

### 3DS verification

`handle3dsVerification(redirectUrl:returnUrl:presenting:)` opens the challenge in an SDK-managed
WebView and suspends. Pass it the address your backend created the payment with
(`callback.return_url`), which the app gets from its backend together with `payment_id` and
`payment_secret`; the ACS comes back to it when the challenge is done. The charge response does not
carry it: `ChargePaymentResponse.returnUrl` of 2.x is gone in 3.0. Without a
usable one (`nil`, blank, or not an `http(s)` address with a host) the SDK waits for
`GopaySDK.chargeReturnUrl` instead, and then the payment has to be created with that address,
otherwise the screen never closes on its own. The return URL should carry no fragment (`#…`): what
the gateway appends lands in front of it, and the address no longer matches.

It has three ends, not two:

- **Answered** — the ACS navigates to the return URL, or to an address that continues it with
  `/`, `?`, `#` or `&`, which the WebView intercepts without loading, and the call returns
  normally. `https://shop.example/ret` is not matched by `https://shop.example/return`. Read the outcome with
  `getChargeState()`; the SDK does not decide whether the payment went through.
- **Closed** — the screen closed before the challenge returned, which throws `GopaySDKError` with
  `paymentCancelled` (`PAYMENT_011`), whether the user closed it or something other than the SDK
  did, such as your app's navigation after the return from the bank. The user may have answered
  the challenge first, so read the charge before offering to pay again; the next verification
  can start right away.
- **Unreachable** — the challenge never reached the user, so there was nothing for them to
  answer: the page never drew, for instance because the redirect URL has already been retired or
  is not an `http(s)` address, the screen could not be presented because the previous one was
  still animating away, or the challenge asked to hand off to a banking app and nothing on the
  device opened it. It throws `GopaySDKError` with `paymentVerificationUnreachable`
  (`PAYMENT_010`); when the page answered with an error status, `httpStatus` carries it.
  Charging again is the right answer to a dead redirect URL, a refused presentation can be
  retried as soon as the screen is free, and a hand-off nobody took usually means the banking
  app is not installed, so offer the user another way to authorize. This is the case that used
  to arrive as a dismissal, so hosts ticked the verification off as handled and let the payment
  lapse.

Anything that breaks *after* the challenge has drawn ends as `PAYMENT_011` too, because by then
only `getChargeState()` can say whether the issuer authorised the payment. Cancelling the task
that awaits the call is not `PAYMENT_011`: it closes the screen and throws `CancellationError`.
Only one verification runs per process at a time; a second one throws
`paymentVerificationInProgress` (`PAYMENT_008`). When the challenge ends, the SDK closes its screen
through the view controller that presented it, so anything your app has shown on top of the 3DS
screen in the meantime, such as an app lock or an alert, closes with it.

```swift
// The redirect from the charge response, the return URL from your backend.
guard let url = charge.action?.redirectUrl.flatMap(URL.init(string:)) else { return }
do {
    try await session.handle3dsVerification(redirectUrl: url, returnUrl: returnUrl)
} catch let error as GopaySDKError where error.code == .paymentVerificationUnreachable {
    retryCharge()
    return
} catch let error as GopaySDKError where error.code == .paymentCancelled {
    // Closed before it returned. The challenge may still have been answered, so the charge
    // below, not this error, says how the payment ended.
}
let result = try await settle(session)   // the manual path, see Reading the result
```

### Reading the result

A charge is decided only once its state is `succeeded` or `failed`; `actionRequired` means a 3DS
challenge is waiting, and `requested` and `processing` mean the gateway has not decided yet, which
can take a while after a 3DS challenge. `unknown` is a state this SDK does not know, so treat it
like `processing`. GoPay recommends reading the state once a second and treating the webhook it
sends your backend as the authoritative signal
([Payment states and lifecycle](https://api-docs.gopay.com/en/docs/02-payment-lifecycle.md)).
There are two ways to wait:

**`awaitChargeState`**, the SDK's own polling, mirrored on Android. It reads
`GET /payments/{id}/charge` at once and then `interval` after each answer (1 s by default), runs
the 3DS challenge when the gateway asks for one, and returns the charge once it is `succeeded`:

```swift
do {
    let charge = try await session.awaitChargeState(AwaitChargeOptions(
        returnUrl: returnUrl,                    // callback.return_url, for the 3DS challenge
        onStateChange: { charge in show(charge.state) }
    ))
    // charge.state == .succeeded
} catch let error as GopaySDKError where error.code == .paymentDeclined {
    // PAYMENT_006: the charge ended failed. error.chargeState is the charge, and
    // error.chargeState?.failReason says why when the gateway sends a reason; the message is then
    // "Charge failed: <fail_reason>", without one only "Charge failed". The payment is over; a
    // retry means a new payment.
} catch let error as GopaySDKError where error.code == .paymentTimeout {
    // PAYMENT_007: still requested / processing / unknown, or actionRequired without a new
    // address, after initialTimeout (30 s by default). Not a result: error.chargeState is the
    // last state read. Read getChargeState() later, or wait for the webhook on your
    // backend, before offering a new payment.
} catch let error as GopaySDKError where error.code == .paymentCancelled {
    // PAYMENT_011: the 3DS screen closed before it finished. The challenge may still have
    // been answered, so read getChargeState() before offering the payment again.
}
```

`AwaitChargeOptions` has the matching options on both platforms (milliseconds on Android):
`interval` (1 s) and `initialTimeout` (30 s), in seconds; `threeDSMode`, `.automatic` by default,
where the SDK opens `handle3dsVerification` with the options' `returnUrl` and `presenting` (`nil`
finds the topmost view controller) and polls on once it returns, or `.manual`, where the SDK only
reports the redirect and polls on while you run the challenge; `onStateChange`, called on the
main actor with every state read, the last one included; and `onActionRequired`, called once per
new `redirect_url`. The initial timeout covers `requested`, `processing` and `unknown` and is
lifted the first time the charge reports `actionRequired` with a redirect URL, because a
challenge takes as long as the user needs; in `.automatic` it starts again once the challenge
returns, so a gateway that never decides after it still ends in `PAYMENT_007`, while in `.manual`
it stays lifted. A failed read or a failed challenge ends the call with that error unchanged
(`NETWORK_*`, `PAYMENT_012` when the payment has no charge, `PAYMENT_010`, `PAYMENT_011`,
`AUTH_013`); a `NETWORK_*` there does not mean the payment failed (see
[After a network error](#after-a-network-error)), and cancelling the awaiting task stops the
polling, closes a challenge that is up and throws
`CancellationError`. Two calls on the same session poll independently; only one of them can open
the challenge, the other ends with `PAYMENT_008`.

**The manual path**: after a charge, and again after `handle3dsVerification` returns or throws
`PAYMENT_011`, read the state with `getChargeState()`. Keep asking while it is `requested`,
`processing` or `unknown`; stop after a limit of your own and leave the payment to your backend
then.

```swift
func settle(_ session: PaymentSession) async throws -> ChargePaymentResponse {
    for _ in 0..<60 {
        let charge = try await session.getChargeState()
        switch charge.state {
        case .succeeded, .failed, .actionRequired:
            return charge
        case .requested, .processing, .unknown:
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
    throw PaymentStillPending()   // your own error: ask your backend later
}
```

A charge that comes back in `actionRequired` with `action?.redirectUrl` needs
`handle3dsVerification`; call `settle` again once it returns. When no charge went out, for
instance after an Apple Pay sheet closed without paying, `getChargeState()` throws `PAYMENT_012`
(`paymentNotFound`, HTTP 404), on either path. Your backend, not the app, decides whether the
order is paid (see [Your backend](#your-backend)).

**`getPaymentOutcome`** reads the payment once with `GET /payments/{id}` and says how it stands,
without waiting. Use it where the app needs an answer now rather than a result: when it comes
back to the foreground after the user left it during the payment, or after a charge call ended
with a network error. `outcome` is one of four, decided by the payment's state first and by its
charge only while the payment is still open:

| `outcome` | When |
| --- | --- |
| `paid` | The payment is `paid`, `authorized`, `refunded` or `partiallyRefunded`, or it is still open and its charge `succeeded`. A refunded payment stays `paid` whatever its charge says |
| `declined` | The charge `failed`; the payment is over, a retry means a new payment |
| `undecided` | The payment is still open and its charge is `requested`, `processing`, `actionRequired` or in a state this SDK does not know: wait for it with `awaitChargeState`. Without a charge, the payment is in a state this SDK does not know: read it again later, or ask your backend |
| `notCharged` | Nothing was charged. On a payment that is `created` or `paymentMethodChosen` no charge exists: charge it, after a lost answer with the same JWE while it is valid. On a payment that is `canceled` or `timeouted` the payment is over, with any charge it had released: a retry means a new payment |

`payment` is the whole answer, as `getStatus()` returns it, and `charge` the charge in it, which
carries only its `id` and `state`; read `getChargeState()` for its `failReason`. A payment that
does not exist throws `PAYMENT_012`. The webhook to your backend stays the authoritative
signal.

The SDK keeps nothing on disk, and a payment in progress does not survive the app being
terminated, which happens above all while the user is away in a banking app during 3DS. Keep only
the payment `id`, never `payment_secret`, and when the app comes back with an `id` but no result,
ask your backend for the payment's state before offering to pay again.

---

## Card form → JWE

`PaymentCardForm` keeps PAN/CVV inside the SDK. Submitting it returns a **JWE** (RFC 7516) that you
forward to your backend for server-side tokenization — the SDK never calls `/cards/tokens`.

```swift
import SwiftUI
import GopaySDK

struct PaymentView: View {
    @State private var isCardValid = false

    var body: some View {
        VStack(spacing: 16) {
            PaymentCardForm(isValid: $isCardValid)

            Button("Pay") {
                Task {
                    do {
                        let jwe = try await GopaySDK.shared.submitCardForm()
                        // POST `jwe` to your backend, which calls POST /cards/tokens and
                        // returns a card token you then charge with session.charge(...).
                    } catch {
                        print("Encryption failed:", error)
                    }
                }
            }
            .disabled(!isCardValid)
        }
        .padding()
    }
}
```

`encryptCardData(_:)` takes the card as plain values, so the code that calls it holds the card
data. The GoPay guide ([PCI DSS scope](https://api-docs.gopay.com/en/docs/01-security.md)) says
the merchant's code must not collect cardholder data itself, and the SAQ-A it names is for an
integration where the SDK collects the card. Take the card with `PaymentCardForm`. Before you
collect a card in your own code and pass it to `encryptCardData(_:)`, confirm with GoPay at
`integration@gopay.com` that your integration may do so and which PCI DSS scope it puts you in.

```swift
let jwe = try await GopaySDK.shared.encryptCardData(
    GopayCardData(cardPan: "...", expMonth: "12", expYear: "30", cvv: "123")
)
```

`PaymentCardForm` accepts a `PaymentCardFormTheme` and a `formId` (when multiple forms are on screen,
pass the same `formId` to `submitCardForm(formId:)`). This is the card form model both SDKs share
since 2.2: the form holds the card under its `formId`, `GopaySDK.shared.submitCardForm(formId:)`
turns it into a JWE and `clearCardFormData(formId:)` drops it, with the same three `validation`
modes on both platforms. Keep one live form per `formId`. Of two forms on screen under the same
ID, the one that appeared last is read and writes `isValid`; the other one is ignored while it is
covered. When the last one leaves, the one under it is read again, with what it shows. A sheet
over a screen with a form still needs its own ID if both forms should be usable at once.

**The form accepts Visa, Visa Electron, Mastercard and Maestro.** A card number of any other
brand is refused like a number that fails the Luhn check: the form shows the same error at the
same moment, and `submitCardForm` throws `validationInvalidInput` (`VALIDATION_007`).
`encryptCardData` does not check the brand. The Android form accepts the same brands.

The card number, the expiration and the CVV take the digits 0 to 9 only; digits of other scripts
are dropped as they are typed or pasted, and `encryptCardData` refuses them with
`VALIDATION_007`.

**Autofill is off unless you turn it on.** The card number and the expiration declare no content
type, so iOS does not offer a saved card for them, and no field is autocorrected or spell-checked.
iOS has no per-field switch that stops the keyboard learning from what is typed, so unlike the
Android form, this one cannot ask for that. Pass `allowsAutofill: true` to let the card number and
the expiration (iOS 17 and later) offer saved cards; the CVV is never offered. The Android form
has the same `allowsAutofill`, off by default. Either way every field stays readable to VoiceOver
with its label: the card number is read out as typed, so the user can check it, and the CVV is
announced as a secure field.

The SDK clears the form's card data from memory after a successful `submitCardForm()` and when
the form disappears — so call `submitCardForm()` while the form is on screen and forward the
JWE promptly. **The visible fields are emptied too**: after a successful `submitCardForm()` the
form returns to its pristine state, so the user sees an empty card form and your own UI should
move on rather than wait for further input. Treat the moment the JWE exists as the start of the
payment: switch the screen to a "payment in progress" state, with the pay button disabled and the
form out of reach, and keep it there until the charge is decided. A second charge on a payment
that already has one is refused with `PAYMENT_013`; the first charge stands, so read its state
rather than charging again. The emptied form is not an invitation to type the card again, and the
card cannot be shown again: the SDK keeps no copy of it. A failed encryption leaves everything as
the user typed it, since nothing has been authorized yet.

**One submit per form at a time.** While `submitCardForm()` or `submitCardFormWithMetadata()`
runs for a form, the form's fields are read-only, so the JWE is made from the card the user
sees. A second call for the same form in that time does not encrypt again: it waits for the
first and gets its result, the same JWE or the same error. A `submitCardFormWithMetadata()` that
joins a running `submitCardForm()` gets that JWE and looks up the card's metadata itself; a
`submitCardForm()` that joins a running `submitCardFormWithMetadata()` gets the JWE alone. Each
call reports its own error to `errorCallback`. A double tap on the pay button therefore gives
one JWE and one charge, but keep the button disabled while the call runs anyway, so the user
sees that it does. `clearCardFormData()` during a submit empties the form at once; the submit
still finishes with the card it started with. A call without a `formId` after such a clear does
not join the running submit: the emptied form is no longer the one it picks, so it gets
`VALIDATION_008` or reads another form.

The gateway accepts each JWE **once** and its payload expires 10 minutes after creation; to retry
a failed charge, have the user confirm the card again. A charge that never reached the gateway did
not use the JWE, see [After a network error](#after-a-network-error). To wipe
the data early — e.g. when the user abandons checkout while the form is still on screen — call
`GopaySDK.shared.clearCardFormData()`, which empties the visible fields as well. It works before
`initialize` too, on both platforms. Discard the JWE once your backend has tokenized it.

Every encryption fetches the merchant's public key afresh from `GET /cards/public-key`, and the
payload's 10 minutes run on the gateway's clock, read from that response's `Date` header, so a
device with a wrong clock still produces a JWE the gateway accepts. Should the header be missing or
unreadable, the SDK falls back to the device clock and, with `debugLoggingEnabled` on, says so in
the debug log.

### Card metadata with the JWE

`submitCardFormWithMetadata(formId:)` is `submitCardForm` that also tells you what the gateway
knows about the card. It returns an `EncryptedCardPayloadWithMetadata`: the JWE in
`encryptedPayload` and a `CardMetadata` in `cardMetadata`.

```swift
import GopaySDK

let result = try await GopaySDK.shared.submitCardFormWithMetadata(formId: "checkout-card")
let jwe: String = result.encryptedPayload          // charge it or tokenize it, as before
let metadata: CardMetadata? = result.cardMetadata  // nil when the gateway knows nothing about the card
if let metadata {
    // metadata.scheme, metadata.corporate, metadata.brand, metadata.serviceType,
    // metadata.issuer, metadata.issuerCountry
}
```

| Field | Type | What it is |
| --- | --- | --- |
| `scheme` | `CardScheme` | `.visa` or `.mastercard`. Always there. |
| `corporate` | `Bool` | Whether the card is a corporate card. Always there. |
| `brand` | `String?` | The product level of the card, such as `GOLD`. |
| `serviceType` | `CardServiceType?` | `.debit` or `.credit`. |
| `issuer` | `String?` | The name of the bank that issued the card. |
| `issuerCountry` | `String?` | The issuer's country, ISO 3166-1 alpha-3, such as `CZE`. |

The SDK sends the first eight digits of the card number to `POST /cards/bin-lookup`, with the
shareable key, while it fetches the public key and encrypts the card. The eight digits never reach
the SDK's operational data or its debug log.

The lookup never fails the submit. `cardMetadata` is `nil` when the gateway knows nothing about
the card, when the lookup fails, and when it takes longer than 3 seconds. The JWE is returned all
the same, and nothing reaches `errorCallback`. An optional field is `nil` when the gateway does
not send it.

Everything else is `submitCardForm`: the same validation, the same errors, the same emptied form.
Use the metadata to show the card or to pick a flow. Do not let a payment depend on it.

The call can take up to 3 seconds longer than `submitCardForm`. Keep the form and the pay button
disabled until it returns.

### Theming the form

**An untouched form looks like an iOS form.** The system font and colors, a plain bordered field,
sentence-case labels, ordinary spacing. The web card form is a page of its own and can afford a look
of its own; this one sits inside your screen, so you should never have to undo an SDK style to make
it fit. Theming is fully available, it is simply a choice rather than the starting point.

`PaymentCardFormTheme` is **a subset of the GoPay web card form theme (cc-v4)**, carrying its
parameter names, so one design decision can be written down once and applied on the web, on iOS and
on Android. The subset is the part a native field can carry: every parameter is a property of the
text field itself or of the layout around it, and the SDK draws nothing of its own. The web keys
that only a custom-drawn form could honour are listed below, with what happens instead.

```swift
// Nothing here is required; each line moves the form one step away from the platform default.
PaymentCardForm(
    theme: PaymentCardFormTheme(
        labelUppercase: true,
        inputBorderColor: Color(red: 0.41, green: 0.52, blue: 0.57),
        inputBorderRadius: 0,
        inputPaddingHorizontal: 0,
        errorMinHeight: 14
    ),
    validation: .live,
    isValid: $isCardValid
)
```

These 28 parameters are the same on Android, name for name and type for type with the single
exception of `fontFamily` (see the parity table below), so a design decided once reads the same on
both. One thing is Android's alone: it adds `helperTextColor` and `helperFontSize` for a helper line
neither the web form nor this SDK renders.

On iOS 13 the text inside an input keeps the system colors: `inputTextColor` and
`placeholderColor` reach a `UITextField`, and converting a SwiftUI `Color` to a `UIColor` needs
iOS 14. Everything drawn by SwiftUI itself, including the labels, the border and the error text,
is themed on iOS 13 as well.

#### Parity with the web theme

Every key of the web card form theme, what it does here, and the value you get when you leave it
alone. The parameters mirror Android name for name and type for type, with one exception:
`fontFamily` is a string here and resolves at render, while Android takes a typed `FontFamily`.
The string names a font family the app registers (`"Inter"`) or the PostScript name of one of
its faces (`"Inter-Regular"`); either way the label and input weights pick the face.

| Web key | iOS parameter | iOS default | Web default |
| --- | --- | --- | --- |
| `fontFamily` | `fontFamily` | `nil` (system font) | `system-ui` |
| `labelColor` | `labelColor` | `.primary` | `#4b5e68` |
| `labelFontSize` | `labelFontSize` | `12` (caption) | `11` |
| `labelFontWeight` | `labelFontWeight` | `400` | `600` |
| `labelLineHeight` | `labelLineHeight` | `nil` (font metrics) | unset |
| `labelUppercase` | `labelUppercase` | `false` | `true` |
| `labelLetterSpacing` | `labelLetterSpacing` | `nil` (none) | unset (`0.06em`) |
| `labelHidden` | `labelHidden` | `false` | `false` |
| `inputTextColor` | `inputTextColor` | `.primary` | `#4b5e68` |
| `inputFontSize` | `inputFontSize` | `17` (body) | `14` |
| `inputFontWeight` | `inputFontWeight` | `nil` (regular) | unset |
| `inputHeight` | `inputHeight` | `nil` (font decides) | unset |
| `placeholderColor` | `placeholderColor` | `nil` (system) | browser default |
| `inputBorderColor` | `inputBorderColor` | `Color(.separator)` | `#698492` |
| `inputBorderWidth` | `inputBorderWidth` | `1` | `1` |
| `inputBackgroundColor` | `inputBackgroundColor` | `.clear` | `transparent` |
| `inputPaddingVertical` | `inputPaddingVertical` | `12` | `6` |
| `inputPaddingHorizontal` | `inputPaddingHorizontal` | `12` | `0` |
| `inputBorderRadius` | `inputBorderRadius` | `5` (rounded-rect field) | `0` |
| `inputErrorBorderColor` | `inputErrorBorderColor` | `.red` | `#ea3c55` |
| `errorTextColor` | `errorTextColor` | `.red` | `#cc0000` |
| `errorFontSize` | `errorFontSize` | `12` (caption) | `11` |
| `errorMinHeight` | `errorMinHeight` | `0` (no reserve) | `14` |
| `errorSpacing` | `errorSpacing` | `nil` (`fieldSpacing`) | unset (`fieldSpacing`) |
| `inputBorderStyle` | — | web-only | `underline` |
| `inputLineHeight` | — | web-only | unset |
| `inputLetterSpacing` | — | web-only | unset |
| `inputBorderCollapse` | — | web-only | `false` |
| `focusRingWidth` | — | web-only | unset |
| `focusRingColor` | — | web-only | unset |
| `focusGradientStart` | — | web-only | `#19C7D6` |
| `focusGradientEnd` | — | web-only | `#1899D6` |
| `errorHidden` | — | web-only | `false` |
| `groupSpacing` | `groupSpacing` | `16` | `16` |
| `fieldSpacing` | `fieldSpacing` | `4` | `4` |
| `formPadding` | `formPadding` | `0` (the host lays it out) | `16` |
| `formBackgroundColor` | `formBackgroundColor` | `.clear` | `transparent` |
| `submitBackgroundColor` | — | web-only | `#1899d6` |
| `submitHoverBackgroundColor` | — | web-only | `#1482ba` |
| `submitDisabledBackgroundColor` | — | web-only | `#a8b6bd` |
| `submitTextColor` | — | web-only | `#ffffff` |
| `submitDisabledTextColor` | — | web-only | `#ffffff` |
| `submitBorderRadius` | — | web-only | `4` |
| `submitFontSize` | — | web-only | `14` |

The web-only keys have no counterpart here, each for its own reason:

- The seven `submit*` keys style a button this SDK never draws. Submission is yours: you own the
  button and call `submitCardForm()`. That is the same arrangement as the web form's
  `submitMode: 'external'`, where the iframe hides its own button too.
- `errorHidden` is already a first-class parameter of the form, not of the theme: the default
  `validation: .hidden` renders no inline errors and hands you the state through the `isValid`
  binding, which the form fills from its first render onwards and keeps current on every edit.
  Web `errorHidden: true` is the iOS default.
- `focusGradientStart`, `focusGradientEnd`, `focusRingWidth`, `focusRingColor` and
  `inputBorderCollapse` all describe something a browser paints around a field: a gradient, a glow
  outside the frame, one shared line between two neighbours. A native text field has none of them,
  and neither SDK draws its own. A focused field is marked the way the platform marks it, with the
  caret and the keyboard.
- `inputBorderStyle` names a shape rather than a color or a length. Its web default, `underline`,
  is not something a native text field draws on either mobile platform, so honouring it would mean
  the SDK painting the field itself.
- `inputLetterSpacing` would have to override how the field measures itself, which is exactly the
  kind of reach into the platform this theme avoids. `labelLetterSpacing` stays, because a label is
  ordinary text.
- `inputLineHeight` pins the height of a field across browser engines. A single-line native field
  has no such problem; `inputHeight` is here to set a minimum.

They are simply not parameters of this type, so the compiler says so where you would have set
them.

The iOS column is what the platform would do on its own, which is why it differs from the web
column: the defaults are not a GoPay style, they are the absence of one. To move towards the web
appearance, pass the web values; the demo app's `ThemeShowcase.swift` shows how far that gets, and
it cannot get all the way, because the web's default underline is not a shape a native field draws.

The one default worth overriding deliberately is `placeholderColor`: unset, it follows the system's
light or dark appearance rather than the theme's, so a theme that paints the form dark should set a
placeholder color of its own or the hint text can come out dark on a dark field. The demo's `Dark`
theme shows it.

A few deviations are behavioral rather than default values:

- `labelFontWeight` and `inputFontWeight` are rounded to the nearest hundred, because `Font.Weight`
  has nine steps. A weight of 450 renders as 500 here; Android passes it through to a variable font.
- `labelLetterSpacing` needs iOS 16, and it is not derived from the font size the way the web
  derives its `0.06em`.
- The border runs inside the field, so raising `inputBorderWidth` thickens the frame inwards and
  never changes how much room the form takes. It stops at half the field's height, past which a
  border would have nothing left to enclose.
- `inputHeight` is the smallest height of the input, with the vertical padding inside it rather
  than on top of it. It is a minimum, not the fixed height it is on the web, so a large font scale
  can still grow the field rather than overflow it. Android reads it the same way. A value of zero
  or less is unset.

#### The error and focus states

A field's border has two colors:

- valid: `inputBorderColor`
- invalid: `inputErrorBorderColor`

The error border only appears while the form draws inline errors at all, so with the default
`validation: .hidden` nothing about the border changes.

Neither platform marks the active field with its frame. A native text field marks focus with the
caret and the keyboard, and any more than that is something the SDK would have to paint itself, so
it does not. There is no theme parameter for it on either.

A 1.x theme stops compiling in 2.0; what to write instead is under
[Card form theme](#card-form-theme) in [Migrating from 1.x](#migrating-from-1x).

### Localizing the form

Form labels and placeholders are localized. By default the form uses the **device language and
falls back to Czech (`cs`)** when the language has no translation. 20 languages ship built in
(`bg cs de en es et fr hr hu it lt lv nl pl pt ro ru sk sl uk`). The strings are identical to the
Android SDK's, so a screen reads the same on both. The one iOS-only string is `screenCaptureNotice`,
which the form shows over itself while the screen is recorded (see [Security notes](#security-notes));
Android has no use for it, because it blocks the recording outright.

The expiration label sits in a narrow column and carries GoPay's own wording, so nothing is
shortened to fit: a long translation wraps onto a second line rather than being cut off. The
expiration and CVV columns each reserve the height of the taller of the two labels, so a label that
wraps moves neither input and both stay on one line at every text size.

Set a preferred locale globally on the config, or per form:

```swift
// Global default for every form (nil = follow the device language)
GopaySDK.shared.initialize(with: GopayConfig(environment: .sandbox, locale: "de"))

// Per-form override (wins over the global default)
PaymentCardForm(locale: "cs", isValid: $isCardValid)
```

Add your own translation with the same structure and select it by code:

```swift
var brandEnglish = GopayLocales.en
brandEnglish.panLabel = "Your card number"

GopaySDK.shared.initialize(
    with: GopayConfig(environment: .sandbox, customLocales: ["en": brandEnglish])
)
// or at runtime: GopayLocales.register("en", strings: brandEnglish)
PaymentCardForm(locale: "en", isValid: $isCardValid)
```

Each `initialize` replaces the `customLocales` of the one before, also with the same connection:
a code the new config leaves out is removed and the form falls back to the built-in strings.
A locale you add with `GopayLocales.register` stays until you replace it or call
`GopayLocales.clearCustom()`, unless a later config's `customLocales` takes the same code; from
then on that code belongs to the config.

A locale you build from scratch with `GopayLocaleStrings(...)` has to give every string except
`screenCaptureNotice`, which defaults to empty: the form is then still covered during a recording,
just without the notice.

Validation error strings are localized too. The form can render them inline for you — choose when
with the `validation` parameter:

```swift
// Errors appear once the card is submitted (the same mode as on Android):
PaymentCardForm(locale: "cs", validation: .onSubmit, isValid: $isCardValid)
// …then in your submit action: try await GopaySDK.shared.submitCardForm()

// The same, with the flag in your hands as well:
@State private var submitAttempted = false
PaymentCardForm(locale: "cs", validation: .onSubmit, submitAttempted: $submitAttempted, isValid: $isCardValid)

// Or show a field's error as soon as the user is done with it:
PaymentCardForm(locale: "cs", validation: .live, isValid: $isCardValid)
```

`.onSubmit` shows the localized required/pattern message for every invalid field while the form's
`submitAttempted` is `true`. The SDK raises the flag itself when `submitCardForm()` is called for
the form, before it judges the card, so an empty or invalid card shows its errors on the submit,
which then throws `VALIDATION_008` or `VALIDATION_007`. Pass `submitAttempted` to raise it
yourself, e.g. when your button is tapped before you call the SDK, or to lower it. The form
lowers it whenever it empties its fields, e.g. after a successful `submitCardForm()`, so the
emptied fields do not light up as required. Without `submitAttempted` the form keeps the flag
itself.

The SDK raises the form's `submitAttempted` flag on every `submitCardForm()` and
`submitCardFormWithMetadata()` for the form, in all three `validation` modes. In `.hidden` the
form shows nothing for it, but a host that passes `submitAttempted` hears `true` and can show
its own errors. A form that leaves the screen with the flag raised lowers it and tells the host
`false`, as it reports itself invalid when it leaves. The form keeps a flag of its own even while
the host drives it: when the host stops passing `submitAttempted`, the form carries on from the
last value it showed, and when the host starts passing it, the host's value counts.

`.live` shows a
field's error once the user is done with it, not while they are still typing: when the field holds
as many digits as it takes and still fails (a card number that fails its check digit, a past
date), when they leave it with something in it, or once `submitCardForm()` has been called for
the form. An empty field is never flagged in `.live`; the "required" message is `.onSubmit`'s. The
Android form follows the same rule. The default is `.hidden` — the form
renders nothing and you display errors yourself from the resolved locale:

```swift
let strings = GopaySDK.shared.currentLocaleStrings(preferred: "cs")
// strings.panErrorPattern, strings.expErrorPattern, strings.cvvErrorPattern, …
```

---

## Environments

| Environment | Base URL | Status |
| --- | --- | --- |
| `.development(baseUrl:)` | whatever you pass in | Use this |
| `.sandbox` | `https://gw.sandbox.gopay.com/gp-gw/api/4.0/` | Works |
| `.production` | `https://gate.gopay.com/gp-gw/api/4.0/` | Live payments |

`.sandbox` and `.production` carry their own hosts, so nothing needs configuring for them. Only
`.development(baseUrl:)` takes a URL, and it has to be an absolute `http(s)` one: an empty or
scheme-less value is logged at `initialize(with:)` and fails every call with `CONFIG_006`.

`GopayEnvironment.baseUrl` is `public`, so a host app can read back the URL the SDK actually
resolved for `config.environment` instead of duplicating it elsewhere. The example app's
`MerchantBackendSimulator` does exactly this — it derives its own request base URL from
`GopaySDK.shared.config?.environment.baseUrl` rather than from a separate constant, so the
simulated backend and the SDK can never end up pointed at different gateways:

```swift
let baseUrl = GopaySDK.shared.config?.environment.baseUrl ?? ""
```

---

## Testing on the sandbox

The sandbox is `.sandbox`, with its host in the table above. On the sandbox the result of a card
payment depends on the **amount**. GoPay's
[test environment guide](https://help.gopay.com/en/articles/16847061-making-payments-in-the-test-environment)
gives two rules, for the last two digits of the amount:

| Amount ends in | Example | Result on the sandbox |
| --- | --- | --- |
| `00` | 10.00 CZK, `amount` `1000` | Authorised: the payment is `PAID` and the charge ends `succeeded` |
| `04` | 15.04 EUR, `amount` `1504` | Declined: the charge ends `failed` and `awaitChargeState` throws `paymentDeclined` (`PAYMENT_006`). The sandbox may send a `fail_reason` with it or not, so the message is either `Charge failed: PAYMENT_FAILED` or only `Charge failed`, and the app has to handle both. |

The guide lists two cards for this, Visa `4444 4444 4444 4448` and Mastercard
`5447 3800 0000 0006`, with any CVV and any expiry in the future, and says nothing about other
amounts. In our checks `4444 4444 4444 4448` (expiry `12/28`, CVV `123`) was paid at 1 CZK and
declined at 1.04 CZK. `4000 0000 0000 0002`, which is not in the guide, was declined in our checks.

The guide says nothing about 3DS. GoPay told us that the sandbox asks for a 3DS challenge on the
card `5443 2280 0024 0128` (expiry `12/28`, CVV `123`), which is not in the guide either, on a
payment of more than 800 CZK or 30 EUR, and in our checks it does so consistently. The challenge is
the page of GoPay's ACS simulator, with buttons for a fully authenticated payment (pay), a partially
authenticated one, and an unauthenticated one (cancel). `4444 4444 4444 4448` was authenticated
without a challenge. In production the challenge comes when the card's bank asks for it.

---

## Error handling

Every failure throws `GopaySDKError`, which carries a stable `code` (matching the Android SDK) and
a message. A request that got no HTTP response is one too, never a bare `URLError`, with the
original error as `underlying`, and so is a card encryption that fails, with `INTERNAL_001`:

| Code | Meaning |
|---|---|
| `AUTH_009` | Payment token expired and couldn't be re-acquired |
| `AUTH_010` | `payment_id` / `payment_secret` rejected by `/oauth2/token` (HTTP 400, 401 or 403 only) |
| `AUTH_011` | `clientId` / `shareableKey` missing for a public-endpoint call, including the browser data fetch a charge runs first |
| `AUTH_012` | A session for this `payment_id` already exists. Checked before the token request |
| `AUTH_013` | A call on a session after `close()`, or after an `initialize` with another connection closed it, refused before anything is sent; `handle3dsVerification` still runs. Also a `startPaymentSession` overtaken by an `initialize` with another connection |
| `PAYMENT_003` | Apple Pay produced no usable payment token (unreadable, or empty as in the iOS Simulator) |
| `PAYMENT_004` | Apple Pay cannot be used: the device cannot pay with it, no supported card network, or the sheet could not be shown |
| `PAYMENT_006` | `awaitChargeState` only: the charge ended `failed`; the charge is in `chargeState`; the message is `Charge failed: <fail_reason>` when the gateway sends a `chargeState.failReason`, otherwise only `Charge failed` |
| `PAYMENT_007` | `awaitChargeState` only: the charge stayed `requested` / `processing` / `unknown`, or `actionRequired` without a new address, for the whole `initialTimeout` (30 s); not a result, the last state read is in `chargeState`, read the charge again or wait for the webhook on your backend |
| `PAYMENT_008` | A 3DS verification is already in progress |
| `PAYMENT_009` | An Apple Pay sheet is already in progress |
| `PAYMENT_010` | The 3DS challenge never reached the user: the page would not load, e.g. the redirect URL is dead or is not a web address, the screen would not present (that cause is iOS-only), or no app took the hand-off |
| `PAYMENT_011` | The Apple Pay sheet or the 3DS screen closed before it finished, or the 3DS page failed after it had drawn; read the charge before paying again |
| `PAYMENT_012` | HTTP 404 from a charge, `getChargeState`, `awaitChargeState`, `getStatus` or `getPaymentOutcome`: the payment or its charge does not exist, or the session's token has no access to the payment |
| `PAYMENT_013` | HTTP 409 from a charge: the payment already has a charge, e.g. after a double tap; read it instead of charging again |
| `NETWORK_001` | No HTTP response: the request timed out |
| `NETWORK_002` | Gateway returned 4xx; a 404 on the payment calls is `PAYMENT_012`, a 409 on a charge `PAYMENT_013` |
| `NETWORK_003` | Gateway returned 5xx |
| `NETWORK_004` | No HTTP response: no connection (offline, the host does not resolve, the connection is refused) |
| `NETWORK_005` | No HTTP response: a certificate failed (any other TLS failure is `NETWORK_007`) |
| `NETWORK_007` | No HTTP response for any other reason, e.g. the connection dropped |
| `CONFIG_001` | `startPaymentSession`, `encryptCardData`, `submitCardForm` or `submitCardFormWithMetadata` called before `initialize(with:)` |
| `CONFIG_006` | The resolved base URL is empty, or not an absolute `http(s)` URL |
| `VALIDATION_007` | Invalid input: empty ids, a card that fails the PAN / month / year / CVV rules, a card form whose data is not valid or whose card is of a brand the form does not accept, or `awaitChargeState` options that are not positive |
| `VALIDATION_008` | `submitCardForm` or `submitCardFormWithMetadata` on a card form that holds no card: none is on screen, or all its fields are empty |
| `INTERNAL_001` | Unexpected internal error, including a card encryption that failed after the key was fetched |
| `INTERNAL_003` | Response could not be decoded |

```swift
} catch let error as GopaySDKError {
    print("[\(error.code.rawValue)]", error.message)
}
```

When the gateway answered with an error, `httpStatus` carries the status and `gatewayError` its
error body (`error`, `message`, `detail`); the gateway's `message` is also appended to the SDK's,
e.g. `Failed to get Apple Pay info: HTTP 409: Apple Pay in-app is not enabled for this merchant`.

An Apple Pay sheet or a 3DS screen that closed before it finished throws `PAYMENT_011`
(`paymentCancelled`), and so does a 3DS page that failed after it had drawn. That is not a failed
payment, and not necessarily one that did not happen: the 3DS challenge may have been answered,
so read `getChargeState()` before offering it again.
`CancellationError` comes only from cancelling the task that awaits the call: that closes the 3DS
screen, while an Apple Pay sheet already up is not closed, and the call waits for it.

Every code above, with its causes and what to do about it, is in
[`sdk/docs/ERROR_CODES.md`](sdk/docs/ERROR_CODES.md). The codes are shared with the Android SDK —
the iOS surface throws the subset listed there.

`GopayConfig.errorCallback` hears every `GopaySDKError` a public call of the SDK or of a
session throws, once per error, for central logging; the two outcomes of a payment window,
`PAYMENT_007` and `PAYMENT_011`, and a `CancellationError` stay out, and nothing that is not a
`GopaySDKError` goes in. The rule is the same on Android and spelled out at the top of
`ERROR_CODES.md`. It is not a substitute for catching the error at the call.

### After a network error

A `NETWORK_*` code means the request got no usable answer from the gateway, not that the payment
failed. What to do depends on the call that threw it.

- **`awaitChargeState` or `getChargeState`, after the charge call returned.** The charge reached
  the gateway and its result is not known yet. Read the state again with `getChargeState()` or
  `awaitChargeState` once the connection is back, and do not offer a new payment: the customer may
  already have paid. If the app cannot get through, your backend learns the result from the
  webhook.
- **The charge call itself** (`chargeWithEncryptedCard`, `chargeWithCardToken`,
  `chargeWithWallet`, `charge`). Before it sends the charge, the SDK fetches the browser data and,
  when the payment token has expired, a new token, so the error may come from before the charge
  went out.
  - **With an HTTP status** (`NETWORK_002` for a 4xx, `NETWORK_003` for a 5xx), the gateway
    answered, and its message says why. After a 5xx, read `getChargeState()` as well before
    anything else: the charge may exist.
    `PAYMENT_013` means a charge already exists on the payment: do not charge again, follow that
    charge with `awaitChargeState` or `getPaymentOutcome()`. `PAYMENT_012` means the payment does
    not exist for this session.
  - **Without an HTTP status** (`NETWORK_001`, `NETWORK_004`, `NETWORK_005`, `NETWORK_007`), the
    charge may not have gone out, or it reached the gateway and the answer was lost. Read
    `getChargeState()`: a charge state means the charge exists, so follow it as above;
    `PAYMENT_012` means no charge exists.

```swift
import GopaySDK

/// Whether the payment has a charge, after the charge call ended with a NETWORK_* code.
func chargeExists(_ session: PaymentSession) async throws -> Bool {
    do {
        _ = try await session.getChargeState()
        return true
    } catch let error as GopaySDKError where error.code == .paymentNotFound {
        // No charge; anything else, such as still being offline, does not tell.
        return false
    }
}
```

`getPaymentOutcome()` answers the same question in one read and says more: `notCharged` on a
payment that is `created` or `paymentMethodChosen` means no charge exists, `undecided` with a
`charge` that one exists and is still being decided, so follow it with `awaitChargeState`, and
`paid`, `declined` or `notCharged` on a `canceled` or `timeouted` payment that the payment is over.

When no charge exists after a code without an HTTP status, charge again with the same JWE while it
is within its 10 minutes: no charge used it. `submitCardForm` empties the form once it has returned
the JWE, so this spares the user typing the card again. Charge on the same session if you have not
closed it, or on a new one started from the same payment id and payment secret. Keep the JWE until
a charge exists, and drop it then or once it has expired. Once the 10 minutes are over, or when the
gateway answered the charge with an error, have the user enter the card again.

---

## Shared API with Android

Since 3.0 the two SDKs have one public API: the same names, the same shape of data and the same
behaviour, so an integration, or the React Native SDK built on both, reads the same on either
platform. The list both SDKs follow is [`sdk/docs/API_3_0.md`](sdk/docs/API_3_0.md).

3.1 adds one call to it, the same on both: `submitCardFormWithMetadata(formId)`, with
`EncryptedCardPayloadWithMetadata` (`encryptedPayload`, `cardMetadata`), `CardMetadata` and
`CardServiceType`, the JWE with the card's metadata.

What stays platform-specific, on purpose:

| | iOS | Android |
| --- | --- | --- |
| Entry point | `GopaySDK.shared` | `GopaySDK.getInstance()` |
| Error type | `GopaySDKError` | `GopaySDKException` |
| Synchronous wallet check | `GopaySDK.canUseApplePay()`, next to the shared `isWalletAvailable()` | none; `isWalletAvailable()` asks Play services |
| Wallet configuration | `GopayApplePayAppInfoResponse` | `GooglePayInfoResponse` |
| `handle3dsVerification` redirect | `URL` | `String` |
| `AwaitChargeOptions` | seconds (`interval`, `initialTimeout`) | milliseconds (`intervalMs`, `initialTimeoutMs`) |
| Request timeout | `requestTimeout`, seconds, 30 by default | `requestTimeoutMs`, milliseconds, 30 seconds by default |
| Manual wallet path | the `applePay` card input | `GooglePayHelper` |
| `CardServiceType` cases | lower case, `.debit` | in capitals, `DEBIT` |
| Where the 3DS screen and the wallet sheet appear | the SDK finds the presenting view controller | the SDK follows the current Activity |

The errors are the shared code contract above, with one rule for `errorCallback` on both.

---

## What changed in 3.2

3.2 adds to 3.1 and removes nothing. The same changes are in the Android SDK unless a point says
otherwise.

- **The default request timeout is 30 seconds**, as on Android; it was 60. Pass
  `requestTimeout: 60` to keep the old wait.
- **The 3DS return URL is matched up to a boundary.** The challenge ends on the return URL or an
  address that continues it with `/`, `?`, `#` or `&`, no longer on any address that merely
  starts with it, such as `/return` for `/ret`.
- **The expiration and the CVV take the digits 0 to 9 only**, as the card number has since 3.1.
  `encryptCardData` refuses digits of other scripts in any field with `VALIDATION_007`.
- **`initialize` replaces the custom locales of the one before.** A code the new config's
  `customLocales` leaves out is removed, also with the same connection; until now it stayed until
  the app restarted. Locales added with `GopayLocales.register` stay.
- **A second start for a payment with a live session throws `AUTH_012` at once.**
  `startPaymentSession` asks for the existing session before the token request, so the second
  start sends nothing, and a wrong secret or a missing network no longer turn the answer into
  another error.
- **`validation` and the `submitAttempted` binding changed on a form on screen reach the SDK.**
  A submit raises and a clear lowers the binding the form has now, with the `validation` it has
  now; until now they kept those the form appeared with. The Android form already did this.
- **A submit raises `submitAttempted` in the `.hidden` mode too.** The form shows nothing, but a
  host that passes the binding hears `true`. A form the host stops driving carries on from the
  last value it showed.
- **The older of two forms under one `formId` is read again when the newer one leaves.** It
  hands the SDK the card it shows and publishes its validity; until now it was ignored until it
  appeared again. A clear empties the covered form too.
- **One submit per form at a time.** A second `submitCardForm` or `submitCardFormWithMetadata`
  for a form whose submit is still running no longer encrypts again: it returns the first call's
  result. The form's fields are read-only while a submit runs.
- **`fontFamily` takes the name of a font family** as well as the PostScript name of a face, in
  any letter case, and the weights pick the face (iOS only; the Android theme takes a family
  already).

---

## What changed in 3.1

3.1 adds to 3.0 and removes nothing. The same two changes are in the Android SDK.

- **Card metadata with the JWE.** `submitCardFormWithMetadata(formId:)` returns the JWE together
  with what the gateway knows about the card: its scheme, whether it is a corporate card, its
  brand, debit or credit, the issuer and the issuer's country. `submitCardForm` is unchanged. See
  [Card metadata with the JWE](#card-metadata-with-the-jwe).
- **The card form checks the card brand.** The form accepts Visa, Visa Electron, Mastercard and
  Maestro. A card number of any other brand is refused like a number that fails the Luhn check,
  and the submit throws `VALIDATION_007`. This holds for `submitCardForm` too. `encryptCardData`
  is unchanged.

---

## What changed in 3.0

3.0 gives the iOS and Android SDKs one public API: the same names, the same shape of data and the
same behaviour, so an integration reads the same on both and the React Native SDK can sit on top
of either. The full list, the same for both SDKs, is in
[`sdk/docs/API_3_0.md`](sdk/docs/API_3_0.md); what to change in an app is in
[Migrating to 3.0](#migrating-to-30).

- **One set of names.** The config, the environment, the card form and its theme, the card data,
  the QR models and the return address have the same name on both platforms. A name that 2.x
  documented stays as a deprecated alias that points at the new one, so an integration written
  against 2.7 builds with warnings.
- **One shape of data.** Which fields of `PaymentDetails`, `QrPaymentDetails` and
  `PaymentInstrumentData` are optional follows the API, the same on both.
- **An empty card form has its own code.** `submitCardForm` on a form that holds no card throws
  `VALIDATION_008`; `VALIDATION_007` stays for a card that is not valid.
- **The "on submit" validation mode** has the same shape on both: a plain mode, and a
  `submitAttempted` flag on the form that the host can raise or lower itself.
- **`PaymentSessionApi`**, which `PaymentSession` implements, and public initializers of the
  response models, so an app can replace the session in its tests.
- **`requestTimeout`** in `GopayConfig`, in seconds, as Android has `requestTimeoutMs`.
- The platform names of the wallet, `getApplePayInfo()` and `chargeWithApplePay(...)`, are
  deprecated in favour of `getWalletInfo()` and `chargeWithWallet(...)`. `canUseApplePay()` stays.
- **Removed**: what was public only by accident or deprecated in 2.x. See
  [Migrating to 3.0](#migrating-to-30).

---

## What changed in 2.7

Nothing was removed or renamed, but two gateway answers have codes of their own now, and an
integration written against an earlier 2.x that matches them may notice:

- An HTTP 404 from a charge, `getChargeState`, `awaitChargeState` or `getStatus` throws
  `PAYMENT_012` (`paymentNotFound`) instead of `NETWORK_002`. `httpStatus` is still 404, so a
  check on the status alone keeps working; one that also asks for `NETWORK_002` no longer matches.
- An HTTP 409 from a charge throws `PAYMENT_013` (`paymentChargeAlreadyExists`) instead of
  `NETWORK_002`, with `httpStatus` 409.
- `getPaymentOutcome()` reads the payment once and says whether it was paid, declined, not charged
  or is still undecided.

---

## What changed in 2.5

Nothing was removed or renamed, but a few behaviours moved, and an integration written against
2.4 may notice:

- `.live` validation shows a field's error once the customer is done with it: when it holds as
  many digits as it takes and still fails, when they leave it, or once `submitCardForm()` was
  called for the form. A field still being typed shows nothing; until 2.4 the error showed from
  the first digit. The Android form follows the same rule.
- The card number must pass the Luhn check, as on Android. 16 digits that fail it, such as
  `4444 4444 4444 4449`, are invalid: `isValid` stays `false` and the focus stays in the field.
  The lengths of the fields did not change.
- A closed `PaymentSession` refuses every call that would send a request with `AUTH_013` before
  anything goes out, `completeBrowserData`, `getStatus`, `getQrPaymentInfo`, `awaitChargeState`
  and the wallet calls included, and a token that arrives after `close()` is not kept.
  `handle3dsVerification` still runs.
- One live form per `formId`. Of two forms on screen under the same ID, only the one that
  appeared last syncs its card to the SDK and writes `isValid`; the other one is ignored while it
  is covered (since 3.2 it is read again once the newer one leaves). Sharing one `formId` between
  a screen and a sheet over it is not supported. A
  form handed a new `formId` while on screen moves its registration and its card to the new ID.
- `submitCardForm()` without a `formId` reads the form on screen that synced last, as on Android.
- The public models, errors and options are `Sendable`, so a Swift 6 app calls the SDK from its
  own actor. `errorCallback` and the `onStateChange` and `onActionRequired` callbacks of
  `AwaitChargeOptions` are `@Sendable`: they run on whatever thread the SDK is on, and a closure
  that changes a captured local `var` no longer compiles. Collect into a lock-protected object or
  hand the value to an actor instead.
- `ERROR_CODES.md` says for every code whether a charge may exist after it and whether the call
  is safe to retry.

---

## What changed in 2.2

Nothing was removed or renamed, but a few behaviours moved to the shared contract, and an
integration written against 2.0 or 2.1 may notice:

- Errors thrown by a `PaymentSession` now reach `errorCallback`, once each, and so do the
  failures of `startPaymentSession` itself (`AUTH_010`, `VALIDATION_007`, the `NETWORK_*` codes);
  until 2.1 only the card encryption and `AUTH_012` did. The callback runs on whatever thread the
  failing call ends on, not necessarily the main thread.
- Before `initialize(with:)`, `encryptCardData` and `submitCardForm` throw `CONFIG_001` instead of
  `AUTH_011`, and `startPaymentSession` throws `CONFIG_001` instead of calling the sandbox.
- A card encryption that fails after the key was fetched throws `GopaySDKError` with
  `INTERNAL_001` instead of an `NSError` of the `GopayJWE` domain.
- `submitCardForm` switches the form's `.onSubmit` validation on itself, before it judges the
  card; the host no longer has to flip the `attempted` binding.
- `submitCardForm` on a form whose fields are all empty throws `VALIDATION_007` with the
  "no card form data" message, like a form that is not on screen, instead of the "invalid" one.
- `paymentId` and `paymentSecret` of white space only are refused with `VALIDATION_007` instead
  of going to the gateway.

---

## Migrating to 3.0

An integration written against 2.7 as this README described it builds against 3.0 with
deprecation warnings, apart from the short list under [Breaking](#breaking). Each warning names
the new symbol, so the renames are fix-its.

### Renamed

| 2.7 | 3.0 |
| --- | --- |
| `GopaySDKConfig` | `GopayConfig` |
| `enableDebugLogging` | `debugLoggingEnabled` |
| `.development(baseURL:)` | `.development(baseUrl:)` |
| `GopayEnvironment.baseURL` | `baseUrl` |
| `GopayCardForm` | `PaymentCardForm` |
| `GopayCardFormTheme` | `PaymentCardFormTheme` |
| `GopayCardFormValidationDisplay` | `PaymentCardFormValidationDisplay` |
| `returnURL`, `chargeReturnURL` | `returnUrl`, `chargeReturnUrl` |
| `redirectURL` in `handle3dsVerification` | `redirectUrl` |
| `mnbQR` | `mnbQr` |
| `GopayLocales.register(_:for:)` | `GopayLocales.register(_:strings:)`, the code first |

The old names are deprecated aliases: they do exactly what the new names do. They leave in 4.0.

`GopayCardData` and the QR models (`QrRecipient`, `QrRecipientBankAccount`, `QrLocalBankAccount`,
`QrInternationalBankAccount`, `QrRecipientAddress`) keep their names: they are the names on both
platforms in 3.0, so that a type of the SDK is not mistaken for one of the app.

### Deprecated

The platform names of the wallet, in favour of the names both SDKs share since 2.2:

| Deprecated | Use instead |
| --- | --- |
| `session.getApplePayInfo()` | `session.getWalletInfo()` |
| `session.chargeWithApplePay(browserData:challengePreference:)` | `session.chargeWithWallet(browserData:challengePreference:)` |

`GopaySDK.canUseApplePay()` stays as it is: a synchronous check a view can read, which the
`async` `isWalletAvailable()` cannot be.

### Removed

Public only by accident, or deprecated in 2.x. Nothing here has a replacement to move to, except
where one is named.

| Removed | Use instead |
| --- | --- |
| `currentToken()`, `invalidateToken()`, `reauthenticate()` on `PaymentSession` | Nothing: the session authenticates on its own |
| `ChargePaymentResponse.returnUrl` | The `callback.return_url` your backend created the payment with |
| `BrowserDataDetected` | Nothing: only the SDK reads it |
| `GopaySDKErrors` | `GopaySDKError` and its `code`; compare the code, not the message |
| `DefaultNetworkClient`, `JwtUtils` | Nothing: only the SDK used them |
| `GopaySDKError.Code.configMissingParameter` (`CONFIG_003`) | Nothing: the SDK never threw it |

### Breaking

What has to change before the app builds:

- `case .development(baseURL: let url)` in a `switch`: the alias `.development(baseURL:)` still
  creates the environment, but it cannot be matched. Write `case .development(baseUrl: let url)`;
  `case .development(let url)` keeps working.
- `PaymentDetails.orderNumber` and `gatewayUrl` are no longer optional, and `PaymentDetails` has a
  `customer`. `QrPaymentDetails.recipient` and `qrCode`, and the four fields of
  `QrLocalBankAccount`, are no longer optional. `PaymentInstrumentData.details` is optional.
- `isValid` of the card form is a `Binding<Bool>`, no longer a `Binding<Bool?>`.
- The "on submit" validation mode is `.onSubmit` without an argument; the binding that
  `.onSubmit(attempted:)` took is the form's `submitAttempted` parameter.
- Code that tells an empty card form from an invalid one by the error's message: compare the
  code. An empty form is `VALIDATION_008`, an invalid one `VALIDATION_007`.
- Everything under [Removed](#removed).

```swift
// 2.7
} catch let error as GopaySDKError where error.message == GopaySDKErrors.noCardFormData {
// 3.0
} catch let error as GopaySDKError where error.code == .validationCardFormEmpty {

// 2.7
@State private var isCardValid: Bool?
GopayCardForm(validation: .onSubmit(attempted: $attempted), isValid: $isCardValid)
// 3.0
@State private var isCardValid = false
PaymentCardForm(validation: .onSubmit, submitAttempted: $attempted, isValid: $isCardValid)
```

A host that keeps `isValid` as `Bool?` still builds, with a deprecation warning: the form reads
`nil` as `false`.

One change the compiler does not report: `submitCardForm` on an empty card form throws
`VALIDATION_008` where 2.x threw `VALIDATION_007`. Code that catches only `VALIDATION_007`
around `submitCardForm` still builds, without a warning, and an empty form then falls through to
whatever handles the other errors. Catch both codes where the form is submitted:

```swift
do {
    let jwe = try await GopaySDK.shared.submitCardForm()
    // charge with the JWE
} catch let error as GopaySDKError where error.code == .validationCardFormEmpty {
    // VALIDATION_008: no card was entered
} catch let error as GopaySDKError where error.code == .validationInvalidInput {
    // VALIDATION_007: the card is not valid, the form shows where
}
```

Nothing changed for an app that did not set the new `requestTimeout` in 3.0: the default was the
60 seconds the SDK waited until then. Since 3.2 it is 30 seconds, as on Android. A value the
client cannot use, zero, negative or out of range, falls back to that default, as on Android.

---

## Migrating from 1.x

What 2.0 changes for code written against 1.x, in four parts: the error contract, card encryption,
the response enums and the card form theme.

### Error contract

| 1.x | 2.0 |
| --- | --- |
| A transport failure (offline, timeout, TLS) reached you bare (`URLError`) | `GopaySDKError` with `NETWORK_001`, `NETWORK_004`, `NETWORK_005` or `NETWORK_007`; the original error is the `underlying` |
| A 4xx or a transport failure of the token request in `startPaymentSession` was `AUTH_010` | `AUTH_010` only when the gateway turns the pair down (HTTP 400, 401 or 403); anything else keeps its `NETWORK_*` code |
| An Apple Pay failure was a `GopaySDK` `NSError` | Apple Pay unavailable or its sheet not shown: `PAYMENT_004`; a token the SDK cannot use: `PAYMENT_003` |
| `GopaySDKErrors.applePayUnavailable`, `applePayCancelled`, `applePayAuthorizationFailed`, `sdkError(_:)` | Deprecated in 2.0 and removed in 3.0 with the rest of `GopaySDKErrors`: match `GopaySDKError.code` against `PAYMENT_004`, `PAYMENT_011` and `PAYMENT_003` instead |
| Closing the Apple Pay sheet threw a `GopaySDK` `NSError`, closing the 3DS screen threw `CancellationError` | `paymentCancelled` (`PAYMENT_011`); a `CancellationError` now comes only from cancelling your own task, which also closes the 3DS screen |
| `charge.returnUrl` was the address to pass `handle3dsVerification` | Deprecated in 2.0 and removed in 3.0: the charge response no longer carries `return_url`. Pass the `callback.return_url` your backend created the payment with |
| `configMissingParameter` (`CONFIG_003`) | Deprecated in 2.0 and removed in 3.0: the SDK never threw it |

### Card encryption

| 1.x | 2.0 |
| --- | --- |
| `getPublicEncryptionKey(forceRefresh:)`, `JweUtils`, `GopayJWK` | Gone or internal: a key fetched ahead of time, or a JWE built outside the SDK, would carry the device's clock. Call `encryptCardData(_:)` or `submitCardForm(formId:)`. |

### Response enums

| 1.x | 2.0 |
| --- | --- |
| An exhaustive `switch` over `ChargeState`, `ChargeActionType`, `Emv3dsState`, `CardScheme`, `PaymentState` or `Currency` | Each has an `unknown` case for a value the gateway added later; add a branch; for a state, treat it as not final. |

### Card form theme

Version 2.0 renamed every parameter and split the composite ones. There are no aliases: a 1.x theme
stops compiling, and the table below says what to write instead. The values carry over as they are,
and 2.0 keeps almost all of the platform defaults 1.x had, so a mechanical rename leaves the form
looking much as it did. **One default changed**: `inputBackgroundColor` is now `.clear` where 1.x
filled the inputs with `Color(.systemBackground)`, so the surface behind the form shows through.
Set it back explicitly if your layout relied on the opaque fill.

| 1.x | 2.0 |
| --- | --- |
| `textColor` | `labelColor` and `inputTextColor` |
| `backgroundColor` | `inputBackgroundColor` |
| `borderColor` | `inputBorderColor` |
| `focusedBorderColor` | removed — the border no longer changes color on focus |
| `errorColor` | `errorTextColor` |
| `borderWidth` | `inputBorderWidth` |
| `cornerRadius` | `inputBorderRadius` |
| `labelFont` | `labelFontSize` and `labelFontWeight` (and `fontFamily`) |
| `font` | removed — it never reached the inputs; `fontFamily`, `inputFontSize` and `inputFontWeight` style them now |
| `spacing` | `groupSpacing` |
| `textFieldPadding` | `inputPaddingVertical` and `inputPaddingHorizontal` |

The cut to native rendering removed eight keys that 1.x never had but the 2.0 branch did carry for
a while. They are gone from the type, so setting one is a compile error rather than a surprise.

| Removed in 2.0 | Instead |
| --- | --- |
| `inputBorderCollapse` | nothing: adjacent native fields cannot share a border |
| `inputBorderStyle` | nothing: every field renders bordered, and the web's `underline` is a shape the SDK would have to paint itself |
| `focusRingWidth`, `focusRingColor` | nothing: marking the active field is something the SDK would have to paint, so neither platform marks it |
| `focusGradientStart`, `focusGradientEnd` | nothing: marking the active field is something the SDK would have to paint, so neither platform marks it |
| `inputLetterSpacing` | `labelLetterSpacing` still applies to labels |
| `inputLineHeight` | `inputHeight` to set a minimum height |

Two behaviors change. An invalid field now takes `inputErrorBorderColor` on its border, which an
integration only sees while it renders inline errors; on the default `validation: .hidden` nothing
changes. And a focused field no longer recolors its border at all, which 1.x did through
`focusedBorderColor`.

---

## Example app

```bash
cp example/Config/Local.xcconfig.example example/Config/Local.xcconfig
open example/example.xcodeproj
```

Fill in `example/Config/Local.xcconfig`, then select the `example` scheme, choose a simulator, and
Run (⌘R).

The app opens on a launcher with two destinations and an environment badge:

- **Demo checkout** — a realistic e-shop checkout (`CheckoutView`/`CheckoutViewModel`) that
  exercises every payment method — card form, Apple Pay, a saved card token, and bank transfer —
  through one consistent flow: the payment and its session are opened when the checkout appears,
  and every method charges that session and follows it with `awaitChargeState`, which polls the
  charge to a result and runs any 3DS challenge on the way. A payment is single-use, so after a
  decline the checkout opens a new payment at once; an error from before a charge existed keeps
  the payment.
- **Developer sandbox** (`ContentView`) — the original four-section console described below, for
  poking at each `PaymentSession` method individually and reading the raw JSON response.
- The **environment badge** at the bottom names the gateway both surfaces talk to. It is a
  read-only indicator: `GOPAY_DEMO_BASE_URL` decides the environment at launch and it stays put
  for the whole run, so the label can never disagree with what the SDK is actually using.

`GOPAY_DEMO_BASE_URL` in `Local.xcconfig` picks the gateway: empty uses the SDK's sandbox host, a
URL selects Development and points it there. The other four keys are the merchant credentials.

The Developer sandbox has four sections — **1.** simulated merchant backend, **2.** payment
session, **3.** operations (status, Apple Pay, card token, charge, charge state, 3DS, QR), and
**4.** card form → JWE. Sections 3 and 4 appear once a session is live.

### Demo app against the released SDK

The demo builds against the SDK in this checkout, so a change to the SDK shows up in the demo
straight away. To build it against the released SDK instead, the Swift package an integrator gets
by following [Installation](#installation), switch the project:

```bash
./scripts/demo-sdk-source.sh released   # gopay-ios-sdk at exactly the version in GopaySDK.podspec
./scripts/demo-sdk-source.sh local      # back to this checkout
```

Close the project in Xcode before switching. The script changes only the package reference in
`example/example.xcodeproj` and removes the `Package.resolved` that `released` creates. Commit the
project in `local`: that is what development builds; CI builds only the SDK.

`released` builds only while the demo uses nothing but released API. On a branch that changes the
SDK ahead of a release, the build fails on the missing symbols, and that is expected.

See [`example/README.md`](example/README.md) for the full walkthrough.

---

## Operational data

The SDK sends GoPay basic diagnostic data about its own behaviour: which SDK operation ran, the
HTTP status it got back, how long it took, what the request and response said (redacted, see
below), and, when the SDK raises an error, the SDK's own error code and message. This is always on.
There is no switch and nothing to configure, because a signal produced only by the merchants who
opted in describes those merchants rather than the SDK. The debug log flag does not change what is
sent; with it on, the SDK logs one line per event, its type and name, without its content.

Alongside those it reports the lifecycle around a payment: the SDK being initialized, a payment
session starting and closing, the card form appearing and disappearing, and the 3DS verification
screen being opened, with the verification page's address but none of its parameters. Each step of
an Apple Pay payment is reported as it happens (the sheet opening, the authorization, the charge and
the result the sheet was given, or the sheet being closed without paying), and so is the answer to
whether the device can pay with Apple Pay. Every event carries the SDK version, the platform, which
payment method and flow it belongs to, the id of the payment being paid, your `clientId`, a random
id for the app process, the event's position among those the app process sent, and your app's
bundle identifier. The numbering runs across every SDK instance of the process, so a re-initialized
SDK continues it; the browser SDK numbers per browser tab.

Every event also carries the time on the device's own clock (`client_time`), so a report that
arrives late can be told from one that happened late. And when a report fails to arrive, because
the device is offline or the ingest answers with an error, the SDK counts it and sends the running
total with the next event that does arrive (`unsent`), so a gap in the numbering of the events can
be told to have been lost before reaching GoPay or after.

Some events describe something your customer did rather than something the SDK did. One is that
they submitted the card form, or authorised in the Apple Pay sheet. The others say how they got on
with the card form: that they started filling it in, and whether a field arrived whole (a paste);
when the card became complete; which fields were in error, with which code (`required` for an empty
field, `pattern` for anything else the form refuses) and what raised it (`submit`, `input` or
`blur`); when your code asked for the JWE and whether the card was complete then; and, when the
visit ends, a summary with counts and how it ended. A visit ends with the JWE (`submit`, with the
card as it was before the SDK empties the form; typing into the form again, or submitting it,
starts a new visit with its own summary), or with the form leaving the screen (`encrypt-error`
when the last submit failed to encrypt and nothing was typed after it, `unmount` otherwise). The
times of a second visit, a second card after a declined one, still count from when the form
appeared, not from the start of that visit. These steps carry only states (`empty`, `partial`,
`complete`), codes, yes or no, counts, and times counted from the form appearing. That is the
whole of it: no field contents, no keystrokes, no lengths or digit counts, no timing of individual
fields, nothing derived from the card data, not even the length of the encrypted payload.

**What it never contains.** Card numbers, CVV, the encrypted card payload, card tokens, wallet
payment data, `payment_secret`, access tokens, credentials, 3DS or ACS redirect parameters, and
personal data such as e-mail, phone, name, address or IBAN. Request and response bodies are
redacted on the device before they are sent, and not by a field list alone: every field whose name
marks it as a secret, a token, card or wallet data, a redirect or personal data is replaced with
`[redacted]`; the payment instrument of a charge is dropped whole, whatever its fields are called;
every text value that survives is still stripped of PAN-shaped digit runs, token-shaped strings,
e-mail addresses and query strings; and each body is cut at 2 000 characters. Request paths are
sent as templates (`/payments/{id}/charge`) rather than as the URLs actually called, error messages
are the SDK's own text with the same scrub, and the token request reports only the form it sent,
never the token that came back. The BIN lookup behind `submitCardFormWithMetadata` is reported
without its request, and with its answer only for a 2xx response, so the first digits of a card
number are not in the data either. The payment id itself is sent as its own field: it is what
ties the events of one checkout together, and it identifies a payment rather than a person.

**What it does contain that concerns you.** Every request carries the device's IP address, as any
HTTP request does, and GoPay keeps it with the data, together with the SDK's own User-Agent (which
names the SDK and its version, not the device or the person) and your app's bundle identifier. The
data is therefore pseudonymised personal data, not anonymous. GoPay processes it under legitimate
interest to keep the payment integration working and diagnosable. When a payment session starts,
the SDK sends GoPay the languages set on the device, and GoPay records them with the payment
together with the IP address the request came from.

**What you should do.** Reflect this in your own privacy notice: you are the controller for your
checkout, and your customers' data is being processed in your app. The reports go to
`https://lx.gopay.com` (production) or `https://lx.sandbox.gopay.com` (sandbox); a `.development`
environment sends none.

Delivery is fire-and-forget: each report gives up after 10 seconds, nothing is retried, nothing is
stored on the device, and a failed one is counted but never shown or thrown. Nothing here can delay
or fail a payment. Six separate caps limit how much one payment session can produce (API reports,
lifecycle markers, Apple Pay steps and card form summaries, errors, card form steps, and card form
field errors), so a flood of any single kind cannot crowd out the others.
The caps start over with every payment session, because the SDK lives as long as your app, not as
long as one checkout. Unit or integration tests of your own that initialize the SDK against the
sandbox send real reports to the sandbox ingest, like any other run of the SDK.

---

## Security notes

- `payment_secret` and the payment-scoped JWT live in memory only — never written to disk, and
  wiped by `close()`.
- `PaymentCardForm` keeps PAN and CVV inside the SDK; you only ever receive a JWE.
- Card data lives in memory only while the form needs it: the SDK's copy is dropped after a
  successful `submitCardForm()`, when the form disappears, and on demand via `clearCardFormData()`
  (PCI DSS 4.0.1, req. 3.3.1 — SAD must not be retained once no longer needed). Each of those also
  empties the form's visible fields, so the card is not left on screen holding a reference the SDK
  has already let go of. Swift strings cannot be securely overwritten, so this releases the
  references rather than zeroing bytes.
- A `GopayCardData` you print, log or `dump` shows only the last four digits of the card number and
  hides the CVV, so a card you collect yourself does not end up in a log or a crash report whole.
  Its encoding for the JWE is unchanged.
- The card form covers itself while your app goes to the background, so the snapshot iOS keeps
  for the app switcher shows no card, and while the screen is recorded, mirrored or shared, then
  with a short notice in the form's language. The cover only hides the fields; the card the user
  typed stays as it was. iOS cannot keep a view out of a recording the way Android's `FLAG_SECURE`
  does, so this is detection rather than prevention: the form hides once iOS reports the capture
  and cannot hide what was captured before. Screenshots are not covered, since iOS reports them only
  after they are taken. The cover is off in Debug builds of your app, the way the Android SDK keeps
  `FLAG_SECURE` off in a debuggable build, so your own screenshots, UI tests and snapshot tests of
  the form keep working; it is on in every other build and has no switch. Unlike on Android, this
  is decided when the SDK is compiled rather than at run time: the cover is off wherever the SDK is
  built with the `DEBUG` condition, which Swift Package Manager and CocoaPods set for your debug
  configurations. A custom configuration, such as Staging, has the cover unless it builds the SDK
  as debug. While the screen is captured the form also ends the input, so the keyboard goes away
  rather than showing the keys being tapped, and VoiceOver does not read the covered fields.
  The background cover follows the whole app going inactive, not a single scene: on an iPad with
  several windows of your app, a form in a scene that goes to the background while another stays
  active is not covered.
- Card data is encrypted with RSA-OAEP-256 + A256GCM using the merchant public key, fetched for
  every encryption and never cached.
- Payment creation needs merchant credentials and must stay on your server; the SDK cannot create
  payments and never sees the merchant secret.

### What your app must do

A checklist for a secure release. The same list, in the same order, is in the Android SDK's README.

- **Ship release builds with debug off.** Turn `debugLoggingEnabled` on in Debug builds only, so no
  release build writes the SDK's debug output to the device log:

  ```swift
  #if DEBUG
  let debugLoggingEnabled = true
  #else
  let debugLoggingEnabled = false
  #endif

  GopaySDK.shared.initialize(
      with: GopayConfig(environment: .production, /* … */ debugLoggingEnabled: debugLoggingEnabled)
  )
  ```
- **Use the SDK as released.** Do not fork or patch it. Security fixes reach your app only through
  released versions, so keep the dependency current.
- **Know what third-party keyboards and accessibility services see.** A third-party keyboard sees
  every key the user taps, the card number included, and only your app can turn such keyboards
  off, the SDK cannot. Return `false` for `.keyboard` from your app delegate:

  ```swift
  func application(
      _ application: UIApplication,
      shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier
  ) -> Bool {
      extensionPointIdentifier != .keyboard
  }
  ```

  In a SwiftUI app, attach the delegate with `@UIApplicationDelegateAdaptor`. This applies to your
  whole app, so the user gets the system keyboard everywhere in it. Accessibility
  on iOS is the system's own: VoiceOver reads the form's labels, and the CVV is announced as a
  secure field.
- **Tell your customers about the operational data.** The SDK sends GoPay diagnostic data that you
  reflect in your privacy notice and in your app's App Store privacy details, see
  [Operational data](#operational-data) and [App Store privacy and PCI DSS](#app-store-privacy-and-pci-dss).

### App Store privacy and PCI DSS

- The SDK ships a privacy manifest (`PrivacyInfo.xcprivacy`) that declares Payment Info, used for
  app functionality and not for tracking. Xcode adds it to your app's privacy report. What you
  declare for your app in App Store Connect is yours to decide, see Apple's
  [App Privacy details](https://developer.apple.com/app-store/app-privacy-details/), Payment Info
  in particular.
- The manifest also declares Other Diagnostic Data, for the [operational data](#operational-data)
  the SDK sends GoPay: used for app functionality and not for tracking, and linked, because the
  payment id it carries ties the data to the payment and so to the payer.
- According to the GoPay guide
  ([PCI DSS scope](https://api-docs.gopay.com/en/docs/01-security.md)), an integration where the
  GoPay SDK collects and encrypts the card and your code handles only the resulting JWE or card
  token qualifies for SAQ-A. The guide says your code must not collect card data itself or build
  the JWE: the GoPay client SDK is the only supported source of a JWE. `PaymentCardForm` is that
  integration. `encryptCardData(_:)` with a card your own code collected is not, see
  "Card form → JWE".

## Testing

```bash
cd sdk
xcodebuild test -project sdk.xcodeproj -scheme sdk \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

The tests live in `sdk/sdkTests` and run through the `sdk` Xcode project — `Package.swift`
declares no test target, so `swift test` will not find them.

### Replacing the session in tests

`PaymentSession` implements `PaymentSessionApi`, which has every call an integration makes on a
session. Let your code depend on `PaymentSessionApi`, hand it the real session in the app and
your own implementation in tests. The response models have public initializers, so the fake can
return any answer; `PaymentOutcome` takes the `outcome` and the `payment`, and its `charge` is
still the one in the payment. The protocol is `Sendable`, so the session can cross to another
actor or task as `any PaymentSessionApi`; a fake has to be `Sendable` as well: an actor, a
`final class` of constants as below, or a class that guards its state and is marked
`@unchecked Sendable`.

```swift
// The app's code knows the session only as the protocol.
struct Checkout {
    let session: any PaymentSessionApi

    func resultText() async throws -> String {
        switch try await session.getPaymentOutcome().outcome {
        case .paid: return "Paid"
        case .declined: return "Declined"
        case .notCharged: return "Not charged"
        case .undecided: return "Waiting"
        }
    }
}

// In the app:  Checkout(session: try await GopaySDK.shared.startPaymentSession(...))
// In a test:   Checkout(session: FakeSession())
final class FakeSession: PaymentSessionApi {
    let paymentId = "p1"

    func getPaymentOutcome() async throws -> PaymentOutcome {
        PaymentOutcome(outcome: .paid, payment: PaymentDetails(
            id: paymentId, orderNumber: "ORD-1", state: .paid, amount: 1000, currency: .czk,
            gatewayUrl: "https://gw.example/p1", customer: PaymentCustomer(email: "jan@example.com"),
            charge: ChargePaymentResponse(id: "ch1", state: .succeeded)
        ))
    }

    // …the other calls of the protocol, each returning what the test needs.
}

@Test func aPaidPaymentReadsAsPaid() async throws {
    #expect(try await Checkout(session: FakeSession()).resultText() == "Paid")
}
```

The SDK's own tests do the same in `sdk/sdkTests/PaymentSessionApiTests.swift`, with a fake that
implements the whole protocol.

One suite, `TelemetryIngestValidationTests`, sends an event of every kind to an operational-data
ingest that answers schema errors with 400, and runs only when its `/events` URL is given:
`TEST_RUNNER_GOPAY_TELEMETRY_VALIDATION_URL=<url> xcodebuild test …`. Without it the suite is
skipped.

## Releasing

Releases are cut by **semantic-release** on `master`: it derives the version from the commit
messages, bumps `package.json`, rewrites `CHANGELOG.md`, and creates and pushes the git tag.
commitlint enforces conventional commits with a `GPMOB-` reference, so the commit message is what
picks the next version. Don't tag by hand — SPM consumers resolve the tag semantic-release made.

A release runs only when someone starts the manual `release` step in the Bitbucket pipeline of the
newest commit on `master`. The pipeline then pushes the release commit and its tag to GitHub.

The tag creates the GitHub release on its own: the `GitHub release` workflow names it after the
version and takes its notes from `CHANGELOG.md` at the tag. To create one for an older tag, or to
rewrite its notes, run the workflow by hand with that tag.

`@semantic-release/exec` runs [`scripts/set-version.sh`](scripts/set-version.sh) as part of that
same release, which rewrites `spec.version` in `GopaySDK.podspec`, the `GopaySDK.version` constant
in [`sdk/sdk/GopaySDK.swift`](sdk/sdk/GopaySDK.swift) and the Swift package's `from:` in
[Installation](#installation) to match — all are committed by `@semantic-release/git` alongside
`CHANGELOG.md` and `package.json`, so a release can't leave them out of sync. Run it by hand if you
ever need to (e.g. to check what a release would rewrite):

```bash
./scripts/set-version.sh 1.6.0
```

Nothing is pushed to CocoaPods any more: Trunk is read-only from December 2, 2026, and 3.2.0 is the
last version there. `GopaySDK.podspec` stays in the repository, and its `spec.version` follows the
release.

---

## Contributing

This SDK and the [Android SDK](https://github.com/gopaycommunity/gopay-android-sdk)
are one product with one public API (see [Shared API with Android](#shared-api-with-android)).
A change to the public API, the error codes, the request and response models or the demo app gets
the same change in the Android SDK; a difference that stays is a deliberate one and is written down
in both READMEs.

- The error codes (`AUTH_*`, `PAYMENT_*`, …, listed in
  [`sdk/docs/ERROR_CODES.md`](sdk/docs/ERROR_CODES.md)) are a contract shared by both SDKs and
  the React Native SDK on top of them. A code is never added, renamed or given another meaning on
  one platform only.
- The source of truth for the gateway API is GoPay's
  [OpenAPI specification](https://api-docs.gopay.com/spec/en/payments.yaml) with the
  [API documentation](https://api-docs.gopay.com/en/api).
- The card form is built on the platform's own controls (UIKit text fields in SwiftUI). Custom
  drawing does not belong in the SDK; theming is a choice on top of the native default.

---

## License

MIT — see [`LICENSE`](LICENSE). `GopaySDK.podspec` declares the same.
