//
//  CardDetailsPanel.swift
//  example
//
//  The console's "Card details (BIN lookup)": what `submitCardFormWithMetadata` found out about
//  the card in the form, laid out to be read at a glance, whether the card is corporate first.
//  The Android demo shows the same panel with the same rows and texts.
//

import SwiftUI
import GopaySDK

/// The rows of the panel, apart from how they are drawn, so a test can read them.
enum CardDetailsText {

    struct Row: Equatable {
        let label: String
        let value: String
    }

    static let title = "Card details"
    static let noMetadata = "No metadata: the gateway does not know this card, or the lookup did not answer."
    /// What a field the gateway did not send shows.
    static let missing = "—"

    /// The corporate row, the one the panel stresses.
    static func corporate(_ metadata: CardMetadata) -> Row {
        Row(label: "Corporate card", value: metadata.corporate ? "YES" : "NO")
    }

    /// The other rows in the panel's order, in the gateway's spelling for the scheme and the
    /// service type, as the console line prints them.
    static func details(_ metadata: CardMetadata) -> [Row] {
        [
            Row(label: "Scheme", value: metadata.scheme.rawValue),
            Row(label: "Brand", value: metadata.brand ?? missing),
            Row(label: "Service type", value: metadata.serviceType?.rawValue ?? missing),
            Row(label: "Issuer", value: metadata.issuer ?? missing),
            Row(label: "Issuer country", value: metadata.issuerCountry ?? missing),
        ]
    }
}

/// The panel under the button: the metadata of the last lookup, or that there was none.
struct CardDetailsPanel: View {
    /// `nil` when the gateway sent no metadata.
    let metadata: CardMetadata?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CardDetailsText.title)
                .font(.headline)
            if let metadata {
                let corporate = CardDetailsText.corporate(metadata)
                row(corporate)
                    .font(.body.weight(.bold))
                    .foregroundStyle(metadata.corporate ? CheckoutTheme.warning : CheckoutTheme.ink)
                    .padding(8)
                    .background(
                        (metadata.corporate ? CheckoutTheme.warning : CheckoutTheme.inkMuted).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                ForEach(CardDetailsText.details(metadata), id: \.label) { detail in
                    row(detail).font(.callout)
                }
            } else {
                Text(CardDetailsText.noMetadata)
                    .font(.callout)
                    .foregroundStyle(CheckoutTheme.inkMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
        .accessibilityElement(children: .combine)
    }

    private func row(_ row: CardDetailsText.Row) -> some View {
        HStack {
            Text(row.label)
            Spacer()
            Text(row.value).multilineTextAlignment(.trailing)
        }
    }
}
