# Sasu

Sasu is an iOS translation app for screenshots and selected text. It can analyze a screenshot from Shortcuts, summarize what is on screen, and translate the meaningful visible text. It also includes a lightweight keyboard extension for translating selected text in place.

Sasu supports Sasu Private Cloud (the default), OpenAI, and Claude Opus 5.5 as AI backends. Sasu Private Cloud seals requests on the iPhone for an enclave run by Tinfoil and is private and free with a daily limit; OpenAI and Claude use your own API key. Sasu asks in the app before it sends what you translate to any of them.

## Build And Run

1. Open `Sasu.xcodeproj` in Xcode.
2. Set signing for both the `Sasu` app and `SasuKeyboard` extension targets.
3. Build and run the `Sasu` app on an iPhone or simulator.
4. In Sasu, choose an AI backend in Setup.
5. For screenshot translation, tap Add the Shortcut in Setup and choose it for the Action Button. It takes a screenshot and passes it to `Analyze Image with Sasu`.
6. For selected-text translation, enable `Sasu Keyboard` from Settings > General > Keyboard > Keyboards > Add New Keyboard.

Full Access lets the keyboard extension use your selected AI backend and save Text Edits history in Sasu.

## TestFlight

Submit builds from GitHub Actions on a **stable** Xcode (App Store Connect rejects local Xcode betas). See [ci/TESTFLIGHT.md](ci/TESTFLIGHT.md) and the **TestFlight** workflow under Actions.
