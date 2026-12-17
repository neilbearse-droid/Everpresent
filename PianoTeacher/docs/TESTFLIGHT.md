# Getting Piano Teacher onto TestFlight

## Once only

1. **Join the Apple Developer Program** (developer.apple.com/programs, US$99 a year).
   A free Apple ID can't upload to TestFlight. Approval usually takes a day or two.
2. **Create the app in App Store Connect** (appstoreconnect.apple.com → Apps → +):
   - Platform: iOS. Name: something unique (e.g. "Piano Teacher with Pip"; plain
     "Piano Teacher" is probably taken).
   - Bundle ID: pick the one Xcode uses (Signing & Capabilities). Change it there first
     if you like, e.g. `com.yourname.pianoteacher`.
   - SKU: anything, e.g. `pianoteacher1`.

## Each build

1. Xcode: top device menu → **Any iOS Device (arm64)**.
2. Bump **Build** (target → General → Identity) by 1 each upload.
3. **Product → Archive.** When the Organizer opens: **Distribute App → App Store
   Connect → Upload**. Accept the defaults.
4. Wait 10–30 minutes for "Processing" to finish in App Store Connect → TestFlight.

## Testers

- **Internal testing** (you, up to 100 people on your developer team): no review.
  App Store Connect → Users and Access → add family members' Apple IDs, then
  TestFlight → Internal Testing → + group → add them.
- **External testing** (other families, a piano teacher): TestFlight → External
  Testing → + group → add emails. The first build needs a short Beta App Review
  (usually under a day). You'll need a privacy policy URL and a contact email.
- Kids under 13 can use the app on a parent's iPad signed in to the parent's
  Apple ID with TestFlight installed.

## Already done in the project

- App icon (Assets.xcassets/AppIcon), iPad only, landscape.
- Microphone, camera and speech recognition explanations.
- Export compliance: `ITSAppUsesNonExemptEncryption = NO` (only standard HTTPS),
  so TestFlight won't ask each time.
