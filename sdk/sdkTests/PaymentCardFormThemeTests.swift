//
//  PaymentCardFormThemeTests.swift
//  sdkTests
//
//  Pins the public shape of PaymentCardFormTheme: the defaults, the CSS font weight mapping and
//  the fonts and border colours it resolves.
//

import Testing
import SwiftUI
import UIKit
@testable import sdk

struct PaymentCardFormThemeTests {

    // MARK: - Defaults

    /// An untouched form is an iOS form: system type, a plain bordered field, no uppercasing and
    /// no reserved error line. The web look is values a host passes in, not the starting point.
    @Test func anUntouchedThemeIsThePlatformsOwnAppearance() {
        let theme = PaymentCardFormTheme()

        #expect(theme.fontFamily == nil)
        #expect(theme.labelFontSize == 12)
        #expect(theme.labelFontWeight == 400)
        #expect(theme.labelLineHeight == nil)
        #expect(theme.labelUppercase == false)
        #expect(theme.labelLetterSpacing == nil)
        #expect(theme.labelHidden == false)
        #expect(theme.inputFontSize == 17)
        #expect(theme.inputFontWeight == nil)
        #expect(theme.inputHeight == nil)
        #expect(theme.inputBorderWidth == 1)
        #expect(theme.inputPaddingVertical == 12)
        #expect(theme.inputPaddingHorizontal == 12)
        #expect(theme.inputBorderRadius == 5)
        #expect(theme.errorFontSize == 12)
        #expect(theme.errorMinHeight == 0)
        #expect(theme.errorSpacing == nil)
        #expect(theme.groupSpacing == 16)
        #expect(theme.fieldSpacing == 4)
        #expect(theme.formPadding == 0)
    }

    @Test("the default colors follow the system palette")
    func theDefaultColorsFollowTheSystemPalette() {
        let theme = PaymentCardFormTheme()

        #expect(theme.labelColor == .primary)
        #expect(theme.inputTextColor == .primary)
        #expect(theme.inputBorderColor == Color(.separator))
        #expect(theme.inputBackgroundColor == .clear, "the host's own background shows through")
        #expect(theme.inputErrorBorderColor == .red)
        #expect(theme.errorTextColor == .red)
        #expect(theme.formBackgroundColor == .clear)
        #expect(theme.placeholderColor == nil)
    }

    // MARK: - Font weights

    @Test func fontWeightMapsTheWholeCssScale() {
        #expect(PaymentCardFormTheme.uiFontWeight(100) == .ultraLight)
        #expect(PaymentCardFormTheme.uiFontWeight(200) == .thin)
        #expect(PaymentCardFormTheme.uiFontWeight(300) == .light)
        #expect(PaymentCardFormTheme.uiFontWeight(400) == .regular)
        #expect(PaymentCardFormTheme.uiFontWeight(500) == .medium)
        #expect(PaymentCardFormTheme.uiFontWeight(600) == .semibold)
        #expect(PaymentCardFormTheme.uiFontWeight(700) == .bold)
        #expect(PaymentCardFormTheme.uiFontWeight(800) == .heavy)
        #expect(PaymentCardFormTheme.uiFontWeight(900) == .black)
    }

    @Test func fontWeightRoundsInBetweenValuesAndClampsOutOfRange() {
        #expect(PaymentCardFormTheme.uiFontWeight(449) == .regular)
        #expect(PaymentCardFormTheme.uiFontWeight(451) == .medium)
        #expect(PaymentCardFormTheme.uiFontWeight(0) == .ultraLight)
        #expect(PaymentCardFormTheme.uiFontWeight(-100) == .ultraLight)
        #expect(PaymentCardFormTheme.uiFontWeight(5000) == .black)
    }

    // MARK: - Border state

    @Test("borderColor: a resting field uses the border color")
    func borderColorRestingFieldUsesTheBorderColor() {
        var theme = PaymentCardFormTheme()
        theme.inputBorderColor = .gray

        #expect(theme.borderColor(hasError: false) == .gray)
    }

