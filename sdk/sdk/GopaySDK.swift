import Foundation
import PassKit

/// Main entry point for the GoPay SDK.
///
/// Usage:
/// 1. `GopaySDK.shared.initialize(with: GopayConfig(environment:, clientId:, shareableKey:))`
///    once on app start.
/// 2. The merchant backend creates a payment and returns `payment_id` + `payment_secret` to the
///    device.
/// 3. `try await GopaySDK.shared.startPaymentSession(paymentId:, paymentSecret:)` — returns a
///    ``PaymentSession`` scoped to that single payment.
/// 4. All charge / status / Apple Pay / 3DS operations run through `session.*`. Multiple sessions
///    can run concurrently — they're keyed by `payment_id` and never share credentials.
/// 5. `await session.close()` when done; the `payment_secret` and JWT are wiped from memory.
///
/// Card collection: ``encryptCardData(_:)`` (or ``submitCardForm(formId:)`` with a
/// `PaymentCardForm`) returns a JWE that the host app forwards to its backend; the merchant backend
/// calls `POST /cards/tokens`. The mobile SDK never touches that endpoint.
/// ``submitCardFormWithMetadata(formId:)`` returns the JWE together with what the gateway knows
/// about the card.
///
/// `@unchecked Sendable` so that ``shared`` can be used from any actor under Swift 6. Every
/// mutable property is guarded: the configuration, its telemetry, the gateway objects made from
/// it and the registry of its sessions by `configLock`, replaced together by an
/// ``initialize(with:)`` with another connection; the card forms by `cardFormDataLock`; the
/// sessions live in an actor. The six test hooks, `makeTelemetry`, `makeNetworkClient`,
/// `beforeRetiringReplacedSessions`, `beforeDroppingClosedSession`, `warnSink` and
/// `deviceLanguages`, are set by tests before the SDK is used and by nothing else.
public class GopaySDK: @unchecked Sendable {

    /// The current version of the SDK.
    ///
    /// A compiled-in constant rather than an Info.plist lookup: under Swift Package Manager the
    /// SDK links statically into the host app, so `Bundle(for:)` resolves to the *app* bundle and
    /// would report the integrating app's `MARKETING_VERSION` instead of the SDK's.
    ///
    /// - Note: Rewritten automatically on release by `scripts/set-version.sh`. Don't edit by hand.
    public static let version = "3.1.1"

    /// The shared instance of the SDK.
    public static let shared = GopaySDK()

    /// Fallback return URL for the 3DS verification.
    ///
    /// ``PaymentSession/handle3dsVerification(redirectUrl:returnUrl:presenting:)`` watches for the
    /// `returnUrl` it is given, the address your backend created the payment with
    /// (`callback.return_url`). Only without a usable one does it wait for this address instead,
    /// and then the payment has to be created with it as `callback.return_url`. The 3DS WebView
    /// intercepts it and never actually loads it.
    public static let chargeReturnUrl = "https://gopay.com/sdk/charge-return"

    /// The current configuration for the SDK.
    ///
    /// Written by ``initialize(with:)`` on whatever thread the host calls it from and read by
    /// ``report(_:paymentId:)`` on whatever executor a failing call ends on, so both go through
    /// ``configLock``.
    public var config: GopayConfig? {
        configLock.lock()
        defer { configLock.unlock() }
        return storedConfig
    }
    private var storedConfig: GopayConfig?
    private let configLock = NSLock()

    /// Where the SDK's operational data goes: the ingest of the configured environment from
    /// ``initialize(with:)`` on, nowhere before it. Guarded by ``configLock`` like the config it
    /// is made from.
    var telemetry: Telemetry {
        configLock.lock()
        defer { configLock.unlock() }
        return storedTelemetry
    }
    private var storedTelemetry = Telemetry.disabled

    /// How ``initialize(with:)`` makes the telemetry for a configuration. Replaced in tests, which
    /// catch the uploads instead of sending them, like ``warnSink``; set before the SDK is used.
    var makeTelemetry: (GopayConfig) -> Telemetry = { Telemetry(config: $0) }

    /// How ``initialize(with:)`` makes the client the gateway is reached through. Replaced in
    /// tests, which answer the requests themselves, like ``makeTelemetry``; set before the SDK is
    /// used.
    var makeNetworkClient: (GopayConfig) -> AsyncHTTPClient = GopaySDK.defaultNetworkClient

    /// Awaited by the background close of an ``initialize(with:)`` with another connection before
    /// it retires the replaced registry. `nil` outside tests, which hold it to let a start register
    /// into the replaced registry first; set before the SDK is used.
    var beforeRetiringReplacedSessions: (@Sendable () async -> Void)?

    /// Awaited by a closed session before the SDK drops it from the registry. `nil` outside tests,
    /// which hold it to start the same payment again while the closed session is still
    /// registered; set before the SDK is used.
    var beforeDroppingClosedSession: (@Sendable () async -> Void)?

    /// The client the gateway is reached through outside tests.
    private static func defaultNetworkClient(for config: GopayConfig) -> AsyncHTTPClient {
        DefaultNetworkClient(baseUrl: config.environment.baseUrl, requestTimeout: config.requestTimeout)
    }

    /// The device's languages, which the session start sends GoPay to set the payment's language
    /// from. Replaced in tests, like ``makeTelemetry``, so they need not touch the
    /// ``GopayLocales/preferredLanguages`` hook other suites pin; set before the SDK is used.
    var deviceLanguages: () -> [String] = { GopayLocales.preferredLanguages() }

    /// What the SDK talks to the gateway through, made from one configuration.
    private struct Gateway {
        /// Async HTTP client used by the per-payment session API layer.
        let client: AsyncHTTPClient
        /// Unauthenticated token endpoint used to acquire payment-scoped JWTs.
        let authAPI: AuthAPI
        /// Shareable-key endpoints: the public key, and the browser data every charge completes
        /// itself with.
        let publicAPI: PublicAPI
    }

    /// Guarded by ``configLock`` and replaced together with the config it was made from, so a call
    /// that reads both while another thread initializes again gets the old pair or the new one.
    private var storedGateway: Gateway?

    /// The configuration and the gateway made from it, read together under ``configLock``; `nil`
    /// before ``initialize(with:)``.
    private var configured: (config: GopayConfig, gateway: Gateway)? {
        configLock.lock()
        defer { configLock.unlock() }
        guard let config = storedConfig, let gateway = storedGateway else { return nil }
        return (config, gateway)
    }
    /// Registry of live payment sessions keyed by `payment_id`. Supports concurrent payments.
    ///
    /// One per connection: an ``initialize(with:)`` with another connection puts a new one in its
    /// place and closes the sessions of the old one. Guarded by ``configLock``.
    private var sessionRegistry: SessionRegistry {
        configLock.lock()
        defer { configLock.unlock() }
        return storedRegistry
    }
    private var storedRegistry = SessionRegistry()
    /// The background close of the sessions of the connections ``initialize(with:)`` replaced,
    /// each waiting for the one before; ``closeAllPaymentSessions()`` waits for it. Guarded by
    /// ``configLock``.
    private var closingReplacedSessions: Task<Void, Never>?

    /// What a session is started over, read together under ``configLock``, so a session started
    /// while another thread initializes again gets the old connection whole or the new one;
    /// `nil` before ``initialize(with:)``.
    private var connection: (gateway: Gateway, telemetry: Telemetry, registry: SessionRegistry)? {
        configLock.lock()
        defer { configLock.unlock() }
        guard storedConfig != nil, let gateway = storedGateway else { return nil }
        return (gateway, storedTelemetry, storedRegistry)
    }

