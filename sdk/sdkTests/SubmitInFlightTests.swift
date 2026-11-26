//
//  SubmitInFlightTests.swift
//  sdkTests
//
//  One submit per form at a time (GPMOB-177, N6): a second `submitCardForm` or
//  `submitCardFormWithMetadata` for a form whose submit runs does not encrypt again, it gets the
//  first call's result. The fields are read-only meanwhile. Gates hold the encryption, so nothing
//  waits on a clock. The Android SDK runs the same cases.
//

import Testing
import Foundation
@testable import sdk

/// A gate many may wait at, opened once for all of them. A waiter whose task is cancelled stops
/// waiting, so a regression in the SDK fails a test instead of hanging the suite.
private final class SharedGate: @unchecked Sendable {
    private let state = Locked(false)

    func wait() async {
        while !state.value && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func open() { state.value = true }
}

/// An encryption that counts its calls, holds each at `gate` and then answers with a JWE
/// numbered by the call, or with `failure`.
private final class Encryption: @unchecked Sendable {
    let gate = SharedGate()
    let calls = Locked(0)
    var failure: Error?

    func encrypt(_ card: GopayCardData) async throws -> String {
        calls.value += 1
        let call = calls.value
        await gate.wait()
        try Task.checkCancellation()
        if let failure { throw failure }
        return "jwe.\(call).iv.ciphertext.tag"
    }
}

/// A lookup that records the card numbers it was given and answers with `metadata`.
private final class Lookup: @unchecked Sendable {
    let numbers = Locked<[String]>([])
    static let metadata = CardMetadata(
        scheme: .visa, corporate: false, brand: nil, serviceType: nil, issuer: nil, issuerCountry: nil
    )

    func lookUp(_ number: String) async throws -> CardMetadata? {
        numbers.value.append(number)
        return Self.metadata
    }
}

struct SubmitInFlightTests {

    private static let pan = "4444444444444448"
    private static let valid = GopayCardFormData(
        cardNumber: pan, expirationMonth: "12", expirationYear: "30", cvv: "123"
    )

    /// An SDK of the test's own with one form registered under `form`, holding a valid card.
    private struct Checkout {
        let sdk: GopaySDK
        let resets: Locked<Int>
        let owner: CardFormOwner
    }

    private func checkout(_ form: String) -> Checkout {
        let sdk = GopaySDK(
            config: GopayConfig(
                environment: .development(baseUrl: "https://gw.example/api/"), clientId: "c", shareableKey: "k"
            ),
            networkClient: ScriptedGateway { _ in (500, "") }
        )
        let resets = Locked(0)
        let owner = CardFormOwner()
        sdk.registerCardFormReset({ resets.value += 1 }, formId: form, owner: owner)
        sdk.updateCardFormData(Self.valid, formId: form, owner: owner)
        return Checkout(sdk: sdk, resets: resets, owner: owner)
    }

    /// Starts a plain submit of `form` and returns once its encryption has begun.
    private func startPlain(_ sdk: GopaySDK, _ form: String, _ encryption: Encryption) async -> Task<String, Error> {
        let task = Task { try await sdk.submitStoredCardPlain(formId: form, encrypt: encryption.encrypt) }
        await settle(until: encryption.calls.value >= 1)
        return task
    }

    @Test func aSecondSubmitGetsTheFirstOnesJweWithoutEncryptingAgain() async throws {
        let form = self.checkout("n6-same")
        let sdk = form.sdk
        let resets = form.resets
        let encryption = Encryption()
        let first = await startPlain(sdk, "n6-same", encryption)
        #expect(sdk.isSubmitting(formId: "n6-same"))

        let second = Task { try await sdk.submitStoredCardPlain(formId: "n6-same", encrypt: encryption.encrypt) }
        let third = Task { try await sdk.submitStoredCardPlain(formId: nil, encrypt: encryption.encrypt) }
        #expect(await settle(until: sdk.submitWaiters(formId: "n6-same") == 2))
        encryption.gate.open()

        let jwe = try await first.value
        #expect(try await second.value == jwe)
        #expect(try await third.value == jwe, "a submit without an ID resolves to the same form")
        #expect(encryption.calls.value == 1, "one encryption")
        #expect(sdk.isSubmitting(formId: "n6-same") == false)
        #expect(sdk.internalCardFormData["n6-same"] == nil)
        await drainMainQueue()
        #expect(resets.value == 1, "the form is emptied once")
    }

