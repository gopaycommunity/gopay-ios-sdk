# What 3.0 changes

3.0 gives the iOS and Android SDKs one public API: the same names, the same shape of data and
the same behaviour, so an integration reads the same on both and the React Native SDK can sit on
top of either. It also closes what the first integrations asked for: Android no longer needs an
Activity on every call, `PaymentSession` can be replaced in tests, and the wallet check has one
form. This list is the same in both SDKs.

A name that 2.x documented and 3.0 only renames stays in 3.0 as a deprecated alias that points
at the new name, so an integration written against 2.7 builds with warnings. What breaks a build
is listed under "Breaking" at the end.

## Renamed

The brand stays only in the entry point and in names that would be too general without it, and
the QR models share the `Qr` of `QrPaymentDetails`, so a type of the SDK is not mistaken for one
of the app.

| | iOS 2.7 | Android 2.7 | 3.0 on both |
|---|---|---|---|
| Config | `GopaySDKConfig` | `GopayConfig` | `GopayConfig` |
| Debug logging | `enableDebugLogging` | `debug` | `debugLoggingEnabled` |
| Environment | `GopayEnvironment` | `Environment` | `GopayEnvironment` |
| Custom environment | `.development(baseURL:)` | `DEVELOPMENT(customUrl)` | `development(baseUrl)` in the platform's case style |
| API address | `baseURL` | `apiBaseUrl` | `baseUrl` |
| Error code | `code` | `errorCode` | `code` |
| HTTP status of an error | `httpStatus` | `getHttpStatusCode()` | `httpStatus` |
| Card form | `GopayCardForm` | `PaymentCardForm` | `PaymentCardForm` |
| Card form theme | `GopayCardFormTheme` | `PaymentCardFormTheme` | `PaymentCardFormTheme` |
| Validation mode | `GopayCardFormValidationDisplay` | `CardFormValidationDisplay` | `PaymentCardFormValidationDisplay` |
| Card data | `GopayCardData` | `CardData` | `GopayCardData` |
| Return address | `returnURL`, `chargeReturnURL` | `returnUrl` | `returnUrl`, `chargeReturnUrl` |
| 3DS redirect address | `redirectURL` | `redirectUrl` | `redirectUrl` |
| Result of `getStatus()` | `PaymentDetails` | `PaymentCreateResponse` | `PaymentDetails` |
| Gateway address of a payment | `gatewayUrl` | `gwUrl` | `gatewayUrl` |
| QR recipient | `QrRecipient` | `BankTransferRecipient` | `QrRecipient` |
| QR recipient account | `QrRecipientBankAccount` | `RecipientBankAccount` | `QrRecipientBankAccount` |
| QR local account | `QrLocalBankAccount` | `BankAccountLocalDetails` | `QrLocalBankAccount` |
| QR international account | `QrInternationalBankAccount` | `BankAccountInternationalDetails` | `QrInternationalBankAccount` |
| QR recipient address | `QrRecipientAddress` | `RecipientAddress` | `QrRecipientAddress` |
| Hungarian QR code | `mnbQR` | `mnbQr` | `mnbQr` |
| `GopayLocales.register` | `(strings, for: code)` | `(code, strings)` | the code first, then the strings |

The error type keeps the name its platform expects: `GopaySDKError` on iOS, `GopaySDKException`
on Android.

## Deprecated

The platform names of the wallet, in favour of the names both SDKs share since 2.2:

- iOS `PaymentSession.getApplePayInfo()` and `chargeWithApplePay(browserData:challengePreference:)`;
  use `getWalletInfo()` and `chargeWithWallet(browserData:challengePreference:)`.
- Android `GopaySDK.isGooglePayAvailable(activity, info)`, `PaymentSession.getGooglePayInfo()` and
  `chargeWithGooglePay(activity, browserData, challengePreference)`; use `isWalletAvailable()`,
  `getWalletInfo()` and `chargeWithWallet(browserData, challengePreference)`.

iOS `GopaySDK.canUseApplePay()` stays as it is: a synchronous check a view can read, which the
`async` `isWalletAvailable()` cannot be.

## One shape on both platforms

- `isWalletAvailable`: a static call that takes no Activity, Context or environment, and never
  throws: where the SDK cannot tell, before `initialize` or without a Context, the answer is
  `false`. Android keeps its optional `info`. The Android forms of 2.x, the instance method with an Activity and
  the static one with a Context and the environment, are deprecated.
