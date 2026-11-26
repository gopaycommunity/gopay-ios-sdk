//
//  CardFormDataLifecycleTests.swift
//  sdkTests
//
//  Verifies that card data held for PaymentCardForm is removed from memory once it is no
//  longer needed (GPMOB-140; PCI DSS 4.0.1, req. 3.3.1).
//

import Testing
import Foundation
import Security
@testable import sdk

// MARK: - In-memory lifecycle (no network)

struct CardFormDataLifecycleTests {

    private func makeData() -> GopayCardFormData {
        GopayCardFormData(cardNumber: "4444333322221111", expirationMonth: "12", expirationYear: "30", cvv: "123")
    }

    @Test func updateStoresAndClearRemoves() {
        let sdk = GopaySDK()
        sdk.updateCardFormData(makeData(), formId: "f1")
        #expect(sdk.internalCardFormData["f1"] != nil)
        #expect(sdk.mostRecentFormId == "f1")

        sdk.clearCardFormData(formId: "f1")
        #expect(sdk.internalCardFormData.isEmpty)
        #expect(sdk.mostRecentFormId == nil)
    }

    @Test func clearingOneFormLeavesTheOther() {
        let sdk = GopaySDK()
        sdk.updateCardFormData(makeData(), formId: "f1")
        sdk.updateCardFormData(makeData(), formId: "f2")

        sdk.clearCardFormData(formId: "f1")
        #expect(sdk.internalCardFormData["f1"] == nil)
        #expect(sdk.internalCardFormData["f2"] != nil)
        // f2 was the most recent form and must stay resolvable.
        #expect(sdk.mostRecentFormId == "f2")
    }

    @Test func clearingUnknownFormIdIsANoOp() {
        let sdk = GopaySDK()
        sdk.updateCardFormData(makeData(), formId: "f1")

        sdk.clearCardFormData(formId: "ghost")
        #expect(sdk.internalCardFormData["f1"] != nil)
        #expect(sdk.mostRecentFormId == "f1")
    }

    @Test func updateAfterClearStoresAgain() {
        // Documents the deliberate semantics: a keystroke (or the form's onAppear re-sync)
        // after a clear makes the form submittable again.
        let sdk = GopaySDK()
        sdk.updateCardFormData(makeData(), formId: "f1")
        sdk.clearCardFormData(formId: "f1")

        sdk.updateCardFormData(makeData(), formId: "f1")
        #expect(sdk.internalCardFormData["f1"] != nil)
        #expect(sdk.mostRecentFormId == "f1")
    }

    /// A submit without an ID reads the form that synced last, whatever the IDs are called, and
    /// falls back to the one before it when that one is cleared. The Android `CardFormStore`
    /// keeps the same order.
    @Test func aSubmitWithoutAnIdReadsTheFormThatSyncedLast() {
        let sdk = GopaySDK()
        for id in ["c", "a", "b"] {
            sdk.updateCardFormData(makeData(), formId: id)
        }
        #expect(sdk.mostRecentFormId == "b")
        sdk.updateCardFormData(makeData(), formId: "a")
        #expect(sdk.mostRecentFormId == "a")

        sdk.clearCardFormData(formId: "a")
        #expect(sdk.mostRecentFormId == "b")
    }

    @Test func clearWithoutFormIdRemovesEverything() {
        let sdk = GopaySDK()
        sdk.updateCardFormData(makeData(), formId: "f1")
        sdk.updateCardFormData(makeData(), formId: "f2")

        sdk.clearCardFormData()
        #expect(sdk.internalCardFormData.isEmpty)
        #expect(sdk.mostRecentFormId == nil)
    }
}

// MARK: - submitCardForm cleanup (network)
//
// Declared as an extension of `SessionNetworkTests` so these tests join its
// `@Suite(.serialized)` and never race other tests for the shared `StubURLProtocol` state.

private let lifecycleStubBaseURL = "https://stub.test/"

private func lifecycleStubbedClient() -> DefaultNetworkClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return DefaultNetworkClient(baseUrl: lifecycleStubBaseURL, configuration: config)
}

extension SessionNetworkTests {

    private func lifecycleSDK() -> GopaySDK {
        let config = GopayConfig(
            environment: .development(baseUrl: lifecycleStubBaseURL),
            clientId: "c",
            shareableKey: "k"
        )
        return GopaySDK(config: config, networkClient: lifecycleStubbedClient())
    }

