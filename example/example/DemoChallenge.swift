//
//  DemoChallenge.swift
//  example
//
//  The 3DS challenge preference every charge of the demo sends. Mirrors `DemoChallenge.kt` in the
//  Android demo.
//

import SwiftUI
import GopaySDK

/// The `challengePreference` every charge of the demo sends, the checkout's and the console's
/// alike. `.auto` by default, as an integration would send it; `.challengePreferred` asks the
/// issuer for a 3DS challenge and `.noChallengePreferred` asks for none. A preference, not an
/// order: the issuer decides. On the sandbox the card and the amount decide (see `DemoAmount`).
/// Kept for the life of the process, like the environment.
@MainActor
final class DemoChallenge: ObservableObject {
    static let shared = DemoChallenge()
    @Published var preference: ChallengePreference = .auto
}

/// The three preferences as the main menu offers them.
struct ChallengePreferencePicker: View {
    @ObservedObject private var challenge = DemoChallenge.shared

    var body: some View {
        VStack(spacing: 4) {
            Text("3DS challenge on charge")
                .font(.system(size: 12))
                .foregroundStyle(CheckoutTheme.inkMuted)
            Picker("3DS challenge on charge", selection: $challenge.preference) {
                Text("Auto").tag(ChallengePreference.auto)
                Text("Challenge").tag(ChallengePreference.challengePreferred)
                Text("No challenge").tag(ChallengePreference.noChallengePreferred)
            }
            .pickerStyle(.segmented)
        }
    }
}
