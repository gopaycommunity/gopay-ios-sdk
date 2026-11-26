//
//  DemoCartTests.swift
//  exampleTests
//

import Testing
@testable import example

struct DemoCartTests {

    /// With a real card on production every demo payment is real, so it charges 1 Kč.
    @Test func theSampleCartChargesOneCrown() {
        let cart = DemoCart.sample
        #expect(cart.subtotal == 351_900)
        #expect(cart.shipping == 9_900)
        #expect(cart.discount == 361_700)
        #expect(cart.total == 100)
    }

    /// 1 000 Kč for the 3DS challenge: the same basket with a smaller discount.
    @Test func theSampleCartChargesTheTotalAskedFor() {
        let cart = DemoCart.sample(total: 100_000)
        #expect(cart.items.count == DemoCart.sample.items.count)
        #expect(cart.discount == 261_800)
        #expect(cart.total == 100_000)
        #expect(DemoCart.sample(total: 100).total == 100)
    }
}

/// 1 000 Kč is offered and charged on the sandbox only; production and a development gateway
/// charge 1 Kč whatever was picked.
@MainActor
struct DemoAmountTests {

    @Test func theSandboxChargesWhatWasPicked() {
        let amount = DemoAmount(environment: .sandbox)
        #expect(amount.offersThreeDSAmount)
        amount.minorUnits = DemoAmount.forThreeDS
        #expect(amount.charged == 100_000)
    }

    @Test(arguments: [DemoEnvironment.production, .development])
    func anyOtherGatewayChargesOneCrown(_ environment: DemoEnvironment) {
        let amount = DemoAmount(environment: environment)
        #expect(amount.offersThreeDSAmount == false)
        amount.minorUnits = DemoAmount.forThreeDS
        #expect(amount.charged == 100)
    }
}