    @Test("borderColor: an invalid field uses the error color")
    func borderColorInvalidFieldUsesTheErrorColor() {
        var theme = PaymentCardFormTheme()
        theme.inputErrorBorderColor = .orange

        #expect(theme.borderColor(hasError: true) == .orange)
    }

    @Test func errorSpacingFallsBackToFieldSpacing() {
        var theme = PaymentCardFormTheme()
        theme.fieldSpacing = 6

        #expect(theme.resolvedErrorSpacing == 6)

        theme.errorSpacing = 3
        #expect(theme.resolvedErrorSpacing == 3)
    }

    // MARK: - Resolved fonts

    @Test func inputFontFollowsTheThemedSizeAndWeight() {
        var theme = PaymentCardFormTheme()
        theme.inputFontSize = 14
        theme.inputFontWeight = 600

        let font = theme.inputUIFont(for: .large)
        let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]

        #expect(font.pointSize == 14)
        #expect(traits?[.weight] as? CGFloat == UIFont.Weight.semibold.rawValue)
    }

    /// Resolved for the same category the theme font asks for: `preferredFont` without a trait
    /// collection follows whatever text size the host device is set to, which would make the
    /// comparison depend on the machine the tests run on.
    private static let atLargeTextSize = UITraitCollection(preferredContentSizeCategory: .large)

    @Test func inputFontDefaultMatchesTheBodyTextStyle() {
        #expect(PaymentCardFormTheme().inputUIFont(for: .large).pointSize
            == UIFont.preferredFont(forTextStyle: .body, compatibleWith: Self.atLargeTextSize).pointSize)
    }

    @Test func labelFontDefaultMatchesTheCaptionTextStyle() {
        #expect(PaymentCardFormTheme().labelUIFont(for: .large).pointSize
            == UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: Self.atLargeTextSize).pointSize)
    }

    @Test func fontFamilyPicksTheBoldFaceForHeavyWeightsAndTheRegularOneOtherwise() {
        var theme = PaymentCardFormTheme()
        theme.fontFamily = "Georgia"

        theme.labelFontWeight = 800
        let bold = theme.labelUIFont(for: .large)
        #expect(bold.familyName == "Georgia")
        #expect(bold.fontDescriptor.symbolicTraits.contains(.traitBold))

        theme.labelFontWeight = 400
        let regular = theme.labelUIFont(for: .large)
        #expect(regular.familyName == "Georgia")
        #expect(!regular.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    @Test func fontFamilyFallsBackToTheSystemFontWhenTheAppHasNotRegisteredIt() {
        var theme = PaymentCardFormTheme()
        theme.fontFamily = "NoSuchFontIsRegistered"

        #expect(theme.inputUIFont(for: .large).familyName == UIFont.systemFont(ofSize: 17).familyName)
    }

    @Test func fontFamilyUsesARegisteredFont() {
        var theme = PaymentCardFormTheme()
        theme.fontFamily = "Georgia"

        #expect(theme.inputUIFont(for: .large).familyName == "Georgia")
    }

    /// R9: a family name works as a PostScript name does, in any letter case, as the Android
    /// theme takes a family. A bundled font has no face named like its family, which is what the
    /// stand-in lookup plays: it knows faces by PostScript name only. Fails while only a face
    /// name is looked up.
    @Test func fontFamilyFindsAFamilyThatNamesNoFace() {
        let georgia = UIFont(name: "Georgia", size: 17)
        func family(_ name: String) -> String? {
            PaymentCardFormTheme.registeredFamily(
                name,
                face: { name, _ in name == "Inter-Regular" ? georgia : nil },
                families: { ["Inter", "Georgia"] }
            )
        }
        #expect(family("Inter") == "Inter")
        #expect(family("inter") == "Inter")
        #expect(family("Inter-Regular") == "Georgia", "a face name gives the face's family")
        #expect(family("NoSuchFont") == nil)
    }

    /// V8: a name is looked up once, an unknown one included, until the registered fonts change.
    /// Fails without the cache: every call looks the name up again.
    @Test func theFamilyOfANameIsLookedUpOnceUntilTheFontsChange() {
        var lookups: [String] = []
        let cache = RegisteredFamilies(lookUp: { name in
            lookups.append(name)
            return name == "Inter" ? "Inter" : nil
        })

        #expect(cache.family(named: "Inter") == "Inter")
        #expect(cache.family(named: "Inter") == "Inter")
        #expect(cache.family(named: "Unknown") == nil)
        #expect(cache.family(named: "Unknown") == nil)
        #expect(lookups == ["Inter", "Unknown"])

        cache.forget()
        #expect(cache.family(named: "Unknown") == nil)
        #expect(lookups == ["Inter", "Unknown", "Unknown"])
    }

    /// A font registered while a name is being looked up: the "not found" from before the
    /// registration is not kept, so the next render finds the font. Fails while the lookup stores
    /// whatever it found.
    @Test func aLookupOvertakenByARegistrationIsNotKept() {
        var registered = false
        var cache: RegisteredFamilies!
        cache = RegisteredFamilies(lookUp: { name in
            let found = registered ? name : nil
            if !registered {
                // The app registers the font while this lookup runs, as expo-font does.
                registered = true
                cache.forget()
            }
            return found
        })

        #expect(cache.family(named: "Inter") == nil, "looked up before the font was there")
        #expect(cache.family(named: "Inter") == "Inter", "found once it is")
    }

    /// The shared cache forgets on the system's notification that the registered fonts changed.
    @Test func theSharedCacheForgetsWhenTheFontsChange() {
        let cache = RegisteredFamilies.shared
        cache.forget()
        #expect(cache.family(named: "Avenir Next") == "Avenir Next")
        NotificationCenter.default.post(
            name: kCTFontManagerRegisteredFontsChangedNotification as NSNotification.Name, object: nil
        )
        #expect(cache.family(named: "Avenir Next") == "Avenir Next")
    }

    /// With the system fonts: a family in any letter case picks its faces by weight.
    @Test func fontFamilyTakesTheNameOfAFamilyWithTheFaceByWeight() {
        var theme = PaymentCardFormTheme()
        for name in ["Avenir Next", "avenir next", "AvenirNext-Regular"] {
            theme.fontFamily = name
            theme.labelFontWeight = 700
            let bold = theme.labelUIFont(for: .large)
            #expect(bold.familyName == "Avenir Next", "\(name)")
            #expect(bold.fontDescriptor.symbolicTraits.contains(.traitBold), "\(name)")
            theme.labelFontWeight = 400
            let regular = theme.labelUIFont(for: .large)
            #expect(regular.familyName == "Avenir Next", "\(name)")
            #expect(!regular.fontDescriptor.symbolicTraits.contains(.traitBold), "\(name)")
        }
    }

    @Test func errorFontUsesTheThemedErrorSize() {
        var theme = PaymentCardFormTheme()
        theme.errorFontSize = 11

        #expect(theme.errorUIFont(for: .large).pointSize == 11)
    }

    @Test func scaledCaptionLengthIsTheIdentityAtTheDefaultCategory() {
        #expect(PaymentCardFormTheme().scaledCaptionLength(14, for: .large) == 14)
    }

    @Test func errorReserveHoldsAtLeastOneLineOfTheErrorFont() {
        var theme = PaymentCardFormTheme()
        theme.errorFontSize = 20
        theme.errorMinHeight = 4
        // A whole rendered line, not the point size that names it, or the message still pushes
        // the form down when it appears.
        #expect(theme.reservedErrorHeight(for: .large) >= theme.errorUIFont(for: .large).lineHeight)

        theme.errorMinHeight = 40
        #expect(theme.reservedErrorHeight(for: .large) >= 40)

        theme.errorMinHeight = 0
        #expect(theme.reservedErrorHeight(for: .large) == 0, "no reserve means no slot")
    }
}
