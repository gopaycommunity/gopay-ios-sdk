//
//  GopayLocalesTests.swift
//  sdkTests
//
//  Tests for the payment card form locale registry and resolver.
//

import Testing
import Foundation
@testable import sdk

// Serialized because the tests mutate GopayLocales' shared custom/default state and its
// preferredLanguages test hook.
@Suite(.serialized)
struct GopayLocalesTests {

    /// Resets shared registry state so tests don't leak into each other.
    private func reset() {
        GopayLocales.clearCustom()
        GopayLocales.setDefaultLocale(nil)
    }

    /// Runs `body` with the device languages pinned to `languages`. resolve() falls through to the
    /// device language before Czech, so the ambient language would make it environment-dependent
    /// (a CI simulator runs in English).
    private func withSystemLanguages(_ languages: [String], _ body: () -> Void) {
        let original = GopayLocales.preferredLanguages
        GopayLocales.preferredLanguages = { languages }
        defer { GopayLocales.preferredLanguages = original }
        body()
    }

    /// Runs `body` with the device language pinned to Japanese, which has no built-in locale.
    private func withUnknownSystemLanguage(_ body: () -> Void) {
        withSystemLanguages(["ja"], body)
    }

    @Test func resolve_knownCode_returnsThatLocale() {
        reset()
        #expect(GopayLocales.resolve("de") == GopayLocales.de)
        #expect(GopayLocales.resolve("cs") == GopayLocales.cs)
    }

    @Test func resolve_codeIsCaseAndRegionInsensitive() {
        reset()
        #expect(GopayLocales.resolve("DE") == GopayLocales.de)
        #expect(GopayLocales.resolve("de-DE") == GopayLocales.de)
        #expect(GopayLocales.resolve("de_AT") == GopayLocales.de)
    }

    @Test func resolve_unknownCode_fallsBackToCzech() {
        reset()
        withUnknownSystemLanguage {
            #expect(GopayLocales.resolve("xx") == GopayLocales.cs)
        }
    }

    @Test func resolve_nilPreferred_usesSdkDefaultWhenSet() {
        reset()
        GopayLocales.setDefaultLocale("fr")
        #expect(GopayLocales.resolve(nil) == GopayLocales.fr)
        reset()
    }

    @Test func resolve_noPreferredNoDefault_usesSystemLanguageWhenKnown() {
        reset()
        withSystemLanguages(["de-AT"]) {
            #expect(GopayLocales.resolve(nil) == GopayLocales.de)
        }
    }

    @Test func resolve_unknownSystemLanguage_fallsBackToCzech() {
        reset()
        withUnknownSystemLanguage {
            #expect(GopayLocales.resolve(nil) == GopayLocales.cs)
        }
    }

    @Test func resolve_explicitPreferred_beatsSdkDefault() {
        reset()
        GopayLocales.setDefaultLocale("fr")
        #expect(GopayLocales.resolve("it") == GopayLocales.it)
        reset()
    }

    @Test func register_customLocale_isResolvable() {
        reset()
        var custom = GopayLocales.en
        custom.panLabel = "Custom PAN"
        GopayLocales.register("xx", strings: custom)
        #expect(GopayLocales.resolve("xx") == custom)
        reset()
    }

    @Test func register_customLocale_overridesBuiltInOfSameCode() {
        reset()
        var overridden = GopayLocales.de
        overridden.panLabel = "Overridden"
        GopayLocales.register("de", strings: overridden)
        #expect(GopayLocales.resolve("de").panLabel == "Overridden")
        reset()
    }

    @Test func registerAll_registersEveryEntry() {
        reset()
        var xx = GopayLocales.en; xx.panLabel = "XX"
        var yy = GopayLocales.en; yy.panLabel = "YY"
        GopayLocales.registerAll(["xx": xx, "yy": yy])
        #expect(GopayLocales.resolve("xx").panLabel == "XX")
        #expect(GopayLocales.resolve("yy").panLabel == "YY")
        reset()
    }

    @Test func clearCustom_removesCustomButKeepsBuiltIns() {
        reset()
        withUnknownSystemLanguage {
            GopayLocales.register("xx", strings: GopayLocales.en)
            GopayLocales.clearCustom()
            #expect(GopayLocales.resolve("xx") == GopayLocales.cs) // custom gone -> fallback
            #expect(GopayLocales.resolve("de") == GopayLocales.de) // built-in intact
        }
    }

    /// What each `initialize` does with its config's `customLocales` (GPMOB-177): the codes of
    /// the previous config go, the new ones come, an empty map leaves none. The Android SDK runs
    /// the same cases.
    @Test func configuredLocalesReplaceThoseOfThePreviousConfig() {
        reset()
        defer { reset() }
        withUnknownSystemLanguage {
            var xx = GopayLocales.en; xx.panLabel = "XX"
            var yy = GopayLocales.en; yy.panLabel = "YY"
            GopayLocales.replaceConfigured(["xx": xx, "en": yy])
            #expect(GopayLocales.resolve("xx").panLabel == "XX")
            #expect(GopayLocales.resolve("en").panLabel == "YY")

            GopayLocales.replaceConfigured(["yy": yy])
            #expect(GopayLocales.resolve("xx") == GopayLocales.cs, "xx is gone")
            #expect(GopayLocales.resolve("en") == GopayLocales.en, "en is the built-in again")
            #expect(GopayLocales.resolve("yy").panLabel == "YY")

            GopayLocales.replaceConfigured([:])
            #expect(GopayLocales.resolve("yy") == GopayLocales.cs)
            #expect(GopayLocales.availableCodes() == GopayLocales.builtIn.keys.sorted())
        }
    }