    @Test func aSecondSubmitGetsTheFirstOnesError() async throws {
        let form = self.checkout("n6-error")
        let sdk = form.sdk
        let encryption = Encryption()
        encryption.failure = GopaySDKError(.networkNoConnection, message: "offline")
        let first = await startPlain(sdk, "n6-error", encryption)
        let second = Task { try await sdk.submitStoredCardPlain(formId: "n6-error", encrypt: encryption.encrypt) }
        #expect(await settle(until: sdk.submitWaiters(formId: "n6-error") == 1))
        encryption.gate.open()

        for task in [first, second] {
            do {
                _ = try await task.value
                Issue.record("expected the encryption's error")
            } catch {
                #expect((error as? GopaySDKError)?.code == .networkNoConnection)
            }
        }
        #expect(encryption.calls.value == 1)
        #expect(sdk.internalCardFormData["n6-error"]?.isValid == true, "a failed submit leaves the card")
        #expect(sdk.isSubmitting(formId: "n6-error") == false)
    }

    /// A metadata submit joining a plain one takes its JWE and looks the card up itself, by the
    /// first eight digits the SDK keeps for it.
    @Test func aMetadataSubmitJoiningAPlainOneLooksTheCardUpItself() async throws {
        let form = self.checkout("n6-plain-first")
        let sdk = form.sdk
        let encryption = Encryption()
        let lookup = Lookup()
        let first = await startPlain(sdk, "n6-plain-first", encryption)
        let second = Task {
            try await sdk.submitStoredCardWithMetadata(formId: "n6-plain-first", encrypt: encryption.encrypt, lookUp: lookup.lookUp)
        }
        await settle(until: lookup.numbers.value.count == 1)
        #expect(await settle(until: sdk.submitWaiters(formId: "n6-plain-first") == 1))
        encryption.gate.open()

        let jwe = try await first.value
        let withMetadata = try await second.value
        #expect(withMetadata.encryptedPayload == jwe)
        #expect(withMetadata.cardMetadata == Lookup.metadata)
        #expect(lookup.numbers.value == [String(Self.pan.prefix(8))])
        #expect(encryption.calls.value == 1)
    }

    /// A plain submit joining a metadata one takes the JWE alone; nothing is looked up twice.
    @Test func aPlainSubmitJoiningAMetadataOneTakesTheJwe() async throws {
        let form = self.checkout("n6-metadata-first")
        let sdk = form.sdk
        let encryption = Encryption()
        let lookup = Lookup()
        let first = Task {
            try await sdk.submitStoredCardWithMetadata(formId: "n6-metadata-first", encrypt: encryption.encrypt, lookUp: lookup.lookUp)
        }
        await settle(until: encryption.calls.value == 1)
        let second = Task { try await sdk.submitStoredCardPlain(formId: "n6-metadata-first", encrypt: encryption.encrypt) }
        let third = Task {
            try await sdk.submitStoredCardWithMetadata(formId: "n6-metadata-first", encrypt: encryption.encrypt, lookUp: lookup.lookUp)
        }
        #expect(await settle(until: sdk.submitWaiters(formId: "n6-metadata-first") == 2))
        encryption.gate.open()

        let withMetadata = try await first.value
        #expect(try await second.value == withMetadata.encryptedPayload)
        #expect(try await third.value.cardMetadata == withMetadata.cardMetadata, "the same metadata")
        #expect(lookup.numbers.value.count == 1)
        #expect(encryption.calls.value == 1)
    }

