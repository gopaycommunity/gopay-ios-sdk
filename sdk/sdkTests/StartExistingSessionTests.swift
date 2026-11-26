//
//  StartExistingSessionTests.swift
//  sdkTests
//
//  A second `startPaymentSession` for a payment with a live session (GPMOB-177, R2): refused with
//  AUTH_012 before the token request, whatever secret it carries and with or without a network.
//  The Android SDK runs the same cases.
//

import Testing
import Foundation
@testable import sdk

/// Holds every token request until `count` of them have arrived, so two starts both get past the
/// check before the token and the registration has to decide between them.
private final class TokenBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private let count: Int
    private var arrived = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(count: Int) { self.count = count }

    func arriveAndWait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            arrived += 1
            waiting.append(continuation)
            let release = arrived >= count ? waiting : []
            if !release.isEmpty { waiting = [] }
            lock.unlock()
            release.forEach { $0.resume() }
        }
    }
}

/// A gateway that answers the token request with a token, or with a transport failure while
/// `offline` is on, and everything else with a 404.
private final class TokenGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var isOffline = false
    var offline: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isOffline }
        set { lock.lock(); isOffline = newValue; lock.unlock() }
    }
    lazy var client = ScriptedGateway { [unowned self] request in
        guard request.url?.path.hasSuffix("oauth2/token") == true else { return (404, "{}") }
        await self.barrier?.arriveAndWait()
        if self.offline { throw URLError(.notConnectedToInternet) }
        let (status, body) = tokenResponse()
        return (status, String(decoding: body, as: UTF8.self))
    }
    var barrier: TokenBarrier?

    var tokenRequests: Int { client.requests(to: "oauth2/token").count }
}

