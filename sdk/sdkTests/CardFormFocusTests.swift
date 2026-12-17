//
//  CardFormFocusTests.swift
//  sdkTests
//
//  The form hands the keyboard from one field to the next in one step once a field is typed out:
//  the next field takes the focus before the previous one lets it go, so the keyboard never goes
//  down on the way and a `.medium` sheet keeps its height (GPMOB-192).
//

import Testing
import Foundation
import SwiftUI
import UIKit
@testable import sdk

// Part of the serialized `CardFormResetTests`: those clear every form on the shared SDK, which
// empties this one too and takes its focus, so the two must not run side by side.
extension CardFormResetTests {

    private func hostFocusForm<Form: View>(_ form: Form) async throws -> (UIWindow, [UITextField]) {
        GopaySDK.shared.clearCardFormData()
        let window = try await hostedWindow(form)
        return (window, textFields(in: window))
    }

    /// Focuses `field` as a tap does.
    private func tap(_ field: UITextField) async throws {
        field.becomeFirstResponder()
        await settle(until: field.isFirstResponder)
        try #require(field.isFirstResponder)
        deliver(.editingDidBegin, to: field)
    }

    /// Runs what `field` does for `event`. The test bundle runs without a host app, where UIKit
    /// does not deliver a control's target actions, so the form hears of it through the action
    /// itself. The actions run synchronously; what they change on screen, the caller waits for.
    private func deliver(_ event: UIControl.Event, to field: UITextField) {
        for target in field.allTargets {
            for action in field.actions(forTarget: target, forControlEvent: event) ?? [] {
                _ = (target as NSObject).perform(NSSelectorFromString(action), with: field)
            }
        }
    }