- Which fields are optional follows the API:
  - `PaymentDetails`: `orderNumber`, `gatewayUrl` and `customer` are always present. iOS gains
    `customer` and stops treating the other two as optional.
  - `QrPaymentDetails`: `recipient` and `qrCode` are always present, and so are the four fields
    of `QrLocalBankAccount`. iOS stops treating them as optional, Android `recipient`.
  - `PaymentInstrumentData.details` is optional. iOS stops treating it as always present.
- An empty card form has its own error code, `VALIDATION_008`. `VALIDATION_007` stays for a
  form whose data is not valid. In 2.x both threw `VALIDATION_007` and differed only in the
  message.
- The "on submit" validation mode: today iOS takes a `Binding<Bool>` the host can raise itself,
  Android takes nothing. Both get the same shape, and the host can raise the flag on both.
- iOS `PaymentCardForm.isValid` is a `Binding<Bool>`, no longer `Binding<Bool?>`.
- The request timeout, which only Android had as `requestTimeoutMs`, is in the iOS config too,
  as `requestTimeout` in seconds. Each platform keeps the default it had, 60 seconds on iOS and
  30 on Android. A value the client cannot use, zero, negative or out of range, falls back to
  that default on both.

## Added

- Android takes the Context in `GopaySDK.initialize(context, config)` and follows the current
  Activity itself. In `chargeWithWallet`, `chargeWithCardToken`, `chargeWithEncryptedCard`,
  `handle3dsVerification`, `BrowserData.deviceDefault` and `AwaitChargeOptions` the Activity
  becomes optional, as `presenting` is on iOS: a call may still name the screen to open from, and
  the SDK uses the one in front when it does not. `initialize(config)` is deprecated; a call
  that needs the Context it did not get fails with `CONFIG_004`.
- A 3DS challenge waits for a screen to open from while the charge is still read, so a rotation
  or a return from the background needs nothing from the app. Google Pay does not wait: without
  a screen in front it fails with `PAYMENT_003` at once. A challenge screen that does not appear
  within 30 seconds of being started ends the call with `PAYMENT_010`, a Google Pay sheet that
  does not appear with `PAYMENT_003`, since nothing was charged.
- `PaymentSessionApi`: a protocol on iOS and an interface on Android that `PaymentSession`
  implements, so an app can put its own implementation in its tests.
- Public initializers for the response models on both platforms, `PaymentOutcome` included, so
  a test can build the value a call returns.

## Removed

Public only by accident, or deprecated in 2.x. Nothing here has a replacement to move to,
except where one is named.

Both platforms:

- `currentToken()`, `invalidateToken()` and `reauthenticate()` on `PaymentSession`. The session
  authenticates on its own.
- `ChargePaymentResponse.returnUrl`, deprecated in 2.x. `handle3dsVerification` takes the
  `callback.return_url` the backend created the payment with.
- `BrowserDataDetected`, which only the SDK reads.

iOS:

- `GopaySDKErrors`. The SDK throws `GopaySDKError` with a code; compare the code, not the
  message.
- `DefaultNetworkClient`, `JwtUtils`, and the deprecated `GopaySDKError.Code.configMissingParameter`
  (`CONFIG_003`).

Android:

- The old card form callbacks `onEncryptionComplete`, `onFormReady` and `onValidationError`, with
  `CardEncryptionResult` and `CardValidator.CardValidationResult`; use
  `GopaySDK.submitCardForm(formId)` and `clearCardFormData(formId)`.
- `NetworkConfig` and `GopaySDK.sslSocketFactory` / `trustManager` / `certificatePinner`.
- `JsonUtils`, `Base64Utils`, `JwtUtils`, `UrlUtils`, the validators and visual transformations of
  the card form, `HelperText`, `formatExpirationDate`, and the deprecated `GopayErrorCodes`
  constants the SDK never throws, except `CONFIG_004`, which it throws from 3.0 on.
- `PaymentCreateRequest`, `PaymentCallback`, `AdditionalParam`, `CardFormUrl` and
  `InputFieldConfig.hasError`, which the SDK neither reads nor sends.
- `ApplePayHeader` and `PaymentCardInput.applePay`.
- The `GopaySDKException` constructor of 2.0.0 and the `PaymentCardForm` signatures of 2.1.0 and
  2.4.0, kept in the bytecode only for hosts built against an older 2.x.

## Fixed on the way

