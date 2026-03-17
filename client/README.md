# Client

Flutter/Dart client for a single Bairng player perspective.

## Start

1. Ensure Flutter SDK is installed.
2. `flutter pub get`
3. `flutter run -d chrome`

The client defaults to `http://localhost:3001` for the server URL.

## Behaviors

- Shows only server-provided player perspective
- Requires explicit confirm on every action submission
- Polls state on a timer for live updates

## Notes

- This Flutter app is the active client path.
- Legacy `index.html` / `main.js` files are retained temporarily for reference during migration.