    /// A card number typed out moves the keyboard to the expiration in one step: the card number
    /// lets go of it only inside the expiration's `becomeFirstResponder`, as part of UIKit moving
    /// the focus over. A field resigning on its own first takes the keyboard down for a moment and
    /// lets a `.medium` sheet drop.
    ///
    /// The test bundle has no host app and the simulator a hardware keyboard, where the keyboard
    /// notifications say nothing reliable, so the hand-over is read from the call stack that ended
    /// the card number's editing. Reading symbol names is a deliberate compromise: a `UITextField`
    /// subclass that records its own calls would need the form to build its fields through a
    /// factory the tests can replace, which the SDK has no other use for.
    @Test func aTypedOutCardNumberHandsTheKeyboardOnInOneStep() async throws {
        let (window, fields) = try await hostFocusForm(PaymentCardForm(locale: "en"))
        defer { window.isHidden = true }
        let (cardNumber, expiration) = (fields[0], fields[1])
        try await tap(cardNumber)

        let endings = Locked<[String]>([])
        let observer = NotificationCenter.default.addObserver(
            forName: UITextField.textDidEndEditingNotification, object: cardNumber, queue: nil
        ) { _ in
            // Delivered synchronously, so the stack is the one that ended the editing.
            let insideHandOver = Thread.callStackSymbols.contains { $0.contains("-[UITextField becomeFirstResponder]") }
            endings.value.append(insideHandOver ? "handed over" : "resigned on its own")
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        type("4444444444444448", into: cardNumber)
        await settle(until: expiration.isFirstResponder)
        #expect(expiration.isFirstResponder)
        #expect(!cardNumber.isFirstResponder)
        #expect(endings.value == ["handed over"])
        expiration.resignFirstResponder()
    }

    /// A mistyped number, 16 digits that fail the Luhn check, keeps the focus where the user can
    /// fix it; an expiration typed out moves on to the CVV.
    @Test func aMistypedCardNumberKeepsTheFocusAndAnExpirationMovesOn() async throws {
        let (window, fields) = try await hostFocusForm(PaymentCardForm(locale: "en"))
        defer { window.isHidden = true }
        let (cardNumber, expiration, cvv) = (fields[0], fields[1], fields[2])
        try await tap(cardNumber)

        type("4444444444444449", into: cardNumber)
        // Nothing to wait for when the focus stays: the form has laid out what was typed and run
        // the blocks a hand-over would have queued, so a move that has not happened will not.
        await drainMainQueue(laidOut: window)
        #expect(cardNumber.isFirstResponder)
        #expect(!expiration.isFirstResponder)

        try await tap(expiration)
        type("1230", into: expiration)
        await settle(until: cvv.isFirstResponder)
        #expect(cvv.isFirstResponder)
        cvv.resignFirstResponder()
    }

    /// A number of a brand the form does not accept, here Discover, passes the Luhn check and
    /// still keeps the focus, like a mistyped one (GPMOB-202).
    @Test func aCardNumberOfAnUnsupportedBrandKeepsTheFocus() async throws {
        let (window, fields) = try await hostFocusForm(PaymentCardForm(locale: "en"))
        defer { window.isHidden = true }
        let (cardNumber, expiration) = (fields[0], fields[1])
        try await tap(cardNumber)

        type("6011000000000004", into: cardNumber)
        await drainMainQueue(laidOut: window)
        #expect(cardNumber.isFirstResponder)
        #expect(!expiration.isFirstResponder)
        cardNumber.resignFirstResponder()
    }

    /// The card number field keeps `0` to `9` only: digits of another script typed or pasted into
    /// it are dropped, mixed in or on their own, and the SDK's copy holds what the field shows.
    @Test func theCardNumberFieldKeepsOnlyAsciiDigits() async throws {
        let (window, fields) = try await hostFocusForm(PaymentCardForm(locale: "en", formId: "ascii-digits"))
        defer { window.isHidden = true }
        let cardNumber = fields[0]
        try await tap(cardNumber)

        type("44٤٤", into: cardNumber)
        type("４４48", into: cardNumber)
        await drainMainQueue(laidOut: window)
        #expect(cardNumber.text == "4448")
        #expect(GopaySDK.shared.internalCardFormData["ascii-digits"]?.cardNumber == "4448")

        type("٤٤٤٤٤٤٤٤٤٤٤٤", into: cardNumber)
        await drainMainQueue(laidOut: window)
        #expect(cardNumber.text == "4448", "a paste of other digits alone changes nothing")
        cardNumber.resignFirstResponder()
    }

    /// A screen capture ends the input, and that is not the customer moving on: a field typed out
    /// under the cover hands the focus nowhere, so the keyboard does not come back for the next
    /// field when the capture ends, and the field the cover took the keyboard from is not one the
    /// customer left, so `.live` shows no error for it.
    @Test func aCaptureNeitherAdvancesTheFocusNorCountsAsLeavingAField() async throws {
        let screen = CapturedScreen()
        let (window, fields) = try await hostFocusForm(
            PaymentCardForm(locale: "en", validation: .live)
                .environment(
                    \.gopayCardFormCaptureProtection,
                    CardFormCaptureProtection(isEnabled: true, screenIsCaptured: { screen.isCaptured })
                )
        )
        defer { window.isHidden = true }
        let (cardNumber, expiration) = (fields[0], fields[1])
        /// Starts or ends the capture and waits until the form has drawn its cover or taken it off.
        func capture(_ isCaptured: Bool) async throws {
            screen.isCaptured = isCaptured
            NotificationCenter.default.post(name: UIScreen.capturedDidChangeNotification, object: nil)
            await settle(until: isVisible(cardNumber, in: window) == !isCaptured)
            try #require(isVisible(cardNumber, in: window) == !isCaptured, "the cover did not follow the capture")
        }

        func showsPanError() -> Bool { showsError(under: cardNumber, above: expiration, in: window) }

        try await tap(cardNumber)
        type("4444", into: cardNumber)
        await drainMainQueue(laidOut: window)
        #expect(!showsPanError(), "an error while the customer is still typing")

        try await capture(true)
        await settle(until: !cardNumber.isFirstResponder)
        deliver(.editingDidEnd, to: cardNumber)
        try await capture(false)
        // A short wait for an error that comes late, as the one below does once the field is left.
        _ = await settle(timeout: 0.5, until: showsPanError())
        #expect(!showsPanError(), "the cover taking the keyboard counted as leaving the field")

        // Typed out under the cover: the focus goes nowhere, now or once the capture ends.
        try await capture(true)
        type("444444444448", into: cardNumber)
        try await capture(false)
        await drainMainQueue(laidOut: window)
        #expect(!expiration.isFirstResponder)
        #expect(!cardNumber.isFirstResponder)

        // The customer leaving the field does show its error, so its absence above says something.
        let end = NSRange(location: 0, length: (cardNumber.text ?? "").utf16.count)
        _ = cardNumber.delegate?.textField?(cardNumber, shouldChangeCharactersIn: end, replacementString: "4444")
        try await tap(cardNumber)
        cardNumber.resignFirstResponder()
        deliver(.editingDidEnd, to: cardNumber)
        await settle(until: showsPanError())
        #expect(showsPanError(), "an error for a field the customer left")
    }

    /// A field handing the focus to another one that cannot take it does not keep the keyboard:
    /// one turn later it lets go itself, as it would have without a hand-over.
    @Test func aHandOverNobodyTakesEndsTheInput() async throws {
        let (window, fields) = try await hostFocusForm(PaymentCardForm(locale: "en"))
        defer { window.isHidden = true }
        let (cardNumber, expiration) = (fields[0], fields[1])
        try await tap(cardNumber)
        expiration.isEnabled = false

        type("4444444444444448", into: cardNumber)
        await settle(until: !cardNumber.isFirstResponder)
        #expect(!cardNumber.isFirstResponder)
        #expect(!expiration.isFirstResponder)
    }

    /// F15: a whole card number pasted into an empty field leaves the caret after the last digit,
    /// also when the focus stays (here a number that fails the Luhn check). After the delegate
    /// call UIKit moves the caret of a paste once more, to where the pasted text would end in the
    /// unformatted text, which put it behind the 13th digit; the test bundle has no host app to
    /// paste for real, so it makes that move itself. Fails while the field places the caret only
    /// once.
    @Test func aPastedCardNumberLeavesTheCaretAtTheEnd() async throws {
        let (window, fields) = try await hostFocusForm(PaymentCardForm(formId: "f15-paste"))
        defer { window.isHidden = true }
        let cardNumber = fields[0]
        try await tap(cardNumber)

        let pasted = "4444444444444449"
        let range = NSRange(location: 0, length: 0)
        _ = cardNumber.delegate?.textField?(cardNumber, shouldChangeCharactersIn: range, replacementString: pasted)
        if let afterPaste = cardNumber.position(from: cardNumber.beginningOfDocument, offset: pasted.utf16.count) {
            cardNumber.selectedTextRange = cardNumber.textRange(from: afterPaste, to: afterPaste)
        }
        await drainMainQueue(laidOut: window)

        #expect(cardNumber.text == "4444 4444 4444 4449")
        let caret = cardNumber.selectedTextRange.map { cardNumber.offset(from: cardNumber.beginningOfDocument, to: $0.start) }
        #expect(caret == 19, "the caret after the last digit")
        #expect(cardNumber.isFirstResponder, "an invalid number keeps the focus")
    }
}

/// A screen the test says is being recorded or not.
private final class CapturedScreen {
    var isCaptured = false
}
