import SwiftUI
import UIKit

extension UIColor {
    /// `UIColor(Color)` needs iOS 14; this SDK targets iOS 13, so older OSes fall back to `.label`.
    static func from(_ color: Color, fallback: UIColor = .label) -> UIColor {
        if #available(iOS 14.0, *) {
            return UIColor(color)
        }
        return fallback
    }
}

/// Formats a digits-only string for display (spacing, separators) and
/// sanitizes digits as they're typed (e.g. rejecting an invalid month).
///
/// SwiftUI's `TextField` binding has no way to control the cursor position,
/// so formatting inside a `Binding` `set` closure (mutating the bound string)
/// always causes the caret to jump. `FormattedTextField` avoids that by
/// driving a `UITextField` directly and repositioning the caret itself.
struct CardTextFormatter {
    let maxDigits: Int
    /// The digits the field keeps from its proposed text, before they are capped at `maxDigits`:
    /// `0` to `9` only, in every field (see ``isCardDigit(_:)``).
    var digits: (String) -> String = { $0.filter(isCardDigit) }
    /// Whether the field keeps a character as a digit; what ``digits`` filters by, read on its
    /// own to place the caret.
    var isDigit: (Character) -> Bool = isCardDigit
    var sanitize: (String) -> String = { $0 }
    let format: (String) -> String

    /// The card number keeps the digits `0` to `9` only. A digit of another script, an
    /// Arabic-Indic or a full-width one for instance, is a number to `Character.isNumber` and to
    /// the Luhn check, but not to the gateway, so the field drops it like any other character.
    /// The Android form keeps the same digits.
    static let cardNumber = CardTextFormatter(
        maxDigits: 16,
        digits: { $0.filter(isCardDigit) },
        isDigit: isCardDigit
    ) { digits in
        stride(from: 0, to: digits.count, by: 4).map { start -> String in
            let from = digits.index(digits.startIndex, offsetBy: start)
            let to = digits.index(from, offsetBy: min(4, digits.count - start))
            return String(digits[from..<to])
        }.joined(separator: " ")
    }

    /// `0` to `9`, the only characters a card number, an expiration and a CVV are made of. The
    /// expiration and the CVV keep the same digits as the card number since 3.2, as on Android.
    static func isCardDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    static let expiration = CardTextFormatter(
        maxDigits: 4,
        digits: expirationDigits,
        sanitize: { digits in
            if digits.count <= 2 {
                if let month = Int(digits), month > 12 {
                    return String(digits.prefix(1))
                }
                return digits
            } else {
                let monthString = String(digits.prefix(2))
                if let month = Int(monthString), month >= 1 && month <= 12 {
                    return digits
                }
                return String(digits.prefix(1))
            }
        },
        format: { digits in
            guard digits.count >= 2 else { return digits }
            let splitIndex = digits.index(digits.startIndex, offsetBy: 2)
            return "\(digits[..<splitIndex])/\(digits[splitIndex...])"
        }
    )

    static let cvv = CardTextFormatter(maxDigits: 3) { $0 }

    /// The month and two-digit year in an expiration typed, pasted or autofilled.
    ///
    /// Autofill and pasting hand over the whole date at once, often with a four-digit year
    /// (`12/2027`, `122027`). Capped at four digits as typed input is, that would read `12/20`, a
    /// card that has expired. A month and a four-digit year around a separator, or six digits
    /// without one, become the month and the last two digits of the year; anything else keeps its
    /// digits as before.
    static func expirationDigits(_ text: String) -> String {
        let groups = text.split(whereSeparator: { !isCardDigit($0) }).map(String.init)
        if groups.count == 2, (1...2).contains(groups[0].count), groups[1].count == 4 {
            let month = groups[0].count == 1 ? "0" + groups[0] : groups[0]
            return month + groups[1].suffix(2)
        }
        let digits = text.filter(isCardDigit)
        if groups.count == 1, digits.count == 6 {
            return String(digits.prefix(2) + digits.suffix(2))
        }
        return digits
    }
}