    /// Internal storage for card form data keyed by form ID (never exposed to the user).
    /// Entries are removed after a successful ``submitCardForm(formId:)``, when the form
    /// disappears, or via ``clearCardFormData(formId:)`` — SAD must not outlive its use
    /// (PCI DSS 4.0.1, req. 3.3.1). `private(set)` so tests can verify the cleanup.
    ///
    /// The card under a form ID is always the one of the form registered under it: a form that
    /// another one under the same ID has replaced writes nothing here (see
    /// ``updateCardFormData(_:formId:owner:)``), so it leaves nothing behind when it goes. The
    /// Android `CardFormStore` keeps the same rule.
    internal private(set) var internalCardFormData: [String: GopayCardFormData] = [:]
    /// The form IDs holding a card, in order of their last sync: the last one is the form a submit
    /// without an ID reads. The Android `CardFormStore` keeps the same order.
    private var syncOrder: [String] = []
    /// The form a submit without an ID reads: the most recently synced form that is on screen.
    /// For the tests; the SDK reads ``latestFormId()`` under the lock.
    internal var mostRecentFormId: String? {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        return latestFormId()
    }
    /// Guards the card data, its order and the handlers below: keystrokes write from the main
    /// thread while ``submitCardForm(formId:)`` reads and clears from whatever executor resumes it.
    private let cardFormDataLock = NSLock()

    /// What the SDK can tell a live ``PaymentCardForm``, and which form it is.
    struct CardFormHandlers {
        /// The form that registered, held weakly: the one object the form keeps for its whole
        /// life, so a second form under the same ID, as a navigation transition or a `key()`
        /// churn produces, does not let the first form's departure drop the second form's
        /// handlers and card. The Android `CardFormStore` keeps the same owner token.
        weak var owner: AnyObject?
        /// Wipes the fields the form still shows. Clearing ``GopaySDK/internalCardFormData``
        /// only drops the SDK's own copy; the digits the user typed stay on screen until the form
        /// itself is told to let go of them.
        let reset: () -> Void
        /// Tells a form that a submit was attempted, so it raises its `submitAttempted` flag in
        /// every validation mode and an `.onSubmit` form shows its errors. Called by
        /// ``GopaySDK/submitCardForm(formId:)`` before the card is validated, whatever the
        /// outcome, which is what the Android form does too.
        let submitAttempted: () -> Void
        /// Hands the SDK the card the form shows and its validity to the host, for a form that is
        /// registered again because the newer form under its ID left the screen.
        let resync: () -> Void
    }

    /// The handlers of every form on screen, keyed by form ID, in the order the forms registered:
    /// the last one is the form registered under the ID, the one the SDK reads, and the ones
    /// before it are forms the newer one covers. When the registered one leaves, the one under it
    /// is registered again (see ``unregisterCardFormReset(formId:owner:)``). The Android
    /// `CardFormStore` keeps the same order. Guarded by ``cardFormDataLock`` alongside the data
    /// they belong to.
    private var cardFormHandlers: [String: [CardFormHandlers]] = [:]
    /// The IDs a replaced form was warned about syncing under, once each, until a form registers
    /// under the ID again. Under ``cardFormDataLock``.
    private var warnedUnregisteredSyncs: Set<String> = []

    /// Initializes the SDK with the given configuration. Call once before any other operation.
    ///
    /// From here on the SDK sends GoPay operational data about its own behaviour, redacted on the
    /// device and never in the way of a payment, to the ingest of the configured environment; a
    /// `.development` environment sends none. See "Operational data" in the README.
    ///
    /// Calling it again, as React Native does on every reload, is safe. With the same connection
    /// (the environment, including the base URL of a `.development` one, `clientId`,
    /// `shareableKey`, `requestTimeout` and `debugLoggingEnabled`) the open payment sessions stay
    /// and no second `init` event is sent; only the new `errorCallback`, `locale` and
    /// `customLocales` take effect, for the sessions started before too. The new `customLocales`
    /// replace those of the previous call, with any connection: a code the new config leaves out
    /// is removed. Locales registered with `GopayLocales.register` stay. With a different
    /// connection the SDK switches and closes every open payment session, as
    /// ``closeAllPaymentSessions()`` does: ``getPaymentSession(_:)`` returns
    /// `nil` for them at once, ``startPaymentSession(paymentId:paymentSecret:scope:)`` for the
    /// same payment starts a new one, and a call on an old session fails with
    /// ``GopaySDKError/Code/authPaymentSessionClosed``, as after ``PaymentSession/close()``.
    /// The old sessions are closed in the background, since this call is synchronous: a call on
    /// one of them fails once that close has run, and a call made before may still finish over
    /// the old connection. ``closeAllPaymentSessions()`` waits for that close.
    /// - Parameter config: The configuration to use.
    public func initialize(with config: GopayConfig) {
        // The new customLocales replace those of the previous initialize, also with the same
        // connection: a code the new config leaves out goes back to the built-in strings.
        GopayLocales.replaceConfigured(config.customLocales)
        GopayLocales.setDefaultLocale(config.locale)
        configLock.lock()
        let kept = adoptIfSameConnection(config)
        configLock.unlock()
        if kept { return }

        let telemetry = makeTelemetry(config)
        let gateway = Self.gateway(client: makeNetworkClient(config), config: config, telemetry: telemetry)
        configLock.lock()
        // Another initialize with this connection may have got here first: keep what it made.
        if adoptIfSameConnection(config) {
            configLock.unlock()
            return
        }
        // Only a configured SDK has sessions to close; the registry of one that never was is
        // empty and kept.
        if storedConfig != nil {
            // Closed in the background: this call is synchronous and a close is not. The new
            // registry is in place before the lock opens, so a session for the same payment can
            // start at once. Each old session sends its `leave` through the telemetry it holds,
            // the old one.
            let replaced = storedRegistry
            let previous = closingReplacedSessions
            let hold = beforeRetiringReplacedSessions
            storedRegistry = SessionRegistry()
            closingReplacedSessions = Task {
                await previous?.value
                await hold?()
                await Self.closeSessions(of: replaced)
            }
        }
        storedConfig = config
        storedTelemetry = telemetry
        storedGateway = gateway
        configLock.unlock()
        // Said once here, unconditionally, because the first symptom otherwise is a CONFIG_006 on
        // an unrelated-looking call. Only `.development(baseUrl:)` can be empty — `.sandbox` and
        // `.production` carry their own hosts.
        if config.environment.baseUrl.isEmpty {
            print("[GopaySDK] The selected environment has no base URL, so every request will fail with CONFIG_006. Pass an absolute https:// URL to .development(baseUrl:).")
        }
        telemetry.initialized()
        // Resolve the real WebView User-Agent now, off the critical path, so the first charge's
        // browser_data doesn't pay the WKWebView construction + JS round-trip latency.
        Task { @MainActor in GopayUserAgent.prewarm() }
    }

    /// Resolves the ``GopayLocaleStrings`` the payment card form uses for its labels.
    ///
    /// Resolution order: `preferred` (if given and known) -> the SDK-wide `GopayConfig.locale`
    /// -> the device language -> Czech. Handy for reading the localized error / pay strings from
    /// host code (e.g. to display inline validation messages).
    public func currentLocaleStrings(preferred: String? = nil) -> GopayLocaleStrings {
        GopayLocales.resolve(preferred)
    }

    /// Takes `config` as the current configuration when it asks for the same connection, under
    /// ``configLock``: the same gateway, key and telemetry, so the sessions over them stay, and so
    /// does the telemetry, whose `init` GoPay has already had. Only what the host may change at
    /// run time is taken, the callback first: after a React Native reload the old one points into
    /// a JavaScript context that is gone.
    private func adoptIfSameConnection(_ config: GopayConfig) -> Bool {
        guard let current = storedConfig, storedGateway != nil, current.hasSameConnection(as: config) else {
            return false
        }
        storedConfig = config
        return true
    }

