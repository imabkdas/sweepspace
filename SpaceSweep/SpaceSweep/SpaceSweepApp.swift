//
//  SpaceSweepApp.swift
//  SpaceSweep
//
//  Created by Abhishek Anand on 10/10/26.
//

import SwiftUI

/// Keeps the app running without a window while its menu bar item is on.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "showsMenuBar")
    }
}

@main
struct SpaceSweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @AppStorage("showsMenuBar") private var showsMenuBar = false
    
    var body: some Scene {
        Window("SpaceSweep", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.screen = .settings }.keyboardShortcut(",")
            }
        }
        
        MenuBarExtra("SpaceSweep", systemImage: "internaldrive", isInserted: $showsMenuBar) {
            MenuBarPanel(app: model)
        }
        .menuBarExtraStyle(.window)
    }
}
