# SpaceSweep

A macOS app that shows what uses your storage, cleans it up safely, and explains what changed. Built with Swift 6 and SwiftUI. Everything runs on the Mac, with no network calls.

## Commands for new developers

- **Build ScannerCore**: `cd Packages/ScannerCore && swift build`
- **Run tests**: `cd Packages/ScannerCore && swift test`
- **Run benchmark CLI**: `cd Packages/ScannerCore && swift run scan-cli`

## Project Structure

- `SpaceSweep.xcodeproj`: Open this one to build the app.
- `App/`: Views and app model.
- `SpaceSweep/`: App entry point and icons. The Xcode project inside it is an unused template.
- `Packages/ScannerCore/`: Local Swift Package handling file system scanning, data models, and segment queries.
- `docs/SPEC.md`: Product functional specification.
- `AGENTS.md`: Agent rules and shared briefs.
