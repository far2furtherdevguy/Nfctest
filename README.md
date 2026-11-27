# Custom NFC Test

Flutter test app for the "Custom NFC" idea (BLE proximity + accelerometer tap + 19 kHz ultrasound).
Install on two devices, open on both, touch them together -> green "CUSTOM NFC WORKS" screen.

## Build
Push this repo to GitHub. Actions -> "Build APK" -> download artifact `customnfc-test-apk`.

## Test checklist
- Bluetooth ON on both. Android 6-11: Location ON too. Allow permissions.
- Touch phones together (or press "Simulate tap" on both at the same time).
- Tablet taps are weak: use ultrasound (media volume up) or lower the threshold slider.