/// Holds the first closed session's drop from the registry until opened; every later drop, the
/// test's own cleanup or a refused start closing what it made, passes at once, so a regression
/// fails the test instead of hanging it.
private final class HeldDrop: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = false
    private var opened = false

    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return waiting }

    func open() { lock.lock(); opened = true; lock.unlock() }

    func wait() async {
        lock.lock()
        let holds = !opened && !waiting
        if holds { waiting = true }
        lock.unlock()
        guard holds else { return }
        while !{ lock.lock(); defer { lock.unlock() }; return opened }() {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

private final class Reported: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [GopaySDKError.Code] = []
    var codes: [GopaySDKError.Code] { lock.lock(); defer { lock.unlock() }; return stored }
    func add(_ error: Error) {
        guard let code = (error as? GopaySDKError)?.code else { return }
        lock.lock(); stored.append(code); lock.unlock()
    }
}

private func makeSDK(_ gateway: TokenGateway, reported: Reported = Reported(), telemetry: Telemetry = .disabled) -> GopaySDK {
    GopaySDK(
        config: GopayConfig(
            environment: .development(baseUrl: gateway.client.baseUrl),
            errorCallback: { reported.add($0) }
        ),
        networkClient: gateway.client,
        telemetry: telemetry
    )
}

private func code(of error: Error) -> GopaySDKError.Code? { (error as? GopaySDKError)?.code }

struct StartExistingSessionTests {

    @Test func aSecondStartWithAnotherSecretIsRefusedBeforeTheTokenRequest() async throws {
        let gateway = TokenGateway()
        let reported = Reported()
        let sdk = makeSDK(gateway, reported: reported)
        let first = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")
        #expect(gateway.tokenRequests == 1)

        do {
            _ = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "another")
            Issue.record("expected AUTH_012")
        } catch {
            #expect(code(of: error) == .authPaymentSessionAlreadyExists)
        }

        #expect(gateway.tokenRequests == 1, "nothing went to the gateway")
        #expect(reported.codes == [.authPaymentSessionAlreadyExists], "reported once, through errorCallback")
        #expect(await sdk.getPaymentSession("p1") === first)
        try await first.ensureOpen()
        await first.close()
    }

    @Test func aSecondStartWithoutANetworkIsStillAuth012() async throws {
        let gateway = TokenGateway()
        let sdk = makeSDK(gateway)
        let first = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")
        gateway.offline = true

        do {
            _ = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")
            Issue.record("expected AUTH_012")
        } catch {
            #expect(code(of: error) == .authPaymentSessionAlreadyExists, "not a network error")
        }
        #expect(gateway.tokenRequests == 1)
        await first.close()
    }

    /// The check before the token does not decide a race: two starts that both got past it are
    /// told apart by the registration, as before.
    @Test func twoConcurrentStartsStillEndInOneSessionAndOneAuth012() async throws {
        let gateway = TokenGateway()
        gateway.barrier = TokenBarrier(count: 2)
        let sdk = makeSDK(gateway)

        let results = await withTaskGroup(of: Result<PaymentSession, Error>.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    do { return .success(try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")) }
                    catch { return .failure(error) }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }

        let sessions = results.compactMap { try? $0.get() }
        let errors = results.compactMap { result -> Error? in
            if case .failure(let error) = result { return error }
            return nil
        }
        #expect(sessions.count == 1)
        #expect(errors.map(code(of:)) == [.authPaymentSessionAlreadyExists])
        #expect(gateway.tokenRequests == 2, "both got past the check and asked for a token")
        await sessions.first?.close()
    }

    @Test func aStartAfterCloseGoesThrough() async throws {
        let gateway = TokenGateway()
        let sdk = makeSDK(gateway)
        let first = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")
        await first.close()

        let second = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")

        #expect(second !== first)
        #expect(gateway.tokenRequests == 2)
        await second.close()
    }

    /// U5: a session that is closed but not yet dropped from the registry, as a `close()` running
    /// at the same time leaves it, does not count: the check before the token lets a start
    /// through. An open one still does. Fails while the check counts every registered session.
    @Test func aClosedSessionNotYetDroppedDoesNotCount() async throws {
        let gateway = TokenGateway()
        let session = try await PaymentSession.create(
            paymentId: "p1", paymentSecret: "s", scope: PaymentSession.defaultScope,
            authApi: AuthAPI(client: gateway.client),
            publicApi: PublicAPI(client: gateway.client, clientId: nil, shareableKey: nil),
            client: gateway.client,
            callbacks: SessionCallbacks(onClose: { _ in
                // Kept in the registry, as a close whose drop has not run yet.
            })
        )
        let registry = SessionRegistry()
        try await registry.register(session)

        do {
            try await registry.ensureNoSession(for: "p1")
            Issue.record("an open session counts")
        } catch {
            #expect(code(of: error) == .authPaymentSessionAlreadyExists)
        }

        await session.close()
        #expect(await registry.get("p1") === session, "still registered")
        try await registry.ensureNoSession(for: "p1")
    }

    /// U5 through a whole start: the payment's session is closed but its drop from the registry
    /// is held, and a new start for the payment gets past the check, exchanges its token and
    /// registers in the closed session's place. The held drop then leaves the new session alone.
    /// Fails while the registration refuses the closed session with AUTH_012.
    @Test func aStartRightAfterCloseTakesTheClosedSessionsPlace() async throws {
        let gateway = TokenGateway()
        let sdk = makeSDK(gateway)
        let dropGate = HeldDrop()
        defer { dropGate.open() }
        sdk.beforeDroppingClosedSession = { await dropGate.wait() }
        let first = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")
        let closing = Task { await first.close() }
        #expect(await settle(until: dropGate.isWaiting))

        let second = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")

        #expect(second !== first)
        #expect(await sdk.getPaymentSession("p1") === second)
        dropGate.open()
        await closing.value
        #expect(await sdk.getPaymentSession("p1") === second, "the old drop leaves the new session")
        try await second.ensureOpen()
        await second.close()
    }

    /// The order of the errors: an empty input is refused before the registry is asked.
    @Test func anEmptySecretIsAValidationErrorEvenWithALiveSession() async throws {
        let gateway = TokenGateway()
        let sdk = makeSDK(gateway)
        let first = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: "s")

        do {
            _ = try await sdk.startPaymentSession(paymentId: "p1", paymentSecret: " ")
            Issue.record("expected VALIDATION_001")
        } catch {
            #expect(code(of: error) == .validationInvalidInput)
        }
        await first.close()
    }
}