- Android no longer passes on a `requestTimeoutMs` it cannot use, and a timeout under two
  seconds no longer switches the connection timeout off.
- Android rejects an API address that carries credentials, as iOS does.
- Android telemetry knows the app's origin from `initialize` on.
- The wallet availability docs say that saved cards are not checked.
- The demo apps no longer print `payment_secret` or the encrypted card.

## Unchanged

The payment flow, every error code but the new `VALIDATION_008`, Android's `CONFIG_004` and
the removed iOS `CONFIG_003`, the manual wallet path
(Android `GooglePayHelper`, the iOS `applePay` card input), `GopayLocales` apart from the order of `register`, the units of
`AwaitChargeOptions` (seconds on iOS, milliseconds in names ending `Ms` on Android), the
redirect of `handle3dsVerification` (`URL` on iOS, `String` on Android), and the entry point
(`GopaySDK.shared` on iOS, `GopaySDK.getInstance()` on Android).

What the React Native card form needs on top, validity per field, the form's own height and its
theme keys, comes with the React Native SDK.

## Breaking

What an integration written against 2.7 has to change before it builds:

- Android `Environment` is `GopayEnvironment`; an alias cannot cover `Environment.SANDBOX`,
  `Environment.PRODUCTION` or `Environment.DEVELOPMENT(url)`.
- Three more Android shapes an alias cannot cover: `GopayConfig.copy(debug = …)`, `debug` named
  after more than one positional argument of the `GopayConfig` constructor, and
  `DEVELOPMENT(customUrl = …)` with the argument named.
- iOS `case .development(baseURL: let url)` in a `switch`; `case .development(let url)` keeps
  working.
- The fields under "One shape on both platforms" that changed between optional and always
  present.
- iOS `isValid` as `Binding<Bool>`, and the shape of the "on submit" validation mode.
- Code that tells an empty form from an invalid one by the error message: compare
  `VALIDATION_008` and `VALIDATION_007`.
- Everything under "Removed".

## 3.1.0

- **Card metadata with the JWE.** `submitCardFormWithMetadata` returns the JWE together with what
  the gateway knows about the card (the BIN lookup): its scheme, whether it is a corporate card,
  its brand, debit or credit, the issuer and the issuer's country. `submitCardForm` is unchanged.
- **The card form checks the card brand.** It accepts Visa, Visa Electron, Mastercard and Maestro;
  a number of any other brand is refused like one that fails the Luhn check, and the submit throws
  `VALIDATION_007`. `encryptCardData` is unchanged.

## 3.1.1

- A second `initialize` with the same connection (the environment, including the base URL of a
  development one, `clientId`, `shareableKey`, the request timeout and `debugLoggingEnabled`) keeps
  the open payment sessions and sends no second `init` event; only `errorCallback`, `locale` and
  `customLocales` take effect, and on Android the Context. With a different connection it switches
  and closes every open payment session. Before, iOS kept the sessions on the old connection and
  Android left them open and unreachable.

## 3.2.0

3.2 adds to 3.1 and removes nothing. The API changes are below; the README of each SDK has the
full list under "What changed in 3.2", fixes of one platform only included.

- The default request timeout is 30 seconds on both platforms; the iOS SDK waited 60 before.
- The 3DS return URL is matched up to a boundary: the return URL itself, or an address that
  continues it with `/`, `?`, `#` or `&`.
- The expiration and the CVV take the digits 0 to 9 only, as the card number has since 3.1.
  `encryptCardData` refuses digits of other scripts in any field with `VALIDATION_007`.
- `initialize` replaces the custom locales of the one before; locales added with
  `GopayLocales.register` stay.
- A second start for a payment with a live session throws `AUTH_012` at once, before the token
  request.
- One submit per form at a time: a second `submitCardForm` or `submitCardFormWithMetadata` while
  the first runs returns the first call's result.
- The older of two forms under one `formId` is read again when the newer one leaves.
- A submit raises `submitAttempted` in the hidden validation mode too, as the Android form
  already did. On iOS, the `validation` and the `submitAttempted` binding changed on a form on
  screen reach the SDK, as on Android. A form the host stops driving carries on from the last
  value it showed.
- On Android, `GopaySDK.clearCardFormData(formId)` works before `initialize`, as it does on iOS.
- On iOS, `fontFamily` takes the name of a font family as well as the PostScript name of a face,
  in any letter case, and the weights pick the face; the Android theme takes a family already.