    private func filledData() -> GopayCardFormData {
        GopayCardFormData(cardNumber: "4444333322221111", expirationMonth: "12", expirationYear: "30", cvv: "123")
    }

    @Test func submitCardForm_success_returnsJweAndClearsStorage() async throws {
        let jwkJSON = try TestEncryptionKey().publicJWKJSON
        StubURLProtocol.reset { req in
            (req.url?.path.hasSuffix("cards/public-key") ?? false) ? (200, jwkJSON) : (404, Data())
        }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(filledData(), formId: "f1")

        let jwe = try await sdk.submitCardForm()
        #expect(jwe.split(separator: ".").count == 5) // compact JWE serialization
        #expect(sdk.internalCardFormData.isEmpty)
        #expect(sdk.mostRecentFormId == nil)

        // The data is gone, so a second submit for the same form must fail.
        do {
            _ = try await sdk.submitCardForm()
            Issue.record("expected noCardFormData")
        } catch let error as GopaySDKError {
            #expect(error.code == .validationCardFormEmpty)
            #expect(error.message == GopaySDKErrors.noCardFormData)
        }

        // The emptied form syncs its empty fields back in on its next appearance or keystroke;
        // that is still a form without a card, so the answer stays noCardFormData, as on Android.
        sdk.updateCardFormData(GopayCardFormData(), formId: "f1")
        do {
            _ = try await sdk.submitCardForm(formId: "f1")
            Issue.record("expected noCardFormData")
        } catch let error as GopaySDKError {
            #expect(error.code == .validationCardFormEmpty)
            #expect(error.message == GopaySDKErrors.noCardFormData)
        }
    }

    /// A form on screen that nobody has typed into has synced empty fields: no card, not an
    /// invalid one. Hosts key their "enter the card" path on this code, `VALIDATION_008`.
    @Test func submitCardForm_emptyForm_throwsNoCardFormData() async throws {
        StubURLProtocol.reset { _ in (500, Data()) }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(GopayCardFormData(), formId: "f1")

        do {
            _ = try await sdk.submitCardForm(formId: "f1")
            Issue.record("expected noCardFormData")
        } catch let error as GopaySDKError {
            #expect(error.code == .validationCardFormEmpty)
            #expect(error.message == GopaySDKErrors.noCardFormData)
        }
        #expect(StubURLProtocol.paths.isEmpty)
    }

    /// A card that is typed but fails validation is a different answer: the user has to fix it,
    /// not enter it.
    @Test func submitCardForm_partiallyTypedForm_throwsInvalidCardFormData() async throws {
        StubURLProtocol.reset { _ in (500, Data()) }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(GopayCardFormData(cardNumber: "4444"), formId: "f1")

        do {
            _ = try await sdk.submitCardForm(formId: "f1")
            Issue.record("expected invalidCardFormData")
        } catch let error as GopaySDKError {
            #expect(error.code == .validationInvalidInput)
            #expect(error.message == GopaySDKErrors.invalidCardFormData)
        }
    }

    /// The message of the empty form names the form as 3.0 calls it; the Android SDK throws the
    /// same text.
    @Test func theEmptyFormMessageNamesTheFormOf3() {
        #expect(GopaySDKErrors.noCardFormData == "No card form data available. Please use PaymentCardForm to enter card data.")
        #expect(GopaySDKErrors.invalidCardFormData == "Card form data is invalid. Please check all fields.")
        #expect(GopaySDKError.Code.validationCardFormEmpty.rawValue == "VALIDATION_008")
    }

    @Test func aSuccessfulSubmitRunsTheRegisteredWipe() async throws {
        // Only that the wipe is invoked; that it actually empties a live form's fields is covered
        // by CardFormResetTests, which hosts a real PaymentCardForm.
        // Clearing the SDK's copy leaves the digits on screen, so the form registers a wipe and
        // the card does not outlive the JWE made from it (GPMOB-140; PCI DSS 4.0.1, req. 3.3.1).
        let jwkJSON = try TestEncryptionKey().publicJWKJSON
        StubURLProtocol.reset { req in
            (req.url?.path.hasSuffix("cards/public-key") ?? false) ? (200, jwkJSON) : (404, Data())
        }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(filledData(), formId: "f1")

        let wiped = Locked(false)
        // Held for the whole test, as the form holds its owner for its whole life: the SDK keeps
        // it weakly, and a form that is gone is not a form a submit picks.
        let form = CardFormOwner()
        sdk.registerCardFormReset({ wiped.value = true }, formId: "f1", owner: form)

        _ = try await sdk.submitCardForm()
        await drainMainQueue()

        #expect(wiped.value)
        withExtendedLifetime(form) {}
    }