    /// Closes every session `registry` holds and refuses the ones still starting over it, which
    /// close themselves. What ``initialize(with:)`` does to the sessions of the connection it
    /// replaced.
    private static func closeSessions(of registry: SessionRegistry) async {
        for session in await registry.retire() {
            await session.close()
        }
    }

    /// Internal/test initializer for dependency injection. Sends no telemetry unless a test
    /// passes its own.
    internal init(
        config: GopayConfig? = nil,
        networkClient: AsyncHTTPClient? = nil,
        telemetry: Telemetry = .disabled
    ) {
        self.storedConfig = config
        self.storedTelemetry = telemetry
        if let config = config {
            let client = networkClient ?? Self.defaultNetworkClient(for: config)
            self.storedGateway = Self.gateway(client: client, config: config, telemetry: telemetry)
        }
    }

    /// The gateway objects for `config`, over `client`.
    private static func gateway(client: AsyncHTTPClient, config: GopayConfig, telemetry: Telemetry) -> Gateway {
        Gateway(
            client: client,
            authAPI: AuthAPI(client: client, telemetry: telemetry),
            publicAPI: PublicAPI(
                client: client, clientId: config.clientId, shareableKey: config.shareableKey, telemetry: telemetry
            )
        )
    }

    // MARK: - Payment sessions

    /// Starts a payment-scoped session.
    ///
    /// Performs the `POST /oauth2/token` call with `grant_type=payment_credentials` and basic auth
    /// `paymentId:paymentSecret` eagerly, so bad credentials surface at the start of the flow
    /// rather than on the first API call. The resulting JWT is held in memory only — neither the
    /// secret nor the token is persisted.
    ///
    /// Each `paymentId` may have at most one live session at a time; ``PaymentSession/close()`` it
    /// before starting another for the same payment, or reuse an existing one via
    /// ``getPaymentSession(_:)``. A second start for a payment that has a live session throws
    /// ``GopaySDKError/Code/authPaymentSessionAlreadyExists`` before anything goes out, whatever
    /// secret it carries and with or without a network.
    ///
    /// Once started, the session tells GoPay which SDK and version works with the payment, and
    /// GoPay sets the payment's language from the device's languages. This call returns once GoPay
    /// has been told, so a charge made right after it never overtakes that request; the start
    /// gives up waiting after 10 seconds without an answer. If the request fails, nothing throws
    /// and `errorCallback` is not called. A ``PaymentSession/close()`` during the wait ends it, and
    /// the start returns the closed session.
    ///
    /// Cancelling the caller during the wait closes the session and throws `CancellationError`,
    /// which is not reported through `errorCallback`.
    ///
    /// - Parameters:
    ///   - paymentId: The payment identifier issued by the merchant backend.
    ///   - paymentSecret: The matching `payment_secret`.
    ///   - scope: OAuth scopes to request. Defaults to ``PaymentSession/defaultScope``
    ///     (`payment:charge payment:read`), which are the only two the gateway grants for payment
    ///     credentials, so there is no wider one. A scope it does not accept throws
    ///     ``GopaySDKError/Code/authPaymentCredentialsInvalid``.
    /// - Throws: ``GopaySDKError`` with ``GopaySDKError/Code/sdkNotInitialized`` before
    ///   ``initialize(with:)``, ``GopaySDKError/Code/validationInvalidInput`` for an empty
    ///   `paymentId` or `paymentSecret`, ``GopaySDKError/Code/authPaymentCredentialsInvalid``
    ///   when the gateway turns the pair down, ``GopaySDKError/Code/authPaymentSessionAlreadyExists``
    ///   for a payment that already has a session, ``GopaySDKError/Code/authPaymentSessionClosed``
    ///   when an ``initialize(with:)`` with another connection overtook the start while it waited
    ///   for the token, which closed the session, or the token request's own error.
    public func startPaymentSession(
        paymentId: String,
        paymentSecret: String,
        scope: String = PaymentSession.defaultScope
    ) async throws -> PaymentSession {
        // A start that fails is still about this payment, so its error carries the id; a blank
        // one is no id at all.
        let reportedPaymentId = paymentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : paymentId
        return try await reported(paymentId: reportedPaymentId) {
            try await openPaymentSession(paymentId: paymentId, paymentSecret: paymentSecret, scope: scope)
        }
    }