/// A `UITextField`-backed field that formats digits-only input in real time
/// (card number grouping, expiration slash) while keeping the cursor in the
/// right place - something a plain SwiftUI `TextField` cannot do.
struct FormattedTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var digits: String
    let formatter: CardTextFormatter
    var font: UIFont = .preferredFont(forTextStyle: .body)
    var textColor: UIColor = .label
    /// Color of the placeholder text. `nil` uses the system placeholder color, which is what an
    /// untouched field shows; a theme that paints its own background sets this too.
    var placeholderColor: UIColor? = nil
    /// Name announced for this field when the form draws no visible label.
    var accessibilityLabel: String? = nil
    var textContentType: UITextContentType? = nil
    var isSecure: Bool = false
    /// While `true` the field gives the keyboard up and does not take it again, whatever
    /// `isFocused` says. The card form sets it while the screen is captured, when its cover hides
    /// the field but would not hide the keyboard.
    var refusesInput: Bool = false
    /// Asked on every edit: while it answers `true` the field refuses the edit, typed, pasted or
    /// autofilled, and keeps the focus and the keyboard. The card form answers it from the SDK
    /// while a submit for the form runs, so the card the JWE is made from is the card on screen.
    var isReadOnly: () -> Bool = { false }
    /// Whether this field should currently hold the keyboard focus. Setting this from the
    /// host view (e.g. after the previous field fills with a valid value) moves focus here;
    /// `onFocusChange` reports back when focus changes for other reasons (the user tapping in).
    var isFocused: Bool = false
    /// Whether another field of the form takes the focus this field is giving up. The field then
    /// does not resign on its own: the other field's `becomeFirstResponder()` moves the focus in
    /// one step, so the keyboard stays up and a `.medium` sheet keeps its height.
    var handsFocusToAnotherField: Bool = false
    var onFocusChange: (Bool) -> Void = { _ in }
    /// Called right after `onFocusChange(false)` with a check that answers, whenever it is asked,
    /// whether the field is still on a screen the user is looking at: in a window, that window
    /// key, the app active, and its screen not on its way out. A field resigned because its screen
    /// went away, or the app did, is not a field the user left.
    var onLeave: (_ isOnActiveScreen: @escaping () -> Bool) -> Void = { _ in
        // Nobody listens by default; only the card form reports a field the user left.
    }

    func makeUIView(context: Context) -> UITextField {
        let textField = UITextField()
        textField.delegate = context.coordinator
        textField.keyboardType = .numberPad
        textField.isSecureTextEntry = isSecure
        textField.autocorrectionType = .no
        textField.spellCheckingType = .no
        // The form resolves the font for the text size in the environment and hands a new one
        // down on every render, so UIKit must not rescale it a second time against the device's
        // own setting; that would undo a size a preview, a test or a host had overridden.
        textField.adjustsFontForContentSizeCategory = false
        textField.addTarget(context.coordinator, action: #selector(Coordinator.editingBegan), for: .editingDidBegin)
        textField.addTarget(context.coordinator, action: #selector(Coordinator.editingEnded(_:)), for: .editingDidEnd)
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // The placeholder is as wide as the field's intrinsic width. Under a large Dynamic Type
        // size it would otherwise push the whole form past the edge of the screen; the field can
        // always be narrower than its placeholder and scroll instead.
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textField
    }

    func updateUIView(_ textField: UITextField, context: Context) {
        context.coordinator.parent = self
        textField.font = font
        textField.textColor = textColor
        textField.textContentType = textContentType
        textField.accessibilityLabel = accessibilityLabel

        // The placeholder carries the input font too, the way the web form's placeholder inherits
        // it; the themed color is the only difference.
        textField.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.font: font, .foregroundColor: placeholderColor ?? .placeholderText]
        )

        let formatted = formatter.format(digits)
        if textField.text != formatted {
            textField.text = formatted
        }

        // Deferred to the next run loop turn: becomeFirstResponder()/resignFirstResponder() fire
        // editingDidBegin/editingDidEnd synchronously, which write @State via onFocusChange. Doing
        // that while still inside this SwiftUI view update triggers "Modifying state during view
        // update, this will cause undefined behavior".
        if (isFocused && !refusesInput) != textField.isFirstResponder {
            let coordinator = context.coordinator
            DispatchQueue.main.async { [weak textField, weak coordinator] in
                guard let textField, let coordinator else { return }
                Self.settleFocus(of: textField, coordinator: coordinator, afterHandover: false)
            }
        }
    }

    /// Brings the field's first responder status in line with what the form says. A field giving
    /// the focus up to another field of the form waits one more turn before it resigns: the other
    /// field's own turn, queued in the same view update, has taken the focus by then, and this
    /// field has nothing left to resign. Only when that did not happen does it resign after all.
    private static func settleFocus(of textField: UITextField, coordinator: Coordinator, afterHandover: Bool) {
        let parent = coordinator.parent
        let shouldBeFocused = parent.isFocused && !parent.refusesInput
        if shouldBeFocused, !textField.isFirstResponder {
            textField.becomeFirstResponder()
        } else if !shouldBeFocused, textField.isFirstResponder {
            if parent.handsFocusToAnotherField, !afterHandover {
                DispatchQueue.main.async { [weak textField, weak coordinator] in
                    guard let textField, let coordinator else { return }
                    settleFocus(of: textField, coordinator: coordinator, afterHandover: true)
                }
            } else {
                textField.resignFirstResponder()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: FormattedTextField
        init(_ parent: FormattedTextField) { self.parent = parent }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            guard !parent.isReadOnly() else { return false }
            let currentText = textField.text ?? ""
            guard var editedRange = Range(range, in: currentText) else { return false }

            // Backspacing over an inserted separator should also remove the
            // adjacent digit, otherwise the field appears stuck.
            if string.isEmpty, !editedRange.isEmpty,
               currentText[editedRange].allSatisfy({ !$0.isNumber }),
               editedRange.lowerBound > currentText.startIndex {
                let newLowerBound = currentText.index(before: editedRange.lowerBound)
                editedRange = newLowerBound..<editedRange.upperBound
            }

            let proposedText = currentText.replacingCharacters(in: editedRange, with: string)
            let caretOffset = currentText.distance(from: currentText.startIndex, to: editedRange.lowerBound) + string.count
            let formatter = parent.formatter
            let digitsBeforeCaret = proposedText.prefix(caretOffset).filter(formatter.isDigit).count

            let cappedDigits = String(formatter.digits(proposedText).prefix(formatter.maxDigits))
            let newDigits = formatter.sanitize(cappedDigits)
            let formatted = formatter.format(newDigits)

            textField.text = formatted
            parent.digits = newDigits

            let caretDigit = min(digitsBeforeCaret, newDigits.count)
            let offset = Self.offset(afterDigit: caretDigit, in: formatted)
            Self.placeCaret(in: textField, at: offset)
            // A paste moves the caret once more after this returns, by the length of what was
            // pasted counted in the text as it was, which leaves it behind the 13th digit of a
            // pasted card number once the spaces are in. Placed again on the next turn, unless
            // the text has changed since.
            DispatchQueue.main.async { [weak textField] in
                guard let textField, textField.text == formatted else { return }
                Self.placeCaret(in: textField, at: offset)
            }
            return false
        }

        private static func placeCaret(in textField: UITextField, at offset: Int) {
            guard let position = textField.position(from: textField.beginningOfDocument, offset: offset) else { return }
            textField.selectedTextRange = textField.textRange(from: position, to: position)
        }

        /// Index in `formatted` just after the Nth digit, skipping separators.
        private static func offset(afterDigit n: Int, in formatted: String) -> Int {
            guard n > 0 else { return 0 }
            var seen = 0
            for (index, character) in formatted.enumerated() where character.isNumber {
                seen += 1
                if seen == n { return index + 1 }
            }
            return formatted.count
        }

        func textFieldShouldBeginEditing(_: UITextField) -> Bool {
            !parent.refusesInput
        }

        @objc func editingBegan() { parent.onFocusChange(true) }
        @objc func editingEnded(_ textField: UITextField) {
            parent.onFocusChange(false)
            parent.onLeave { [weak textField] in FormattedTextField.isOnActiveScreen(textField) }
        }
    }

    /// In a window, that window key, the app active, and no view controller holding the view on
    /// its way out. A sheet shares the window it is presented in, so its going away shows only on
    /// the view controllers: being dismissed, or being popped off a navigation stack.
    static func isOnActiveScreen(_ view: UIView?) -> Bool {
        guard let window = view?.window, window.isKeyWindow,
              UIApplication.shared.applicationState == .active
        else { return false }
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let controller = next as? UIViewController,
               controller.isBeingDismissed || controller.isMovingFromParent {
                return false
            }
            responder = next
        }
        return true
    }
}
