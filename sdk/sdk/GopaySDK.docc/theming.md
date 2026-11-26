# Theming the Card Form

Style ``PaymentCardForm`` with the same parameter names the GoPay web card form uses.

## Overview

**An untouched form looks like an iOS form**: the system font and colors, a plain bordered field,
sentence-case labels, ordinary spacing. The web card form is a page of its own; this one sits inside
a merchant's screen, so nobody should have to undo an SDK style to make it fit. Theming is fully
available, it is a choice rather than the starting point.

``PaymentCardFormTheme`` is **a subset of the web card form theme (cc-v4)**, carrying its parameter
names so one design decision covers the web, iOS and Android. The subset is the part a native field
can carry: every parameter is a property of the text field itself or of the layout around it, and
the SDK draws nothing of its own.

```swift
// Nothing here is required; each line moves the form one step away from the platform default.
PaymentCardForm(
    theme: PaymentCardFormTheme(
        labelUppercase: true,
        inputBorderRadius: 0,
        inputPaddingHorizontal: 0,
        errorMinHeight: 14
    ),
    validation: .live,
    isValid: $isCardValid
)
```

## Parity with Android

The 28 parameters carry the same names on Android and, with one exception, the same types, and both
SDKs mark an invalid field the same way. Two things differ:

- ``PaymentCardFormTheme/fontFamily`` is a string here and resolves at render, while Android takes
  a typed `FontFamily`. It is the only parameter whose type differs. The string names a font
  family the app registers (`"Inter"`) or the PostScript name of one of its faces
  (`"Inter-Regular"`); either way the label and input weights pick the face.
- The Android SDK adds `helperTextColor` and `helperFontSize` of its own, for a helper line neither
  the web form nor this SDK renders.

The defaults are the platform's, not the web's, so an untouched theme gives a native form on each
channel while the same values give a GoPay-styled one.

A weight is rounded to the nearest hundred here, because `Font.Weight` has nine steps; Android hands
the exact number to a variable font.

On iOS 13 the text inside an input keeps the system colors. ``PaymentCardFormTheme/inputTextColor``
and ``PaymentCardFormTheme/placeholderColor`` reach a `UITextField`, and turning a SwiftUI `Color`
into a `UIColor` needs iOS 14. Everything SwiftUI draws itself, the labels, the border and the
error text, is themed on iOS 13 too.

## What the web has and this SDK does not

Some web keys have no counterpart here.

- The seven `submit*` keys style a button this SDK never draws. You own the submit button and call
  `submitCardForm()`, the same arrangement as the web form's `submitMode: 'external'`.
- `errorHidden` is a parameter of the form rather than of the theme: the default
  `validation: .hidden` renders no inline errors and reports validity through the `isValid` binding.
- `focusGradientStart`, `focusGradientEnd`, `focusRingWidth`, `focusRingColor` and
  `inputBorderCollapse` describe something a browser paints around a field: a gradient, a glow
  outside the frame, one shared line between two neighbours. A native text field has none of them.
- `inputBorderStyle` names a shape rather than a color or a length. `underline` is the web's
  default, and a native text field on neither platform draws one, so honouring it would mean the
  SDK painting the field itself.
- `inputLetterSpacing` would have to override how the field measures itself.
  ``PaymentCardFormTheme/labelLetterSpacing`` stays, because a label is ordinary text.
- `inputLineHeight` pins the height of a field across browser engines. A single-line native field
  has no such problem; ``PaymentCardFormTheme/inputHeight`` is here to set a minimum.

They are simply not parameters of this type, so the compiler says so where you would have set
them.

``PaymentCardFormTheme/placeholderColor`` is worth setting whenever a theme paints the form dark:
unset, it follows the system's light or dark appearance rather than the theme's, so the hint text
can come out dark on a dark field.

## The error and focus states

- valid: ``PaymentCardFormTheme/inputBorderColor``
- invalid: ``PaymentCardFormTheme/inputErrorBorderColor``

The error border only appears while the form draws inline errors, so the default
`validation: .hidden` leaves the border untouched.

Neither platform marks the active field with its frame. A native text field marks focus with the
caret and the keyboard, and any more than that is something the SDK would have to paint itself, so
it does not. There is no theme parameter for it on either.

The border runs inside the field, so raising ``PaymentCardFormTheme/inputBorderWidth`` thickens the
frame inwards and never changes how much room the form takes. It stops at half the field's height,
past which a border would have nothing left to enclose.

## Migrating a 1.x theme

Version 2.0 renamed every parameter and split the composite ones, without aliases. The values carry
over as they are, and 2.0 keeps almost all of the platform defaults 1.x had. One default changed:
``PaymentCardFormTheme/inputBackgroundColor`` is now `.clear` where 1.x filled the inputs with
`Color(.systemBackground)`, so the surface behind the form shows through.

| 1.x | 2.0 |
| --- | --- |
| `textColor` | `labelColor` and `inputTextColor` |
| `backgroundColor` | `inputBackgroundColor` |
| `borderColor` | `inputBorderColor` |
| `focusedBorderColor` | removed — the border no longer changes color on focus |
| `errorColor` | `errorTextColor` |
| `borderWidth` | `inputBorderWidth` |
| `cornerRadius` | `inputBorderRadius` |
| `labelFont` | `labelFontSize` and `labelFontWeight` (and `fontFamily`) |
| `font` | removed — it never reached the inputs; `fontFamily`, `inputFontSize` and `inputFontWeight` style them now |
| `spacing` | `groupSpacing` |
| `textFieldPadding` | `inputPaddingVertical` and `inputPaddingHorizontal` |

``PaymentCardFormTheme/inputHeight`` is the smallest height of the input, with the vertical padding
inside it rather than on top of it. It is a minimum on both platforms, not the fixed height it is
on the web, so a large font scale can still grow the field rather than overflow it.

Eight more keys were carried for part of the 2.0 work and removed with the move to native
rendering: `inputBorderCollapse`, `inputBorderStyle`, `focusRingWidth`, `focusRingColor`,
`focusGradientStart`, `focusGradientEnd`, `inputLetterSpacing` and `inputLineHeight`. Setting one is
a compile error now. ``PaymentCardFormTheme/labelLetterSpacing`` and
``PaymentCardFormTheme/inputHeight`` cover what is left of the last two.

The full parity table, with the iOS and web defaults side by side, is in the README.

## Topics

### Theme

- ``PaymentCardFormTheme``
