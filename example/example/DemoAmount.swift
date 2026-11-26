//
//  DemoAmount.swift
//  example
//
//  The amount every payment the demo creates charges. Mirrors `DemoAmount.kt` in the Android demo.
//

import SwiftUI

/// The amount the demo's payments charge, the console's and the checkout's alike. 1 Kč by default,
/// as before, because with a real card on production every payment is real; 1 000 Kč is there for
/// the 3DS challenge, which the GoPay sandbox asks for only with a challenge card and an amount
/// over 800 CZK, and not every time. 1 000 Kč is offered and charged on the sandbox only: against
/// any other gateway every payment charges 1 Kč, whatever was picked. Kept for the life of the
/// process, like the environment. The Android demo does the same.
@MainActor
final class DemoAmount: ObservableObject {
    static let shared = DemoAmount()

    /// The two amounts, in minor units (haléře).
    static let oneCrown = 100
    static let forThreeDS = 100_000

    /// The amount picked in the main menu.
    @Published var minorUnits = DemoAmount.oneCrown

    /// The gateway the demo talks to; settable for the tests.
    var environment: DemoEnvironment

    init(environment: DemoEnvironment = DemoConfig.shared.environment) {
        self.environment = environment
    }

    /// Whether the main menu offers 1 000 Kč: on the sandbox only.
    var offersThreeDSAmount: Bool { environment == .sandbox }

    /// What a payment charges: the picked amount on the sandbox, 1 Kč anywhere else.
    var charged: Int { offersThreeDSAmount ? minorUnits : DemoAmount.oneCrown }
}

/// The two amounts as the main menu offers them.
struct PaymentAmountPicker: View {
    @ObservedObject private var amount = DemoAmount.shared

    var body: some View {
        if amount.offersThreeDSAmount {
            picker
        }
    }

    private var picker: some View {
        VStack(spacing: 4) {
            Text("Payment amount")
                .font(.system(size: 12))
                .foregroundStyle(CheckoutTheme.inkMuted)
            Picker("Payment amount", selection: $amount.minorUnits) {
                Text("1 Kč").tag(DemoAmount.oneCrown)
                Text("1 000 Kč (3DS)").tag(DemoAmount.forThreeDS)
            }
            .pickerStyle(.segmented)
        }
    }
}
