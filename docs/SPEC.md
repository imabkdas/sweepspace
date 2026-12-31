# SpaceSweep Specification

## Functional specification

F1. Volumes and scan targets
F2. Scanner
F3. Special space segments
F4. Sunburst visualization
F5. List panel
F6. Item actions
F7. Collector and deletion
F8. Permissions
F9. Settings and polish
F10. Edge cases the agents must handle

*(Full spec from PDF to be pasted here)*

## Cleanup, history and monitoring

Approved by Anand on 2026-12-31, from the redesign mockup.

### F11. Cleanup safety

- F11.1 Every cleanup goes through one review step. It lists each item, where it is, its size and what happens after it is removed.
- F11.2 Items move to the Trash, and can be put back, also after a restart. Putting back never replaces a file that is there now.
- F11.3 Deleting for good is a second step with its own confirmation. It deletes only what SpaceSweep moved to the Trash in that cleanup.
- F11.4 Folders on the "Never clean these" list are never offered, and are refused at the moment of removal too.
- F11.5 Files of an open app are skipped, and the review step says so.
- F11.6 The app never says that space is free while files are still in the Trash.
- F11.7 Deleting for good shows its progress and can be cancelled. Files already deleted stay deleted. An item that was only partly deleted stays in the Trash and is not offered for Put Back.

### F12. Smart Cleanup

- F12.1 Items are sorted into three risks: Safe (made again on this Mac), Needs a download, and Your decision (cannot be made again, or holds data).
- F12.2 Only safe items are ticked for the user.
- F12.3 All rules run on the Mac. No network calls.
- F12.4 Nothing clears all caches at once without review. Only caches that are known to hold nothing else count as safe. Caches of other apps are "Your decision", because some hold data such as an editor's local history. Apple's caches and those of open apps are left out.
- F12.5 When the app opens, it looks for things to clean at low priority, and not at all on battery. Opening Smart Cleanup or Developer always looks.

### F13. Developer files

- F13.1 Covers Xcode, Android, Flutter, Node.js, Python, Godot, Homebrew, Java, .NET and AI tools.
- F13.2 A project folder is only offered if the project's marker file is next to it, such as `pubspec.yaml` next to `build`.
- F13.3 Projects in use are skipped. A project is idle after 7 days (Flutter), 30 days (Godot) or 60 days (Node.js and Python) without changes. All parts of one Git repository count as one project.
- F13.4 Simulators are deleted with `simctl` only. They skip the Trash, so the user has to agree to that separately.
- F13.5 Git data is never offered. Docker's size is shown, but nothing of it is offered.

### F14. Storage history

- F14.1 Free space is noted once an hour while the app runs, and after every cleanup.
- F14.2 A full scan of the startup disk saves the sizes of folders larger than 50 MB.
- F14.3 "What changed" compares two scans, and names the deepest folders that explain the difference.
- F14.4 Data stays on this Mac, for 90 days at most.
- F14.5 The daily background scan is off by default. It is turned on in Scheduled Checks, and runs only while the Mac is plugged in and the app is open.
- F14.6 The forecast shows only with at least three samples over two days, and at most 60 days ahead.

### F15. Applications

- F15.1 Related files are matched by bundle ID. The longest match wins, so a beta version keeps its own files.
- F15.2 App data can hold documents, so it is never ticked for the user.
- F15.3 Leftovers show only if no installed app has the same maker.

### F16. Duplicates

- F16.1 Files are equal only if a SHA-256 hash of the whole contents is equal.
- F16.2 At least one copy always stays. Both copies are compared again right before one is removed.
- F16.3 Hard links and APFS clones are left out, because removing them frees nothing. Files that are only in iCloud are left out too.

### F17. Memory, processor and battery

- F17.1 Readings are taken only while something shows them, or once for a scheduled check (F18). While another app is in front, the screen reads only once a minute.
- F17.2 No "RAM booster". The user can ask an app to quit; the app is never forced.
- F17.3 Battery temperature is not shown, because macOS 27 no longer reports it.
- F17.4 The menu bar panel is off by default.

- F17.6 Closing the window does not quit the app. A click on the Dock icon or on "Open SpaceSweep" in the menu bar panel opens it again.
- F17.5 The gauges move only while the window is in front. Core Animation moves them, so that the app itself does not draw every frame. On battery they move for 10 seconds, and then only when a reading changes. They stand still if the user prefers less motion in macOS.

### F18. Scheduled checks

- F18.1 Off by default. The user picks every hour, 6 hours, day or week. Checks run until the user quits SpaceSweep, also with its window closed. Turning them on also turns on the menu bar item, as a sign that the app is running. A check that was missed runs within minutes after the Mac wakes.
- F18.2 A notification is sent only for a major change, and once for each change: memory pressure turns critical, 4 GB more swap (or a quarter of the memory if that is more), an app at least 1 GB and half above its usual memory, or free storage down by the amount that the user set. Slow drops add up.
- F18.3 The first check only notes how things are. An app needs three earlier checks before it can be reported.
- F18.4 The last 200 checks stay on this Mac.

### Left out on purpose

Network use per app, similar photos, a local AI assistant, and a list of login items.