    @Test func aSubmitThatFailsToEncryptDoesNotRunTheWipe() async throws {
        // The mirror of the rule above: nothing is authorized yet, so the user must not have to
        // retype the card after a network drop. Android resets on success only for the same reason.
        StubURLProtocol.reset { _ in (500, Data()) }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(filledData(), formId: "f1")

        let wiped = Locked(false)
        let form = CardFormOwner()
        sdk.registerCardFormReset({ wiped.value = true }, formId: "f1", owner: form)

        await #expect(throws: GopaySDKError.self) {
            _ = try await sdk.submitCardForm()
        }
        await drainMainQueue()

        #expect(wiped.value == false)
        withExtendedLifetime(form) {}
    }

    @Test func unregisteringDropsTheHandlerAndTheCard() async throws {
        // The form empties its own fields before it unregisters, so the SDK runs no wipe here.
        // The handler and the SDK's copy are gone afterwards, so a later submit finds no card and
        // cannot reach a view that has left.
        StubURLProtocol.reset { _ in (500, Data()) }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(filledData(), formId: "f1")
        let owner = CardFormOwner()

        let wipeCount = Locked(0)
        sdk.registerCardFormReset({ wipeCount.value += 1 }, formId: "f1", owner: owner)

        sdk.unregisterCardFormReset(formId: "f1", owner: owner)
        await drainMainQueue()
        #expect(wipeCount.value == 0)
        #expect(sdk.internalCardFormData["f1"] == nil)

        await #expect(throws: GopaySDKError.self) { _ = try await sdk.submitCardForm(formId: "f1") }
        await drainMainQueue()
        #expect(wipeCount.value == 0)
        #expect(StubURLProtocol.paths.isEmpty)
    }

    /// Two forms under the same ID with overlapping lives, as a navigation transition or a
    /// `key()` churn produces: the first form's departure must not take the second form's card
    /// and handlers with it. The Android `CardFormStore` keeps the same owner token.
    @Test func aReplacedFormTakesNothingWithItWhenItLeaves() async {
        let sdk = lifecycleSDK()
        let first = CardFormOwner()
        let second = CardFormOwner()
        let firstWipes = Locked(0)
        let secondWipes = Locked(0)
        let secondAttempts = Locked(0)
        sdk.registerCardFormReset({ firstWipes.value += 1 }, formId: "shared", owner: first)
        sdk.updateCardFormData(filledData(), formId: "shared", owner: first)
        sdk.registerCardFormReset(
            { secondWipes.value += 1 }, submitAttempted: { secondAttempts.value += 1 },
            formId: "shared", owner: second
        )
        sdk.updateCardFormData(filledData(), formId: "shared", owner: second)

        sdk.unregisterCardFormReset(formId: "shared", owner: first)
        await drainMainQueue()

        // The card and the second form's handlers are still there, the first form was told nothing.
        #expect(sdk.internalCardFormData["shared"] != nil)
        #expect(firstWipes.value == 0)
        sdk.notifyCardFormSubmitAttempted(formId: "shared")
        sdk.clearCardFormData(formId: "shared")
        await drainMainQueue()
        #expect(secondAttempts.value == 1)
        #expect(secondWipes.value == 1)

        // The second form leaving does take its own handlers with it.
        sdk.unregisterCardFormReset(formId: "shared", owner: second)
        await drainMainQueue()
        #expect(secondWipes.value == 1)
        sdk.notifyCardFormSubmitAttempted(formId: "shared")
        await drainMainQueue()
        #expect(secondAttempts.value == 1)
    }

    /// The other order: the newer form, which took the registration over, leaves first. The older
    /// one, still on screen, is registered again (GPMOB-177, R8): it is asked to hand its card
    /// back, and what it is typed into reaches the SDK. When it leaves too, nothing of it is left
    /// behind and a submit without an ID finds no card. The Android `CardFormStore` keeps the same
    /// rule.
    @Test func aNewerFormLeavingFirstRegistersTheOlderFormAgain() async {
        let sdk = lifecycleSDK()
        let older = CardFormOwner()
        let newer = CardFormOwner()
        let resyncs = Locked(0)
        sdk.registerCardFormReset({}, resync: { resyncs.value += 1 }, formId: "shared", owner: older)
        sdk.updateCardFormData(filledData(), formId: "shared", owner: older)
        sdk.registerCardFormReset({}, formId: "shared", owner: newer)
        sdk.updateCardFormData(GopayCardFormData(), formId: "shared", owner: newer)

        sdk.unregisterCardFormReset(formId: "shared", owner: newer)
        await drainMainQueue()
        #expect(resyncs.value == 1, "the older form is asked for its card")
        #expect(sdk.owner(of: "shared") === older)
        #expect(sdk.internalCardFormData["shared"] == nil, "nothing of the newer form stays")
        sdk.updateCardFormData(filledData(), formId: "shared", owner: older)
        #expect(sdk.internalCardFormData["shared"]?.cardNumber == filledData().cardNumber)
        #expect(sdk.mostRecentFormId == "shared")

        sdk.unregisterCardFormReset(formId: "shared", owner: older)
        await drainMainQueue()
        #expect(sdk.internalCardFormData.isEmpty)
        #expect(resyncs.value == 1)
        do {
            _ = try await sdk.submitCardForm()
            Issue.record("expected noCardFormData")
        } catch let error as GopaySDKError {
            #expect(error.message == GopaySDKErrors.noCardFormData)
        } catch {
            Issue.record("expected a GopaySDKError, got \(error)")
        }
    }

    /// Item 4 of the third round: while the wipe of a clear waits for the main thread, the newer
    /// of two forms under the ID leaves and the older one, registered again, hands its card back.
    /// The wipe empties the fields; the SDK's copy is dropped again with it, so no card is left.
    /// The newer form's own wipe plays the leaving here, which runs it in the same main-thread
    /// turn, just before the drop. Fails while the copy is dropped only before the wipe.
    @Test func aCardHandedBackWhileAClearWaitsIsDroppedWithTheWipe() async {
        let sdk = lifecycleSDK()
        let older = CardFormOwner()
        let newer = CardFormOwner()
        sdk.registerCardFormReset({}, resync: {
            sdk.updateCardFormData(self.filledData(), formId: "handed-back", owner: older)
        }, formId: "handed-back", owner: older)
        sdk.registerCardFormReset({
            sdk.unregisterCardFormReset(formId: "handed-back", owner: newer)
        }, formId: "handed-back", owner: newer)
        sdk.updateCardFormData(filledData(), formId: "handed-back", owner: newer)

        await Task.detached { sdk.clearCardFormData(formId: "handed-back") }.value
        await drainMainQueue()

        #expect(sdk.owner(of: "handed-back") === older, "the older form is read again")
        #expect(sdk.internalCardFormData["handed-back"] == nil, "and what it handed back is dropped")
    }

    /// A form that registers under the ID while a clear waits for the main thread is emptied by
    /// that clear too, not only dropped from the SDK. The registration is played by the wipe of
    /// the form that was there, which runs it in the same main-thread turn. Fails while the main
    /// thread runs only the wipes taken before.
    @Test func aFormRegisteredWhileAClearWaitsIsEmptiedToo() async {
        let sdk = lifecycleSDK()
        let first = CardFormOwner()
        let late = CardFormOwner()
        let lateWipes = Locked(0)
        let registeredLate = Locked(false)
        sdk.registerCardFormReset({
            guard !registeredLate.value else { return }
            registeredLate.value = true
            sdk.registerCardFormReset({ lateWipes.value += 1 }, formId: "late", owner: late)
            sdk.updateCardFormData(self.filledData(), formId: "late", owner: late)
        }, formId: "late", owner: first)

        await Task.detached { sdk.clearCardFormData(formId: "late") }.value
        await drainMainQueue()

        #expect(lateWipes.value >= 1, "the late form's fields are emptied")
        #expect(sdk.internalCardFormData["late"] == nil, "and its card dropped")
    }

    /// A covered form that leaves first only leaves the order: the registered one stays, and when
    /// it leaves, nobody is asked for a card.
    @Test func aCoveredFormLeavingFirstLeavesTheRegisteredOneAlone() async {
        let sdk = lifecycleSDK()
        let older = CardFormOwner()
        let newer = CardFormOwner()
        let resyncs = Locked(0)
        sdk.registerCardFormReset({}, resync: { resyncs.value += 1 }, formId: "covered", owner: older)
        sdk.registerCardFormReset({}, resync: { resyncs.value += 1 }, formId: "covered", owner: newer)
        sdk.updateCardFormData(filledData(), formId: "covered", owner: newer)

        sdk.unregisterCardFormReset(formId: "covered", owner: older)
        #expect(sdk.owner(of: "covered") === newer)
        #expect(sdk.internalCardFormData["covered"]?.cardNumber == filledData().cardNumber)

        sdk.unregisterCardFormReset(formId: "covered", owner: newer)
        await drainMainQueue()
        #expect(resyncs.value == 0)
        #expect(sdk.owner(of: "covered") == nil)
    }

    /// A form another one under the same ID has replaced writes nothing: not over the registered
    /// form's card, and not as the most recent form a submit without an ID would pick.
    @Test func anUnregisteredFormsEditsNeverReachTheSDK() async {
        let sdk = lifecycleSDK()
        let replaced = CardFormOwner()
        let registered = CardFormOwner()
        sdk.registerCardFormReset({}, formId: "shared", owner: replaced)
        sdk.registerCardFormReset({}, formId: "shared", owner: registered)
        let typed = GopayCardFormData(cardNumber: "4444")
        sdk.updateCardFormData(typed, formId: "shared", owner: registered)
        sdk.updateCardFormData(GopayCardFormData(), formId: "other", owner: CardFormOwner())

        sdk.updateCardFormData(filledData(), formId: "shared", owner: replaced)
        #expect(sdk.internalCardFormData["shared"]?.cardNumber == typed.cardNumber)
        #expect(sdk.internalCardFormData["other"] == nil, "a form that never registered writes nothing either")
        #expect(sdk.mostRecentFormId == "shared")
        #expect(sdk.owner(of: "shared") === registered)
        #expect(sdk.owner(of: "shared") !== replaced)
    }

    /// The replaced form syncs on every keystroke; the integrator is told once per ID that its
    /// input goes nowhere, and again only after a form registers under the ID anew.
    @Test func aReplacedFormsSyncWarnsOncePerId() async {
        // The warning is printed only with debug logging on, like every other one.
        let config = GopayConfig(
            environment: .development(baseUrl: lifecycleStubBaseURL),
            clientId: "c",
            shareableKey: "k",
            debugLoggingEnabled: true
        )
        let sdk = GopaySDK(config: config, networkClient: lifecycleStubbedClient())
        let warnings = Locked<[String]>([])
        sdk.warnSink = { message in warnings.value.append(message) }
        let replaced = CardFormOwner()
        let registered = CardFormOwner()
        sdk.registerCardFormReset({}, formId: "shared", owner: replaced)
        sdk.registerCardFormReset({}, formId: "shared", owner: registered)

        sdk.updateCardFormData(GopayCardFormData(cardNumber: "4"), formId: "shared", owner: replaced)
        sdk.updateCardFormData(GopayCardFormData(cardNumber: "44"), formId: "shared", owner: replaced)
        sdk.updateCardFormData(GopayCardFormData(cardNumber: "4"), formId: "shared", owner: registered)
        #expect(warnings.value.count == 1)
        #expect(warnings.value.first?.contains("'shared'") == true)

        sdk.registerCardFormReset({}, formId: "shared", owner: replaced)
        sdk.updateCardFormData(GopayCardFormData(cardNumber: "4"), formId: "shared", owner: registered)
        #expect(warnings.value.count == 2, "a new registration opens the warning again")
    }

    /// A wipe writes SwiftUI state, so the SDK hops it to the main thread. Tests run off it, so
    /// they have to let that hop land before reading the result.
    private func drainMainQueue() async {
        await MainActor.run {
            // Nothing to do here: reaching the main actor is the point, the wipe queued before
            // this hop has landed by the time it returns.
        }
    }

    /// R5: `clearCardFormData` needs no configuration. Before `initialize` it empties the forms
    /// on screen and the SDK's copy, and throws nothing, as on Android since 3.2.
    @Test func clearingBeforeInitializeEmptiesTheForms() async {
        let sdk = GopaySDK()
        #expect(sdk.config == nil)
        let wiped = Locked(0)
        let owner = CardFormOwner()
        sdk.registerCardFormReset({ wiped.value += 1 }, formId: "before-init", owner: owner)
        sdk.updateCardFormData(filledData(), formId: "before-init", owner: owner)

        sdk.clearCardFormData(formId: "before-init")
        await drainMainQueue()
        #expect(sdk.internalCardFormData.isEmpty)
        #expect(wiped.value == 1)

        sdk.updateCardFormData(filledData(), formId: "before-init", owner: owner)
        sdk.clearCardFormData()
        await drainMainQueue()
        #expect(sdk.internalCardFormData.isEmpty)
        #expect(wiped.value == 2)
    }

    @Test func clearingEveryFormWipesEveryFieldOnScreen() async {
        // Documented as the call for "the user abandoned checkout while the form stayed up", so
        // it has to reach the fields too, not just the SDK's copy.
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(filledData(), formId: "f1")
        sdk.updateCardFormData(filledData(), formId: "f2")

        let wiped = Locked(0)
        let forms = (CardFormOwner(), CardFormOwner())
        sdk.registerCardFormReset({ wiped.value += 1 }, formId: "f1", owner: forms.0)
        sdk.registerCardFormReset({ wiped.value += 1 }, formId: "f2", owner: forms.1)
        defer { withExtendedLifetime(forms) {} }

        sdk.clearCardFormData()
        await drainMainQueue()

        #expect(wiped.value == 2)
        #expect(sdk.internalCardFormData.isEmpty)
    }

    @Test func submitCardForm_encryptionFailure_keepsData() async throws {
        // Key endpoint down → encryption can't happen. Authorization hasn't occurred yet,
        // so the user's input must survive for a retry (deliberate decision, GPMOB-140).
        StubURLProtocol.reset { _ in (500, Data()) }
        let sdk = lifecycleSDK()
        sdk.updateCardFormData(filledData(), formId: "f1")

        await #expect(throws: GopaySDKError.self) {
            _ = try await sdk.submitCardForm()
        }
        #expect(sdk.internalCardFormData["f1"] != nil)
        #expect(sdk.mostRecentFormId == "f1")
    }
}

