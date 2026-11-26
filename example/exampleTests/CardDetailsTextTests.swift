//
//  CardDetailsTextTests.swift
//  exampleTests
//
//  The rows of the console's "Card details (BIN lookup)" panel. The Android demo tests the same
//  rows.
//

import Testing
import GopaySDK
@testable import example

struct CardDetailsTextTests {

    @Test func fullMetadataGivesEveryRowInTheGatewaysSpelling() {
        let metadata = CardMetadata(
            scheme: .visa, corporate: false, brand: "GOLD", serviceType: .debit,
            issuer: "Example Bank", issuerCountry: "CZE"
        )

        #expect(CardDetailsText.corporate(metadata) == .init(label: "Corporate card", value: "NO"))
        #expect(CardDetailsText.details(metadata) == [
            .init(label: "Scheme", value: "VISA"),
            .init(label: "Brand", value: "GOLD"),
            .init(label: "Service type", value: "DEBIT"),
            .init(label: "Issuer", value: "Example Bank"),
            .init(label: "Issuer country", value: "CZE"),
        ])
    }

    @Test func aCorporateCardSaysYesAndAMissingFieldADash() {
        let metadata = CardMetadata(scheme: .mastercard, corporate: true)

        #expect(CardDetailsText.corporate(metadata).value == "YES")
        #expect(CardDetailsText.details(metadata).map(\.value) == ["MASTERCARD", "—", "—", "—", "—"])
    }

    @Test func noMetadataIsSaidAsSuch() {
        #expect(CardDetailsText.noMetadata
            == "No metadata: the gateway does not know this card, or the lookup did not answer.")
    }
}