    /// A locale registered by hand stays across `initialize`, until a config takes its code;
    /// registering it by hand again takes it back.
    @Test func aLocaleRegisteredByHandStaysUntilAConfigTakesItsCode() {
        reset()
        defer { reset() }
        withUnknownSystemLanguage {
            var manual = GopayLocales.en; manual.panLabel = "Manual"
            var configured = GopayLocales.en; configured.panLabel = "Configured"
            GopayLocales.register("xx", strings: manual)
            GopayLocales.registerAll(["zz": manual])
            GopayLocales.replaceConfigured([:])
            #expect(GopayLocales.resolve("xx").panLabel == "Manual")
            #expect(GopayLocales.resolve("zz").panLabel == "Manual")

            GopayLocales.replaceConfigured(["xx": configured])
            #expect(GopayLocales.resolve("xx").panLabel == "Configured")
            GopayLocales.replaceConfigured([:])
            #expect(GopayLocales.resolve("xx") == GopayLocales.cs, "the config owned xx and took it with it")
            #expect(GopayLocales.resolve("zz").panLabel == "Manual")

            GopayLocales.replaceConfigured(["xx": configured])
            GopayLocales.register("xx", strings: manual)
            GopayLocales.replaceConfigured([:])
            #expect(GopayLocales.resolve("xx").panLabel == "Manual", "registered by hand again")
        }
    }

    /// `clearCustom()` forgets what the configs registered too: the next config removes nothing
    /// registered after it.
    @Test func clearCustomForgetsTheConfiguredCodes() {
        reset()
        defer { reset() }
        withUnknownSystemLanguage {
            GopayLocales.replaceConfigured(["xx": GopayLocales.en])
            GopayLocales.clearCustom()
            GopayLocales.register("xx", strings: GopayLocales.de)
            GopayLocales.replaceConfigured([:])
            #expect(GopayLocales.resolve("xx") == GopayLocales.de)
        }
    }

    @Test func availableCodes_includesCustomAndBuiltIns() {
        reset()
        GopayLocales.register("xx", strings: GopayLocales.en)
        let codes = GopayLocales.availableCodes()
        #expect(codes.contains("xx"))
        #expect(codes.contains("cs"))
        #expect(codes == codes.sorted())
        reset()
    }

    @Test func builtIn_containsExpectedTwentyLocales() {
        let expected: Set<String> = [
            "bg", "cs", "de", "en", "es", "et", "fr", "hr", "hu", "it",
            "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "uk"
        ]
        #expect(Set(GopayLocales.builtIn.keys) == expected)
    }

    @Test func builtIn_everyLocaleHasAllFieldsNonEmpty() {
        for (code, s) in GopayLocales.builtIn {
            let fields = [
                s.panLabel, s.panPlaceholder, s.expLabel, s.expPlaceholder,
                s.cvvLabel, s.cvvPlaceholder, s.pay, s.panErrorPattern,
                s.expErrorPattern, s.cvvErrorPattern, s.patternErrorMessage,
                s.requiredErrorMessage, s.screenCaptureNotice
            ]
            for value in fields {
                #expect(!value.trimmingCharacters(in: .whitespaces).isEmpty,
                        "Locale '\(code)' has an empty field")
            }
        }
    }

    /// The labels the customer reads first, in every built-in language, word for word. The same
    /// table is in the Android SDK's `GopayLocalesTest`, so a text changed on one platform fails
    /// here until both carry it. The other fields are checked only for being there.
    @Test func builtIn_keyLabelsReadAsTheyDoOnAndroid() {
        let expected: [String: [String]] = [
            "bg": ["Номер на картата", "Валидност", "CVV", "Плати"],
            "cs": ["Číslo karty", "Platnost", "CVV", "Zaplatit"],
            "de": ["Kartennummer", "Gültigkeit", "CVV", "Bezahlen"],
            "en": ["Card number", "Expiration date", "CVV", "Pay"],
            "es": ["Número de Tarjeta", "Fecha de vencimiento", "CVV", "Pagar"],
            "et": ["Kaardi number", "Aegumiskuupäev", "CVV", "Maksa"],
            "fr": ["Numéro de carte", "Validité", "CVV", "Payer"],
            "hr": ["Broj kartice", "Važenje", "CVV", "Plati"],
            "hu": ["Kártyaszám", "Érvényesség", "CVV", "Fizet"],
            "it": ["Numero di carta", "Validità", "CVV", "Paga"],
            "lt": ["Kortelės numeris", "Galiojimo data", "CVV", "Moketi"],
            "lv": ["Kartes numurs", "Derīguma termiņš", "CVV", "Maksāt"],
            "nl": ["Kaartnummer", "Vervaldatum", "CVV", "Betalen"],
            "pl": ["Numer karty", "Ważność", "CVV", "Zapłać"],
            "pt": ["Número do cartão", "Data de validade", "CVV", "Pagar"],
            "ro": ["Numărul cardului", "Valabilitate", "CVV", "Plătește"],
            "ru": ["Номер карты", "Срок действия", "CVV", "Оплатить"],
            "sk": ["Číslo karty", "Platnosť", "CVV", "Zaplatiť"],
            "sl": ["Številka kartice", "Veljavnost", "CVV", "Plačaj"],
            "uk": ["Номер картки", "Термін дії", "CVV", "Сплатити"],
        ]
        #expect(Set(expected.keys) == Set(GopayLocales.builtIn.keys))
        for (code, labels) in expected {
            let s = GopayLocales.builtIn[code]
            #expect([s?.panLabel, s?.expLabel, s?.cvvLabel, s?.pay] == labels, "Locale '\(code)'")
        }
    }

    @Test func defaultLocaleConstant_hasBuiltInEntry() {
        #expect(GopayLocales.defaultLocale == "cs")
        #expect(GopayLocales.builtIn[GopayLocales.defaultLocale] != nil)
    }
}