    private func openPaymentSession(
        paymentId: String,
        paymentSecret: String,
        scope: String
    ) async throws -> PaymentSession {
        // Checked first, as the Android `getInstance()` is: without a config there is no gateway
        // to talk to, whatever the credentials look like.
        guard let (gateway, telemetry, registry) = connection else {
            throw notInitializedError()
        }
        // Blank, not only empty, as the Android `isBlank` check: a value of white space would
        // otherwise go to the gateway and come back as AUTH_010, a wrong-credentials answer for
        // what is a missing value.
        guard !paymentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GopaySDKError(.validationInvalidInput, message: "paymentId must not be empty")
        }
        guard !paymentSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GopaySDKError(.validationInvalidInput, message: "paymentSecret must not be empty")
        }

        // A payment that already has a live session is refused before the token request: a
        // second start then costs no request, and a wrong secret or a missing network does not
        // turn the answer into another error. The registration below still decides a race.
        try await registry.ensureNoSession(for: paymentId)

        telemetry.attach(paymentId: paymentId)
        let session: PaymentSession
        do {
            session = try await PaymentSession.create(
                paymentId: paymentId,
                paymentSecret: paymentSecret,
                scope: scope,
                authApi: gateway.authAPI,
                publicApi: gateway.publicAPI,
                client: gateway.client,
                callbacks: SessionCallbacks(
                    onClose: { [weak self] session in
                        await self?.beforeDroppingClosedSession?()
                        await registry.remove(session)
                    },
                    // The session outlives nothing of the SDK that made it: `shared` lives for the
                    // process, and a test instance that is gone has no callback left to call.
                    report: { [weak self] error, paymentId in self?.report(error, paymentId: paymentId) },
                    telemetry: telemetry
                )
            )
        } catch {
            telemetry.detach(paymentId: paymentId)
            throw error
        }
        do {
            try await registry.register(session)
            // An initialize with another connection may have swapped the registry after this
            // start read it and before the background close retired it. Then the session belongs
            // to the replaced connection and is closed as its sessions are.
            guard registry === sessionRegistry else {
                await registry.remove(session)
                throw SessionRegistry.replacedConnectionError(paymentId: paymentId)
            }
        } catch {
            // Lost a race for this paymentId, or initialize(with:) switched to another connection
            // meanwhile — wipe the just-created session and surface the error.
            await session.close(reportsLeave: false)
            throw error
        }
        telemetry.sessionStarted(paymentId: paymentId)
        // A charge must not overtake the init-session: the gateway may then reject it or leave the
        // payment "not initialized". The session is registered before the wait, so a second start
        // for the payment sees it; getPaymentSession can therefore hand it out before the wait
        // ends, a gap we accept.
        guard let initSession = await session.startInitSession(languages: deviceLanguages()) else {
            return session
        }
        await withTaskCancellationHandler {
            await initSession.value
        } onCancel: {
            initSession.cancel()
        }
        // A caller that gave up holds no reference to the session, which would otherwise block
        // the next start for the payment.
        if Task.isCancelled {
            await session.close()
            throw CancellationError()
        }
        return session
    }

    /// Looks up an in-progress ``PaymentSession`` by `payment_id`. Returns `nil` if none is
    /// registered (never started, or already closed).
    public func getPaymentSession(_ paymentId: String) async -> PaymentSession? {
        await sessionRegistry.get(paymentId)
    }

    /// Closes and unregisters every live ``PaymentSession``, wiping in-memory secrets and tokens.
    /// Intended for global teardown (e.g. the user signs out of the host app).
    ///
    /// Also waits for the sessions an ``initialize(with:)`` with another connection is still
    /// closing in the background.
    public func closeAllPaymentSessions() async {
        configLock.lock()
        let closingReplaced = closingReplacedSessions
        configLock.unlock()
        await closingReplaced?.value
        for session in await sessionRegistry.all() {
            await session.close()
        }
    }

    // MARK: - Card encryption

    /// Logged when the public-key response gives no usable clock. Word for word the Android
    /// `CardEncryption.MISSING_DATE_WARNING`.
    static let missingDateWarning =
        "GET /cards/public-key came back without a usable Date header, using the device clock for the JWE iat"

    /// Encrypts card data into a JWE for server-side tokenization.
    ///
    /// The mobile SDK never calls `POST /cards/tokens` itself (that endpoint requires merchant
    /// credentials). Instead, the host app forwards the returned JWE to its backend, which submits
    /// it on the device's behalf. Card data is never persisted.
    ///
    /// Every call fetches the public key from `GET /cards/public-key` afresh, and the payload's
    /// `iat` / `exp` follow the gateway's clock from that response's `Date` header rather than the
    /// device's, so a device with a wrong clock still produces a JWE the gateway accepts. When the
    /// header is missing or unreadable the device clock is used instead, with a warning in the
    /// debug log while `GopayConfig.debugLoggingEnabled` is on.
    ///
    /// A task cancelled while the key is on its way gets `CancellationError`, which is not reported
    /// through `errorCallback`, and no JWE is built.
    ///
    /// - Returns: A JWE compact serialization (RFC 7516) ready to send to the merchant backend.
    /// - Throws: ``GopaySDKError`` with ``GopaySDKError/Code/sdkNotInitialized`` before
    ///   ``initialize(with:)``, ``GopaySDKError/Code/validationInvalidInput`` when `cardData`
    ///   fails validation, the public key fetch's own code when that fails, or
    ///   ``GopaySDKError/Code/unexpected`` when the encryption itself fails, with the step that
    ///   failed in the message and the system's error as `underlying`.
    public func encryptCardData(_ cardData: GopayCardData) async throws -> String {
        try await reported(paymentId: nil) { try await encrypt(cardData) }
    }

    /// ``encryptCardData(_:)`` without the reporting, the step ``submitCardForm(formId:)`` ends
    /// with.
    private func encrypt(_ cardData: GopayCardData) async throws -> String {
        // One read: the key and the client ID must come from the same configuration.
        guard let (config, gateway) = configured else { throw notInitializedError() }
        try validateCardData(cardData)
        // One `GET /cards/public-key` with the shareable key: the merchant's encryption key and
        // the gateway's clock from the same response. Never cached; fetched only to encrypt.
        let served = try await gateway.publicAPI.getPublicKey()
        // URLSession's completion API does not notice the task being cancelled, so the fetch
        // finishes anyway. Stopping here keeps a cancelled submitCardForm from wiping the form.
        try Task.checkCancellation()
        // Blank is missing, as in PublicAPI: the config may be a newer one of the same connection,
        // whose keys are then the same as the gateway's or missing in both.
        guard let clientId = GopayConfig.present(config.clientId) else {
            throw GopaySDKError(.authShareableKeyMissing, message: "clientId must be set on GopayConfig to encrypt card data")
        }
        let issuedAt: Date
        if let serverTime = served.serverTime {
            issuedAt = serverTime
        } else {
            issuedAt = Date()
            logWarning(Self.missingDateWarning)
        }
        return try JweUtils.createJWE(cardData: cardData, clientId: clientId, jwk: served.jwk, issuedAt: issuedAt).get()
    }

    /// Encrypts the card data currently held by a ``PaymentCardForm`` into a JWE for server-side
    /// tokenization. The sensitive PAN/CVV never leave the SDK — only the JWE is returned.
    ///
    /// On success the form returns to its pristine state: the SDK's copy of the card is dropped
    /// **and the visible fields are emptied**, so the user sees an empty card form and your own UI
    /// should move on rather than wait for further input. A failed encryption leaves everything as
    /// the user typed it, since nothing has been authorized yet.
    ///
    /// A second call for the same form therefore fails with
    /// ``GopaySDKError/Code/validationCardFormEmpty`` until a new card is typed: an emptied form,
    /// whether it has re-synced its empty fields or not, is a form without a card, as on Android.
    /// A card that is typed but invalid is ``GopaySDKError/Code/validationInvalidInput``.
    ///
    /// Like ``encryptCardData(_:)``, every call fetches the public key afresh and dates the
    /// payload by the gateway's clock. A task cancelled while the key is on its way gets
    /// `CancellationError`, not reported through `errorCallback`, and the card stays in the form.
    ///
    /// Forward the returned JWE promptly and use it for a single charge: the gateway accepts each
    /// JWE only once and its payload expires 10 minutes after creation, so a retry needs the user
    /// to confirm the card again.
    ///
    /// One submit runs per form at a time. While it runs the form's fields are read-only, so the
    /// JWE is made from the card the user sees, and a second call for the same form, this one or
    /// ``submitCardFormWithMetadata(formId:)``, does not encrypt again: it waits and returns the
    /// first call's JWE, or throws its error. Each call reports its own error to `errorCallback`.
    /// A ``clearCardFormData(formId:)`` meanwhile empties the form at once, and the submit still
    /// finishes with the card it started with. The Android SDK does the same.
    ///
    /// - Parameter formId: The form to read. When `nil`, uses the form on screen that synced last,
    ///   as the Android SDK does.
    /// - Throws: ``GopaySDKError`` with ``GopaySDKError/Code/sdkNotInitialized`` before
    ///   ``initialize(with:)``, ``GopaySDKError/Code/validationCardFormEmpty`` when no card is
    ///   held, ``GopaySDKError/Code/validationInvalidInput`` when the held one is invalid, and
    ///   otherwise what ``encryptCardData(_:)`` throws.
    public func submitCardForm(formId: String? = nil) async throws -> String {
        try await reported(paymentId: nil) {
            guard config != nil else { throw notInitializedError() }
            return try await submitStoredCardPlain(formId: formId, encrypt: { [self] in try await encrypt($0) })
        }
    }

    /// The body behind ``submitCardForm(formId:)``, unreported and without the configuration
    /// check: the shared submit without a lookup. `encrypt` is a stand-in in tests.
    func submitStoredCardPlain(
        formId: String?,
        encrypt: @escaping @Sendable (GopayCardData) async throws -> String
    ) async throws -> String {
        try await submitStoredCard(formId: formId, flow: Telemetry.cardFormFlow, lookUp: nil, encrypt: encrypt).jwe
    }

    /// ``submitCardForm(formId:)`` that also returns what the gateway knows about the card: its
    /// scheme, whether it is a corporate card and, where the gateway says so, its brand, debit or
    /// credit, the issuer and the issuer's country. The same call on Android,
    /// `submitCardFormWithMetadata(formId)`, and the browser SDK's `payload-with-metadata` flow.
    ///
    /// The form is validated, encrypted and emptied exactly as ``submitCardForm(formId:)`` does
    /// it, and the errors are the same. Beside the encryption the SDK sends the first eight digits
    /// of the card number to `POST /cards/bin-lookup`, with the shareable key. The lookup never
    /// fails the call and never reaches `errorCallback`: when the gateway knows nothing about the
    /// card, the lookup fails or it takes longer than 3 seconds,
    /// ``EncryptedCardPayloadWithMetadata/cardMetadata`` is `nil` and the JWE is returned all the
    /// same, with a warning in the debug log while `GopayConfig.debugLoggingEnabled` is on. The
    /// result is returned once both the encryption and the lookup have ended; a failed encryption
    /// cancels the lookup.
    ///
    /// A call cancelled before it returns ends the lookup too, with `CancellationError`, not
    /// reported through `errorCallback`, and the card stays in the form, also when the JWE was
    /// already made.
    ///
    /// The metadata is for showing the card or picking a flow. Do not let a payment depend on it.
    ///
    /// The call can take up to 3 seconds longer than ``submitCardForm(formId:)``. Keep the form
    /// and the pay button disabled until it returns.
    ///
    /// One submit runs per form, as for ``submitCardForm(formId:)``: a call while another submit
    /// of the form runs gets that submit's JWE. When that one is a ``submitCardForm(formId:)``,
    /// this call looks the card up itself, by the first eight digits of the card the JWE was made
    /// from, with the same rules.
    ///
    /// - Parameter formId: The form to read. When `nil`, uses the form on screen that synced last.
    /// - Returns: The JWE, good for a single charge, and the card's metadata or `nil`.
    /// - Throws: What ``submitCardForm(formId:)`` throws, for the same reasons.
    public func submitCardFormWithMetadata(formId: String? = nil) async throws -> EncryptedCardPayloadWithMetadata {
        try await reported(paymentId: nil) {
            guard config != nil else { throw notInitializedError() }
            return try await submitStoredCardWithMetadata(
                formId: formId,
                encrypt: { [self] in try await encrypt($0) },
                lookUp: { [self] in try await lookUpCardMetadata(cardNumber: $0) }
            )
        }
    }

    /// The body behind ``submitCardFormWithMetadata(formId:)``, unreported: the submit of
    /// ``submitCardForm(formId:)`` with the card's metadata looked up beside the encryption. Both
    /// start together, so the lookup costs no time the key fetch does not take anyway, and the
    /// result is returned once both have ended.
    ///
    /// The lookup decides nothing: whatever it does short of the caller's cancellation, a
    /// cancellation of its own included, it counts as no metadata and the JWE is returned. An encryption that fails cancels the lookup, waits
    /// for it to end and throws what ``submitCardForm(formId:)`` would throw, with the card left
    /// in the form. The form is validated, reported and emptied exactly as there. Mirrors the
    /// Android `submitCardFormWithMetadata(formId, encrypt, lookUp)`.
    ///
    /// - Parameters:
    ///   - encrypt: ``encryptCardData(_:)`` without the reporting; a stand-in in tests.
    ///   - lookUp: `CardMetadataLookup.lookUp(cardNumber:)`, which keeps its own time limit and
    ///     throws nothing but a cancellation; given the card number, it sends only the first
    ///     eight digits. A stand-in in tests.
    func submitStoredCardWithMetadata(
        formId: String?,
        encrypt: @escaping @Sendable (GopayCardData) async throws -> String,
        lookUp: @escaping @Sendable (_ cardNumber: String) async throws -> CardMetadata?
    ) async throws -> EncryptedCardPayloadWithMetadata {
        let outcome = try await submitStoredCard(
            formId: formId, flow: Telemetry.cardFormWithMetadataFlow, lookUp: lookUp, encrypt: encrypt
        )
        return EncryptedCardPayloadWithMetadata(encryptedPayload: outcome.jwe, cardMetadata: outcome.metadata)
    }

    /// What `lookUp` found, or `nil` for anything it throws while this task is not cancelled: a
    /// metadata failure is never the submit's, and neither is a `CancellationError` that came
    /// from anyone but the caller. Only the caller's own cancellation passes through.
    private static func metadataOrNone(
        of cardNumber: String,
        lookUp: @Sendable (String) async throws -> CardMetadata?
    ) async throws -> CardMetadata? {
        do {
            return try await lookUp(cardNumber)
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    /// The lookup of the configured gateway, warning into the debug log. Without a configuration
    /// there is no gateway to ask and nothing to say: the submit has already thrown `CONFIG_001`
    /// by then, so this is reached only when the SDK loses its configuration in between, which
    /// nothing in it does.
    private func lookUpCardMetadata(cardNumber: String) async throws -> CardMetadata? {
        guard let gateway = configured?.gateway else { return nil }
        let lookup = CardMetadataLookup(
            publicAPI: gateway.publicAPI,
            warn: { [weak self] message in self?.logWarning(message) }
        )
        return try await lookup.lookUp(cardNumber: cardNumber)
    }

    /// What a submit makes, whichever public call asked for it.
    struct SubmitOutcome: Sendable {
        let jwe: String
        /// The card's metadata, `nil` also when nobody looked it up.
        let metadata: CardMetadata?
    }

    /// A submit running for a form: from the moment it took a valid card until it ends. Other
    /// submits for the form wait for it and take its outcome instead of encrypting again, and the
    /// form's fields are read-only meanwhile. Its state is guarded by ``cardFormDataLock``.
    private final class RunningSubmit {
        /// How a running submit ended, for the calls that waited for it.
        enum End {
            case finished(Result<SubmitOutcome, Error>)
            /// Cancelled by its caller: nothing happened to the card, a waiting call starts over.
            case cancelled
        }
        /// The first eight digits of the card, for a call that joins a submit without a lookup and
        /// looks the card up itself. Nothing more of the card is kept here.
        let bin: String
        /// Whether this submit looks the card up itself.
        let looksUp: Bool
        var end: End?
        var waiters: [UUID: CheckedContinuation<End?, Never>] = [:]

        init(bin: String, looksUp: Bool) {
            self.bin = bin
            self.looksUp = looksUp
        }
    }

    /// The submits running now, by form ID. Under ``cardFormDataLock``.
    private var runningSubmits: [String: RunningSubmit] = [:]

    /// Whether a submit for `formId` is running: the form's fields refuse edits until it ends.
    internal func isSubmitting(formId: String) -> Bool {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        return runningSubmits[formId] != nil
    }

    /// How many calls wait for the submit running for `formId`. For the tests.
    internal func submitWaiters(formId: String) -> Int {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        return runningSubmits[formId]?.waiters.count ?? 0
    }

    /// How a submit starts: by waiting for one that runs for the form, or by taking the card.
    private enum SubmitStart {
        case join(RunningSubmit)
        case lead(formId: String?, card: GopayCardFormData?, running: RunningSubmit?)
    }

    /// Reads the form and, when its card is valid, notes this submit as running for it, in one
    /// step under ``cardFormDataLock``: of two calls at once, one runs and the other waits.
    private func beginSubmit(formId: String?, looksUp: Bool) -> SubmitStart {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        let resolvedId = formId ?? latestFormId()
        if let id = resolvedId, let running = runningSubmits[id] { return .join(running) }
        let card = resolvedId.flatMap { internalCardFormData[$0] }
        guard let id = resolvedId, let card, !card.isEmpty, card.isValid else {
            return .lead(formId: resolvedId, card: card, running: nil)
        }
        let running = RunningSubmit(bin: String(card.cardNumber.prefix(8)), looksUp: looksUp)
        runningSubmits[id] = running
        return .lead(formId: id, card: card, running: running)
    }

    /// Ends `running` for `formId` and hands `end` to every call waiting for it.
    private func finish(_ running: RunningSubmit, formId: String, _ end: RunningSubmit.End) {
        cardFormDataLock.lock()
        if runningSubmits[formId] === running { runningSubmits[formId] = nil }
        running.end = end
        let waiters = Array(running.waiters.values)
        running.waiters = [:]
        cardFormDataLock.unlock()
        waiters.forEach { $0.resume(returning: end) }
    }

    /// Waits for `running` to end. A caller cancelled meanwhile stops waiting with
    /// `CancellationError`; the running submit goes on.
    private func waitForEnd(of running: RunningSubmit) async throws -> RunningSubmit.End {
        let key = UUID()
        let end: RunningSubmit.End? = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<RunningSubmit.End?, Never>) in
                cardFormDataLock.lock()
                if let end = running.end {
                    cardFormDataLock.unlock()
                    continuation.resume(returning: end)
                } else if Task.isCancelled {
                    cardFormDataLock.unlock()
                    continuation.resume(returning: nil)
                } else {
                    running.waiters[key] = continuation
                    cardFormDataLock.unlock()
                }
            }
        } onCancel: {
            cardFormDataLock.lock()
            let continuation = running.waiters.removeValue(forKey: key)
            cardFormDataLock.unlock()
            continuation?.resume(returning: nil)
        }
        guard let end else { throw CancellationError() }
        return end
    }

    /// The submit both public calls share: reads the SDK's copy of the form, tells the form a
    /// submit ran, validates, encrypts, with the card looked up beside it when `lookUp` is given,
    /// and empties the form once the JWE exists.
    ///
    /// One submit runs per form. A call while another runs for the same form (GPMOB-177) reads
    /// nothing, tells the form nothing and reports nothing to the telemetry: it waits and takes
    /// that submit's outcome, the same JWE or the same error. With `lookUp` it adds the metadata
    /// itself when the running submit has none, by the first eight digits of the card the JWE was
    /// made from. When the running submit's caller cancels it, the card stays in the form and the
    /// waiting call starts over. The Android SDK does the same.
    ///
    /// - Parameters:
    ///   - flow: What the operational data calls this submit.
    ///   - lookUp: The metadata lookup, `nil` for a submit without one.
    ///   - encrypt: ``encryptCardData(_:)`` without the reporting; a stand-in in tests.
    private func submitStoredCard(
        formId: String?,
        flow: String,
        lookUp: (@Sendable (_ cardNumber: String) async throws -> CardMetadata?)?,
        encrypt: (GopayCardData) async throws -> String
    ) async throws -> SubmitOutcome {
        while true {
            switch beginSubmit(formId: formId, looksUp: lookUp != nil) {
            case .join(let running):
                if let outcome = try await join(running, lookUp: lookUp) { return outcome }
                // The running submit was cancelled by its caller: the card is still there.
            case .lead(let resolvedId, let stored, let running):
                return try await lead(
                    formId: resolvedId, stored: stored, running: running, flow: flow, lookUp: lookUp, encrypt: encrypt
                )
            }
        }
    }

    /// A call that waits for the submit running for its form. `nil` when that submit was
    /// cancelled by its caller, for this call to start over.
    private func join(
        _ running: RunningSubmit,
        lookUp: (@Sendable (_ cardNumber: String) async throws -> CardMetadata?)?
    ) async throws -> SubmitOutcome? {
        guard let lookUp, !running.looksUp else {
            switch try await waitForEnd(of: running) {
            case .cancelled: return nil
            case .finished(let result): return try result.get()
            }
        }
        // Looked up while the JWE is being made, as the running submit would have; cancelled,
        // and waited for, when this call ends without it.
        async let metadata = Self.metadataOrNone(of: running.bin, lookUp: lookUp)
        switch try await waitForEnd(of: running) {
        case .cancelled:
            return nil
        case .finished(let result):
            let outcome = try result.get()
            return SubmitOutcome(jwe: outcome.jwe, metadata: try await metadata)
        }
    }

    /// The call that runs the submit: everything ``submitStoredCard(formId:flow:lookUp:encrypt:)``
    /// did before one submit per form, and then hands its end to the calls that waited for it.
    private func lead(
        formId resolvedId: String?,
        stored: GopayCardFormData?,
        running: RunningSubmit?,
        flow: String,
        lookUp: (@Sendable (_ cardNumber: String) async throws -> CardMetadata?)?,
        encrypt: (GopayCardData) async throws -> String
    ) async throws -> SubmitOutcome {
        // The form on screen under that ID now, looked up once: a second form registering under
        // the same ID while the key is on its way must not get this submit's telemetry.
        let owner = resolvedId.flatMap { self.owner(of: $0) }
        // The submit is what the `.onSubmit` validation mode waits for, so the form is told
        // first, before the card is judged: an empty or invalid card then shows its errors, as
        // the Android form shows them on `submitCardForm`.
        if let id = resolvedId {
            notifyCardFormSubmitAttempted(formId: id)
            // The pay button as the user pressed it, with the validity the form had then: before
            // the card is judged, so an empty or invalid card is reported too.
            telemetry.cardFormSubmitRequested(owner: owner)
        }
        // A form whose fields are all empty holds no card, the same answer as no form at all:
        // hosts key their "enter the card again" path on this code, and the Android SDK
        // answers an empty form with it too.
        guard let id = resolvedId, let data = stored, !data.isEmpty else {
            throw GopaySDKError(.validationCardFormEmpty, message: GopaySDKErrors.noCardFormData)
        }
        guard data.isValid, let running else {
            throw GopaySDKError(.validationInvalidInput, message: GopaySDKErrors.invalidCardFormData)
        }
        let cardData = GopayCardData(
            cardPan: data.cardNumber,
            expMonth: data.expirationMonth,
            expYear: data.expirationYear,
            cvv: data.cvv
        )
        let outcome: SubmitOutcome
        do {
            if let lookUp {
                // A child of this task: cancelled with it, and cancelled and waited for when the
                // encryption below throws, before that error leaves.
                async let metadata = Self.metadataOrNone(of: cardData.cardPan, lookUp: lookUp)
                let jwe = try await encrypt(cardData)
                outcome = SubmitOutcome(jwe: jwe, metadata: try await metadata)
            } else {
                outcome = SubmitOutcome(jwe: try await encrypt(cardData), metadata: nil)
            }
        } catch {
            // A cancelled task is the host changing its mind, not the encryption failing.
            if error is CancellationError {
                finish(running, formId: id, .cancelled)
            } else {
                telemetry.cardFormEncryptFailed(owner: owner)
                finish(running, formId: id, .finished(.failure(error)))
            }
            throw error
        }
        // The submit as the user made it: when, never what.
        telemetry.cardFormSubmitted(owner: owner, flow: flow)
        // Only clear after encryption succeeded — on failure (e.g. key fetch offline) the user
        // shouldn't have to retype the card; authorization hasn't happened yet. Clearing also
        // empties the fields the form still shows, so the card does not outlive the JWE made
        // from it (PCI DSS 4.0.1, req. 3.3.1). Mirrors the Android SDK, which resets the form on
        // a successful encryption and deliberately not on a failed one. The fields stay
        // read-only until the submit ends, which is once they are empty on the main thread, so
        // nothing typed meanwhile is lost and no key pressed as they unlock brings the card back.
        await clearCardFormDataAndWait(formId: id)
        finish(running, formId: id, .finished(.success(outcome)))
        return outcome
    }

    /// The most recently synced form that is still on screen, under ``cardFormDataLock``. A card
    /// held under an ID nothing is registered under any more is never picked by a submit without
    /// an ID.
    private func latestFormId() -> String? {
        syncOrder.last { registeredOwner($0) != nil }
    }

    /// The owner token of the form registered under `formId` while that form is on screen: the
    /// one whose card the SDK holds and whose validity the host's binding shows. A form another
    /// one under the same ID has replaced is not it. Also what the tests read to sync a card as
    /// the registered form does.
    internal func owner(of formId: String) -> AnyObject? {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        return registeredOwner(formId)
    }

    /// ``owner(of:)`` for the code that already holds ``cardFormDataLock``.
    private func registeredOwner(_ formId: String) -> AnyObject? {
        registeredHandlers(formId)?.owner
    }

    /// The handlers of the form registered under `formId`: the last one that registered and is
    /// still alive. Under ``cardFormDataLock``.
    private func registeredHandlers(_ formId: String) -> CardFormHandlers? {
        cardFormHandlers[formId]?.last { $0.owner != nil }
    }

    /// Registers the wipe a live ``PaymentCardForm`` performs on its own fields, and what it does
    /// when a submit is attempted, on behalf of `owner`, the object the form keeps for its whole
    /// life. A later registration under the same form ID covers an earlier one, which is
    /// registered again when the later one leaves.
    internal func registerCardFormReset(
        _ reset: @escaping () -> Void,
        submitAttempted: @escaping () -> Void = {
            // A caller that registers no form has no flag to raise.
        },
        resync: @escaping () -> Void = {
            // A caller that registers no form has nothing to hand back.
        },
        formId: String,
        owner: AnyObject
    ) {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        var stack = (cardFormHandlers[formId] ?? []).filter { $0.owner != nil && $0.owner !== owner }
        stack.append(CardFormHandlers(owner: owner, reset: reset, submitAttempted: submitAttempted, resync: resync))
        cardFormHandlers[formId] = stack
        warnedUnregisteredSyncs.remove(formId)
    }

    /// Runs the submit-attempted handler of a form, on the main thread, where it writes SwiftUI
    /// state. The handler is looked up there, not before the hop: a form that leaves the screen
    /// in between is not told, so its `attempted` binding is not switched on behind its back.
    /// Nothing happens for a form that is not on screen.
    internal func notifyCardFormSubmitAttempted(formId: String) {
        runOnMain { [self] in
            cardFormDataLock.lock()
            let attempted = registeredHandlers(formId)?.submitAttempted
            cardFormDataLock.unlock()
            attempted?()
        }
    }

    /// Drops the handlers and the card of a form that is leaving the screen, or moving to another
    /// ID, when the form is still the one registered under its ID. A form that another one under
    /// the same ID has already replaced takes nothing with it: the second form's handlers and
    /// card stay. The SDK runs no wipe here: a form leaving the screen has already emptied its own
    /// fields, and one that moves to another ID keeps them.
    ///
    /// When the registered form leaves and an older form under the same ID is still on screen,
    /// the older one is registered again: it hands the SDK the card it shows and the host its
    /// validity. The Android SDK does the same.
    internal func unregisterCardFormReset(formId: String, owner: AnyObject) {
        cardFormDataLock.lock()
        let stack = cardFormHandlers[formId] ?? []
        guard let handlers = stack.last(where: { $0.owner != nil }), handlers.owner === owner else {
            // A covered form leaving only leaves the order.
            let rest = stack.filter { $0.owner != nil && $0.owner !== owner }
            cardFormHandlers[formId] = rest.isEmpty ? nil : rest
            cardFormDataLock.unlock()
            return
        }
        let rest = stack.filter { $0.owner != nil && $0.owner !== owner }
        cardFormHandlers[formId] = rest.isEmpty ? nil : rest
        internalCardFormData.removeValue(forKey: formId)
        syncOrder.removeAll { $0 == formId }
        // The form under it may sync again, and it is worth hearing again if it is replaced.
        warnedUnregisteredSyncs.remove(formId)
        let restored = rest.last
        cardFormDataLock.unlock()
        if let restored {
            runOnMain { restored.resync() }
        }
    }

    /// Runs `work` on the main thread, synchronously when already there.
    ///
    /// The wipes write SwiftUI state. ``clearCardFormData(formId:)`` is public and documented as
    /// callable from anywhere, and ``submitCardForm(formId:)`` resumes on whatever executor the
    /// encryption left it on.
    private func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    /// Removes card data held for a ``PaymentCardForm`` from memory.
    ///
    /// ``submitCardForm(formId:)`` calls this automatically after returning a JWE. A
    /// ``PaymentCardForm`` that leaves the screen drops its card without it, through its own
    /// unregistration, so this call is the host's: make it when the user abandons checkout while
    /// the form stays on screen, so the PAN/CVV don't linger in memory longer than needed
    /// (PCI DSS 4.0.1, req. 3.3.1).
    ///
    /// This empties the fields of every affected form that is currently on screen, not just the
    /// SDK's copy of them — otherwise clearing on the host's behalf would leave the card the user
    /// can still see, and the form's next appearance would sync it straight back in.
    ///
    /// Needs no configuration: called before ``initialize(with:)`` it empties the forms on screen
    /// all the same, as on Android since 3.2.
    ///
    /// - Parameter formId: The form to clear. When `nil`, clears every stored form.
    public func clearCardFormData(formId: String? = nil) {
        let wipes = takeCardFormData(formId: formId)
        // Run outside the lock: a wipe re-enters through the form's own bookkeeping.
        runOnMain { [self] in wipe(wipes, formId: formId) }
    }

    /// A form's wipe, with the form it belongs to, so a form is wiped once however many times it
    /// is listed.
    private struct FormWipe {
        let form: ObjectIdentifier?
        let run: () -> Void
    }

    /// Runs the wipes on the main thread and then drops the SDK's copy once more. Between taking
    /// the card and this block, the newer of two forms under the ID may have left and the older
    /// one, registered again, handed its card back, or a new form may have registered under the
    /// ID; so the forms registered now are wiped as well as those taken before, each once, and
    /// whatever is dropped is also emptied on screen.
    private func wipe(_ taken: [FormWipe], formId: String?) {
        var wiped = Set<ObjectIdentifier>()
        for wipe in taken {
            if let form = wipe.form { wiped.insert(form) }
            wipe.run()
        }
        for wipe in currentWipes(formId: formId) where wipe.form.map({ !wiped.contains($0) }) ?? true {
            if let form = wipe.form { wiped.insert(form) }
            wipe.run()
        }
        dropCardFormData(formId: formId)
    }

    /// The wipes of the forms registered under `formId` now, of every form when `nil`.
    private func currentWipes(formId: String?) -> [FormWipe] {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        let handlers = formId.map { cardFormHandlers[$0] ?? [] } ?? cardFormHandlers.values.flatMap { $0 }
        return handlers.map { FormWipe(form: $0.owner.map(ObjectIdentifier.init), run: $0.reset) }
    }

    /// Empties the form on the main thread, as ``clearCardFormData(formId:)`` does, and returns
    /// once its fields are empty. A submit ends only then, so a key pressed as the fields unlock
    /// edits an empty form instead of handing the card the JWE was made from back to the SDK.
    private func clearCardFormDataAndWait(formId: String) async {
        let wipes = takeCardFormData(formId: formId)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            runOnMain { [self] in
                wipe(wipes, formId: formId)
                done.resume()
            }
        }
    }

    /// Drops the SDK's copy of the card under `formId`, of every form when `nil`, and returns the
    /// wipes of the forms that show it.
    private func takeCardFormData(formId: String?) -> [FormWipe] {
        dropCardFormData(formId: formId)
        // Every form under the ID, the covered ones too: their fields still show a card, which
        // they would hand back once registered again.
        return currentWipes(formId: formId)
    }

    /// Drops the SDK's copy of the card under `formId`, of every form when `nil`.
    private func dropCardFormData(formId: String?) {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        if let id = formId {
            internalCardFormData.removeValue(forKey: id)
            syncOrder.removeAll { $0 == id }
        } else {
            internalCardFormData.removeAll()
            syncOrder.removeAll()
        }
    }

    /// `CONFIG_001`: thrown by every entry point that needs the gateway while ``config`` is `nil`.
    /// `shared` is built with API objects over the sandbox so the internals never see a `nil`,
    /// which is why the config itself, not those objects, is the test.
    private func notInitializedError() -> GopaySDKError {
        GopaySDKError(
            .sdkNotInitialized,
            message: "GopaySDK has not been initialized. Call initialize(with:) first."
        )
    }

    private func validateCardData(_ cardData: GopayCardData) throws {
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw GopaySDKError(.validationInvalidInput, message: message) }
        }
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        try require(!cardData.cardPan.isEmpty, "Card PAN cannot be empty")
        try require((13...19).contains(cardData.cardPan.count), "Card PAN must be 13-19 digits")
        // `0` to `9` only, as in the form: a digit of another script is a number to Swift but
        // not to the gateway. The patterns below are ASCII already.
        try require(cardData.cardPan.allSatisfy(CardTextFormatter.isCardDigit), "Card PAN must contain only digits")
        try require(matches(cardData.expMonth, "^(0[1-9]|1[0-2])$"), "Expiration month must be 01-12")
        try require(matches(cardData.expYear, "^[0-9]{2,4}$"), "Expiration year must be 2-4 digits")
        try require(matches(cardData.cvv, "^[0-9]{3,4}$"), "CVV must be 3-4 digits")
    }

    // MARK: - Apple Pay availability

    /// Default card networks a caller can use to build an Apple Pay request before a payment-scoped
    /// config is available. The authoritative list for a given payment always comes from the BE
    /// (`/apple-pay/app-info`); this constant only exists as a convenient default before a
    /// payment has been created.
    public static let defaultApplePayNetworks: [PKPaymentNetwork] = {
        var networks: [PKPaymentNetwork] = [.visa, .masterCard, .amex]
        if #available(iOS 12.0, *) {
            networks.append(contentsOf: [.maestro, .electron, .vPay])
        }
        return networks
    }()

    /// Indicates whether this device can present an Apple Pay sheet. Checks device capability only:
    /// the cards saved in the Wallet are not checked, so the answer is `true` on a device that can
    /// pay with Apple Pay and has no card yet, and the sheet then guides the user to add one.
    /// Safe to call synchronously (e.g. from a SwiftUI view body), which the `async`
    /// ``isWalletAvailable()`` is not; that is why this platform name stays without deprecation.
    public static func canUseApplePay() -> Bool {
        probeApplePay(caller: "canUseApplePay", onlyWhenChanged: true)
    }

    /// Whether the platform wallet can be used on this device, under the name both SDKs share: on
    /// iOS the same answer as ``canUseApplePay()``, which it returns, and on Android
    /// `isWalletAvailable()`, whose answer has to be asked of Play services, which is why the
    /// shared name is `async` on both. It never throws on either platform: where the SDK cannot
    /// tell, as on Android before `initialize` or without a Context, the answer is `false`; here
    /// it needs neither. The cards saved in the wallet are not checked, and neither
    /// are a payment's own card networks; ``PaymentSession/chargeWithWallet(browserData:challengePreference:)`` throws
    /// ``GopaySDKError/Code/paymentMethodUnavailable`` when the payment allows none the sheet can
    /// offer.
    public static func isWalletAvailable() async -> Bool {
        probeApplePay(caller: "isWalletAvailable", onlyWhenChanged: false)
    }

    /// The device check behind both availability calls, reported as its answer.
    ///
    /// ``isWalletAvailable()`` reports every answer, as the browser SDK and Android do, so the
    /// data gives a rate. ``canUseApplePay()`` reports only a changed one: it is documented as safe
    /// to call from a SwiftUI view body, and every render would otherwise spend the step budget.
    /// Android has no such synchronous probe and reports every call.
    private static func probeApplePay(caller: String, onlyWhenChanged: Bool) -> Bool {
        let startedAt = Telemetry.now()
        let available = PKPaymentAuthorizationController.canMakePayments()
        shared.telemetry.walletAvailability(
            caller: caller, available: available, startedAt: startedAt, onlyWhenChanged: onlyWhenChanged
        )
        return available
    }

    // MARK: - Internals

    /// Takes the card a ``PaymentCardForm`` holds now (called automatically by the form), when
    /// `owner` is the form registered under `formId`. A form that another one under the same ID
    /// has replaced is dropped: its card would otherwise overwrite the registered form's, and stay
    /// in the SDK after it leaves, where the registered form's unregistration could not reach it.
    internal func updateCardFormData(_ data: GopayCardFormData, formId: String, owner: AnyObject) {
        cardFormDataLock.lock()
        defer { cardFormDataLock.unlock() }
        guard registeredOwner(formId) === owner else {
            // Once per ID: the replaced form syncs on every keystroke, and the integrator needs
            // to hear it once, because the form otherwise goes quiet without a visible error.
            if warnedUnregisteredSyncs.insert(formId).inserted {
                logWarning(
                    "Card form '\(formId)' is no longer the form registered under this ID, so its"
                        + " input is dropped: keep one live form per formId (see README, \"What changed in 2.5\")."
                )
            }
            return
        }
        internalCardFormData[formId] = data
        syncOrder.removeAll { $0 == formId }
        syncOrder.append(formId)
    }

    /// Runs one public call and reports what it throws, once, before rethrowing it. The public
    /// entry points of this class are one `reported` block each around an unreported
    /// implementation, as the ``PaymentSession`` calls are, so an error crosses exactly one block
    /// on its way out.
    ///
    /// - Parameter paymentId: The payment the call is about, for the telemetry; `nil` when there
    ///   is none.
    private func reported<T>(paymentId: String?, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch {
            // As in PaymentSession: a request in flight does not notice the task being cancelled,
            // so a task cancelled meanwhile ends with the cancellation and reports nothing.
            try Task.checkCancellation()
            report(error, paymentId: paymentId)
            throw error
        }
    }

    /// The `errorCallback` rule, in one place for the SDK and every session it made.
    ///
    /// Every ``GopaySDKError`` a public call throws reaches ``GopayConfig/errorCallback``
    /// once, except ``GopaySDKError/Code/paymentTimeout`` and ``GopaySDKError/Code/paymentCancelled``,
    /// which are outcomes of a payment window rather than failures. Nothing else reaches it: not
    /// `CancellationError`, which is the host's own decision, and no error of another type. The
    /// Android SDK applies the same rule. The debug log, when on, gets the same errors, as their
    /// code and message; the charge a `PAYMENT_006` carries is not printed. So does the telemetry,
    /// with `paymentId` as the session the error belongs to, `nil` for one outside a session.
    func report(_ error: Error, paymentId: String? = nil) {
        guard let sdkError = error as? GopaySDKError else { return }
        switch sdkError.code {
        case .paymentTimeout, .paymentCancelled:
            return
        default:
            break
        }
        // Read once: a re-initialization halfway through must not split the callback from its
        // own logging flag.
        guard let config = config else { return }
        telemetry.error(sdkError, paymentId: paymentId)
        config.errorCallback?(sdkError)
        if config.debugLoggingEnabled {
            print("[GopaySDK] Error: \(sdkError.errorDescription ?? sdkError.message)")
        }
    }

    /// Logs something the integrator should know about that is not an error, such as a response
    /// field the decoder had to substitute, a hand-off no app answered or a failure the SDK
    /// degraded to a cancellation. Printed with the same gate as ``report(_:paymentId:)``: only while
    /// `GopayConfig.debugLoggingEnabled` is on, and never through `errorCallback`.
    func logWarning(_ message: String) {
        if config?.debugLoggingEnabled == true {
            warnSink(message)
        }
    }

    /// Where ``logWarning(_:)`` writes. Replaced in tests to collect the warnings instead of
    /// printing them, like the Android `SdkLog.warnSink`.
    var warnSink: (String) -> Void = { message in
        print("[GopaySDK] Warning: \(message)")
    }
}
