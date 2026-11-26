//
//  CardTextFormatterTests.swift
//  sdkTests
//
//  Tests for the digits-only sanitize/format contract driving FormattedTextField's
//  real-time card number and expiration formatting.
//

import Testing
@testable import sdk

struct CardTextFormatterTests {

    // MARK: - Card number

    @Test func cardNumber_format_groupsInFours() {
        #expect(CardTextFormatter.cardNumber.format("4444333322221111") == "4444 3333 2222 1111")
    }

    @Test func cardNumber_format_partialGroupIsNotPadded() {
        #expect(CardTextFormatter.cardNumber.format("444433332222111") == "4444 3333 2222 111")
        #expect(CardTextFormatter.cardNumber.format("4") == "4")
        #expect(CardTextFormatter.cardNumber.format("") == "")
    }

    /// The card number keeps `0` to `9` and drops digits of any other script with the rest, as
    /// the Android field does.
    @Test func cardNumber_digits_keepOnlyAsciiDigits() {
        let digits = CardTextFormatter.cardNumber.digits
        #expect(digits("4444 4444-4444 4448") == "4444444444444448")
        #expect(digits("4٤٤٤4") == "44", "Arabic-Indic digits are dropped")
        #expect(digits("44４４48") == "4448", "full-width digits are dropped")
        #expect(digits("٤٤٤٤٤٤٤٤٤٤٤٤٤٤٤٨") == "")
        #expect(digits("4a4²4½") == "444", "and so is anything else that only counts as a number")
    }

    @Test func cardNumber_sanitize_isIdentity() {
        // Length capping happens upstream in the coordinator; sanitize itself does nothing extra.
        #expect(CardTextFormatter.cardNumber.sanitize("123456") == "123456")
    }

    /// The expiration and the CVV keep the same digits as the card number: `0` to `9` only, as
    /// the Android fields do. A digit of another script is dropped as it is typed or pasted.
    @Test func expirationAndCvv_digits_keepOnlyAsciiDigits() {
        #expect(CardTextFormatter.cvv.digits("1٢3") == "13", "Arabic-Indic digits are dropped")
        #expect(CardTextFormatter.cvv.digits("１23") == "23", "full-width digits are dropped")
        #expect(CardTextFormatter.cvv.isDigit("٣") == false)
        #expect(CardTextFormatter.expiration.digits("1٢/2٧") == "12")
        #expect(CardTextFormatter.expirationDigits("１２/２０２７") == "")
        #expect(CardTextFormatter.expirationDigits("12/٢٠27") == "1227")
        #expect(CardTextFormatter.expiration.isDigit("٣") == false)
    }

    /// A CVV that arrived with another script's digit, not through the field, is not valid.
    @Test func aCvvWithAnotherScriptsDigitIsInvalid() {
        #expect(GopayCardFormData(cardNumber: "4444444444444448", expirationMonth: "12", expirationYear: "30", cvv: "12٣").isCvvValid == false)
        #expect(GopayCardFormData(cardNumber: "4444444444444448", expirationMonth: "12", expirationYear: "30", cvv: "123").isCvvValid)
        #expect(GopayCardFormData(cardNumber: "4444444444444448", expirationMonth: "1٢", expirationYear: "30", cvv: "123").isExpirationValid == false)
    }

    // MARK: - Expiration digits

    @Test func expiration_digits_fourDigitYearKeepsItsLastTwo() {
        #expect(CardTextFormatter.expirationDigits("12/2027") == "1227")
        #expect(CardTextFormatter.expirationDigits("12 / 2027") == "1227")
        #expect(CardTextFormatter.expirationDigits("1/2027") == "0127")
    }

    @Test func expiration_digits_sixDigitsWithoutSeparatorKeepTheMonthAndTheYearsLastTwo() {
        #expect(CardTextFormatter.expirationDigits("122027") == "1227")
    }

    @Test func expiration_digits_typedInputIsUnchanged() {
        #expect(CardTextFormatter.expirationDigits("1227") == "1227")
        #expect(CardTextFormatter.expirationDigits("12/27") == "1227")
        #expect(CardTextFormatter.expirationDigits("12/") == "12")
        // A fifth digit typed after a complete date is cut by the cap, as before.
        #expect(CardTextFormatter.expirationDigits("12/271") == "12271")
    }

    // MARK: - Expiration sanitize

    @Test func expiration_sanitize_allowsAnyTwoDigitsUpTo12() {
        #expect(CardTextFormatter.expiration.sanitize("01") == "01")
        #expect(CardTextFormatter.expiration.sanitize("12") == "12")
    }

    @Test func expiration_sanitize_twoDigitsOver12CollapsesToFirstDigit() {
        #expect(CardTextFormatter.expiration.sanitize("13") == "1")
        #expect(CardTextFormatter.expiration.sanitize("99") == "9")
    }

    @Test func expiration_sanitize_shortInputPassesThroughUnchanged() {
        #expect(CardTextFormatter.expiration.sanitize("") == "")
        #expect(CardTextFormatter.expiration.sanitize("1") == "1")
    }

    @Test func expiration_sanitize_validMonthKeepsYearDigits() {
        #expect(CardTextFormatter.expiration.sanitize("1299") == "1299")
        #expect(CardTextFormatter.expiration.sanitize("015") == "015")
    }

    @Test func expiration_sanitize_invalidMonthWithYearDigitsCollapsesToFirstDigit() {
        #expect(CardTextFormatter.expiration.sanitize("139") == "1")
        #expect(CardTextFormatter.expiration.sanitize("999") == "9")
    }

    // MARK: - Expiration format

    @Test func expiration_format_noSlashUnderTwoDigits() {
        #expect(CardTextFormatter.expiration.format("") == "")
        #expect(CardTextFormatter.expiration.format("1") == "1")
    }

    @Test func expiration_format_trailingSlashAtExactlyTwoDigits() {
        #expect(CardTextFormatter.expiration.format("12") == "12/")
    }

    @Test func expiration_format_insertsSlashBetweenMonthAndYear() {
        #expect(CardTextFormatter.expiration.format("129") == "12/9")
        #expect(CardTextFormatter.expiration.format("1299") == "12/99")
    }
}