/// A `Sendable` box for a value a test closure sets and the test body reads, from any thread.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}

// MARK: - The submit tells the form first

extension SessionNetworkTests {

    /// `submitCardForm` tells the form a submit was attempted before it judges the card, whatever
    /// the outcome, so an `.onSubmit` form shows its errors for an empty or invalid card.
    ///
    /// The handler is queued on the main thread before the validation error is thrown, and the
    /// test records the error on the main thread too, so the two land there in that order; a
    /// handler queued after the throw, or not at all, would put the error first.
    @Test func submitCardFormTellsTheFormBeforeValidating() async {
        StubURLProtocol.reset { _ in (500, Data()) }
        let sdk = GopaySDK(
            config: GopayConfig(environment: .development(baseUrl: stubBaseURL), clientId: "c", shareableKey: "k"),
            networkClient: stubbedClient()
        )
        let events = Locked<[String]>([])
        let form = CardFormOwner()
        defer { withExtendedLifetime(form) {} }
        sdk.registerCardFormReset(
            {}, submitAttempted: { events.value.append("attempted") }, formId: "f1", owner: form
        )

        for data in [GopayCardFormData(), GopayCardFormData(cardNumber: "4444")] {
            sdk.updateCardFormData(data, formId: "f1")
            do {
                _ = try await sdk.submitCardForm(formId: "f1")
                Issue.record("expected a validation error")
            } catch let error as GopaySDKError {
                await MainActor.run { events.value.append(error.message) }
            } catch {
                Issue.record("expected a GopaySDKError, got \(error)")
            }
        }

        #expect(events.value == [
            "attempted", GopaySDKErrors.noCardFormData,
            "attempted", GopaySDKErrors.invalidCardFormData,
        ])

        // A form id nothing is registered for tells nobody and still fails as before.
        await #expect(throws: GopaySDKError.self) { try await sdk.submitCardForm(formId: "other") }
        await MainActor.run {}
        #expect(events.value.count == 4)
    }
}
