//
//  SpaceSweepApp.swift
//  SpaceSweep
//
//  Created by Abhishek Anand on 10/10/26.
//

import SwiftUI

@main
struct SpaceSweepApp: App {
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