    /// A waiting submit that is cancelled ends with the cancellation; the first one goes on.
    @Test func aCancelledSecondSubmitLeavesTheFirstOneRunning() async throws {
        let form = self.checkout("n6-cancel-second")
        let sdk = form.sdk
        let encryption = Encryption()
        let first = await startPlain(sdk, "n6-cancel-second", encryption)
        let second = Task { try await sdk.submitStoredCardPlain(formId: "n6-cancel-second", encrypt: encryption.encrypt) }
        #expect(await settle(until: sdk.submitWaiters(formId: "n6-cancel-second") == 1))

        second.cancel()
        do {
            _ = try await second.value
            Issue.record("expected the cancellation")
        } catch {
            #expect(error is CancellationError)
        }
        encryption.gate.open()
        #expect(try await first.value.hasPrefix("jwe.1."))
        #expect(encryption.calls.value == 1)
    }

    /// A first submit that is cancelled leaves the card, so the waiting one starts its own.
    @Test func aWaitingSubmitStartsItsOwnWhenTheFirstIsCancelled() async throws {
        let form = self.checkout("n6-cancel-first")
        let sdk = form.sdk
        let encryption = Encryption()
        let first = await startPlain(sdk, "n6-cancel-first", encryption)
        let second = Task { try await sdk.submitStoredCardPlain(formId: "n6-cancel-first", encrypt: encryption.encrypt) }
        #expect(await settle(until: sdk.submitWaiters(formId: "n6-cancel-first") == 1))

        first.cancel()
        encryption.gate.open()
        do {
            _ = try await first.value
            Issue.record("expected the cancellation")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(try await second.value.hasPrefix("jwe.2."), "its own encryption")
        #expect(encryption.calls.value == 2)
    }

    /// A clear during a submit empties the form at once; the submit finishes with its card.
    @Test func aClearDuringASubmitEmptiesTheFormAndTheSubmitFinishes() async throws {
        let form = self.checkout("n6-clear")
        let sdk = form.sdk
        let resets = form.resets
        let encryption = Encryption()
        let first = await startPlain(sdk, "n6-clear", encryption)

        sdk.clearCardFormData(formId: "n6-clear")
        await drainMainQueue()
        #expect(sdk.internalCardFormData["n6-clear"] == nil)
        #expect(resets.value == 1, "emptied at once")
        encryption.gate.open()

        #expect(try await first.value.hasPrefix("jwe.1."))
    }

    /// U2: a submit ends only once the form has emptied its fields on the main thread, so the
    /// fields are still read-only while they empty and a key pressed as they unlock edits an empty
    /// form. Fails while the submit ends before the wipe has run.
    @Test func aSubmitEndsOnlyOnceTheFormIsEmpty() async throws {
        let sdk = GopaySDK(
            config: GopayConfig(
                environment: .development(baseUrl: "https://gw.example/api/"), clientId: "c", shareableKey: "k"
            ),
            networkClient: ScriptedGateway { _ in (500, "") }
        )
        let owner = CardFormOwner()
        let submittingAtWipe = Locked<[Bool]>([])
        sdk.registerCardFormReset({
            submittingAtWipe.value.append(sdk.isSubmitting(formId: "u2"))
        }, formId: "u2", owner: owner)
        sdk.updateCardFormData(Self.valid, formId: "u2", owner: owner)

        let jwe = try await Task.detached {
            try await sdk.submitStoredCardPlain(formId: "u2") { _ in "header.key.iv.ciphertext.tag" }
        }.value

        #expect(jwe == "header.key.iv.ciphertext.tag")
        #expect(submittingAtWipe.value == [true], "emptied before the submit ended, while still read-only")
        #expect(sdk.isSubmitting(formId: "u2") == false)
    }

    /// U8, A3.2: a call that joins a running submit tells the form nothing and sends no step of
    /// its own: one raise of the flag, one `submit-request`, one `submit`.
    @Test func aJoiningCallTellsTheFormAndTheTelemetryNothing() async throws {
        let probe = TelemetryProbe()
        let sdk = GopaySDK(
            config: GopayConfig(
                environment: .development(baseUrl: "https://gw.example/api/"), clientId: "c", shareableKey: "k"
            ),
            networkClient: ScriptedGateway { _ in (500, "") },
            telemetry: probe.telemetry
        )
        let owner = CardFormOwner()
        let attempts = Locked(0)
        sdk.registerCardFormReset({}, submitAttempted: { attempts.value += 1 }, formId: "u8-quiet", owner: owner)
        probe.telemetry.cardFormReady(owner: owner)
        sdk.updateCardFormData(Self.valid, formId: "u8-quiet", owner: owner)
        let encryption = Encryption()

        let first = await startPlain(sdk, "u8-quiet", encryption)
        let second = Task { try await sdk.submitStoredCardPlain(formId: "u8-quiet", encrypt: encryption.encrypt) }
        #expect(await settle(until: sdk.submitWaiters(formId: "u8-quiet") == 1))
        encryption.gate.open()
        _ = try await (first.value, second.value)
        await drainMainQueue()
        probe.telemetry.cardFormUnmounted(owner: owner)

        let events = await probe.settledEvents(3)
        let names = events.compactMap { $0["function_name"] as? String }
        #expect(names.filter { $0 == "PAYMENT_CARD.submit-request" }.count == 1)
        #expect(events.filter { $0["element_id"] as? String == "card-form" }.count == 1, "one submit step")
        #expect(attempts.value == 1, "the form heard of one submit")
    }

    /// U8, A3.3: each public call reports its own error to `errorCallback`, exactly once: a
    /// double tap that fails is two reports, not one and not four.
    @Test func eachPublicCallReportsItsErrorOnce() async throws {
        let gate = SharedGate()
        let reported = ReportedErrors()
        let gateway = ScriptedGateway { request in
            if request.url?.path.hasSuffix("cards/public-key") == true { await gate.wait() }
            return (500, "")
        }
        let sdk = GopaySDK(
            config: GopayConfig(
                environment: .development(baseUrl: gateway.baseUrl), clientId: "c", shareableKey: "k",
                errorCallback: { reported.append($0) }
            ),
            networkClient: gateway
        )
        let owner = CardFormOwner()
        sdk.registerCardFormReset({}, formId: "u8-errors", owner: owner)
        sdk.updateCardFormData(Self.valid, formId: "u8-errors", owner: owner)

        let first = Task { try await sdk.submitCardForm(formId: "u8-errors") }
        #expect(await settle(until: sdk.isSubmitting(formId: "u8-errors")))
        let second = Task { try await sdk.submitCardForm(formId: "u8-errors") }
        #expect(await settle(until: sdk.submitWaiters(formId: "u8-errors") == 1))
        gate.open()

        var codes: [GopaySDKError.Code?] = []
        for task in [first, second] {
            do { _ = try await task.value } catch { codes.append((error as? GopaySDKError)?.code) }
        }
        #expect(codes.count == 2)
        #expect(codes[0] != nil && codes[0] == codes[1], "the same error for both")
        #expect(reported.codes.count == 2, "one report per call")
        #expect(Set(reported.codes).count == 1)
    }

    /// Each submit is its own: a submit for another form is not joined.
    @Test func submitsOfTwoFormsRunApart() async throws {
        let form = self.checkout("n6-one")
        let sdk = form.sdk
        let other = CardFormOwner()
        sdk.registerCardFormReset({}, formId: "n6-two", owner: other)
        sdk.updateCardFormData(Self.valid, formId: "n6-two", owner: other)
        let encryption = Encryption()
        let first = await startPlain(sdk, "n6-one", encryption)
        let second = Task { try await sdk.submitStoredCardPlain(formId: "n6-two", encrypt: encryption.encrypt) }
        await settle(until: encryption.calls.value == 2)
        encryption.gate.open()

        #expect(try await first.value != second.value)
        withExtendedLifetime(other) {}
    }
}

private func drainMainQueue() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}
