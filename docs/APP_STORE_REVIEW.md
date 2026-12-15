# ECG Event Recorder · Hardware review

[Apple's complete review instructions](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/) require an external video of a physical Apple device pairing and interacting with the required hardware. A screen recording or simulator capture cannot demonstrate this.

## Film a short demonstration

Use the release build on a physical iPhone and a second camera. Show the hardware, avoid filming faces and notifications, and use only a consenting adult's fresh test recording. Keep other records, profile details and account information out of view.

1. Show the phone, attached H10 sensor and strap. With the strap in use, start the connection from the app. Show Bluetooth permission, sensor selection and any system pairing prompt that appears.
2. Show the transition to live ECG, including the moving trace and pulse. Allow 30 seconds of signal to accumulate without starting a recording.
3. Tap **Mark event**. Keep the strap connected for the next 15 seconds. Skip the note, open History, locate the event and show the press marker in the strip.
4. Open **Create report** and show the PDF with the matching time and marker. Avoid sharing the PDF with any recipient.
5. If practical, show a timed recording and the Lock Screen event action. Finish by disconnecting in the app.

Check that the video is legible and attach it privately to the App Review information for the correct build. Keep it off the public support site and out of the source repository. Perform the separate [physical verification checks](../README.md#physical-verification-before-release) before release.

## Public information

| Language | Support | Privacy |
| --- | --- | --- |
| English | [Setup and troubleshooting](https://ecg-event-recorder.bold-mint-6720.chatgpt.site/) | [Privacy policy](https://ecg-event-recorder.bold-mint-6720.chatgpt.site/privacy/) |
| Slovak | [Podpora](https://ecg-event-recorder.bold-mint-6720.chatgpt.site/sk/) | [Ochrana súkromia](https://ecg-event-recorder.bold-mint-6720.chatgpt.site/sk/privacy/) |

## Export compliance question for Apple Developer Support

Draft for [Apple's export compliance support](https://developer.apple.com/contact/topic/SC1110/subtopic/30067/solution/select). Keep this separate from the public product description and App Review notes.

> **Subject — Encryption questionnaire for ECG Event Recorder 1.0 (2)**
>
> Could you clarify which encryption questionnaire option applies to our iOS build? App Store Connect shows “Missing Compliance”. We currently exclude France from distribution.
>
> Our app requests only heart rate, battery status and live sensor streaming via Polar BLE SDK 9.1.0. Bluetooth security and file protection are supplied by iOS. We use CryptoKit SHA-256 to check backup integrity. Our own report ZIP files use Compression and zlib without encryption. Our personal backups are also unencrypted.
>
> The unmodified SDK includes additional functionality that our app does not invoke. Its offline recording code includes XOR and calls Apple CommonCrypto for AES decryption. Its firmware updater imports Zip 2.1.2 and passes no password. The linked binary includes MiniZip code for traditional PKWARE encryption, confirmed in the release archive's matching debug symbols. We do not expose firmware updates or import encrypted recordings from the sensor.
>
> Selecting the option for standard algorithms beyond the Apple operating system and answering No to distribution in France displays a message stating that the build contains no encryption. Is that message expected? How should we declare these linked but unused capabilities, and is any documentation required for this build?

References for maintainers include [Apple's overview](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/), [Apple's Info.plist key](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption), [the pinned SDK manifest](https://github.com/polarofficial/polar-ble-sdk/blob/715e4f7a62cc82d302a7a6f4261d5f0e67d89926/Package.swift) and [the pinned MiniZip implementation](https://github.com/marmelroy/Zip/blob/67fa55813b9e7b3b9acee9c0ae501def28746d76/Zip/minizip/include/crypt.h). Recheck the archive when dependencies change.
