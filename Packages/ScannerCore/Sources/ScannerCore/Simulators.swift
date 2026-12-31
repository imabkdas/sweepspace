import Foundation

/// An iOS, watchOS, tvOS or visionOS simulator device.
public struct Simulator: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let runtime: String
    public let isAvailable: Bool
    public let isBooted: Bool
}

/// Lists and deletes simulators with Apple's `simctl`. Their folders must not be deleted by hand.
public enum SimulatorService {
    /// The simulators on this Mac, or none if Xcode is not set up. Blocks while the tool runs.
    public static func list() -> [Simulator] {
        // Without developer tools, `xcrun` would ask the user to install them.
        guard FileManager.default.fileExists(atPath: "/Applications/Xcode.app") || selectedXcodeExists(),
              let output = run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"]) else { return [] }
        return parse(output)
    }
    
    /// Permanently deletes one simulator. Returns nil, or what went wrong.
    public static func delete(_ id: String) -> String? {
        guard UUID(uuidString: id) != nil else { return "This is not a simulator." }
        return run("/usr/bin/xcrun", ["simctl", "delete", id]) == nil ? "Xcode could not delete the simulator." : nil
    }
    
    static func parse(_ json: Data) -> [Simulator] {
        struct List: Decodable {
            struct Device: Decodable {
                let udid: String
                let name: String
                let state: String?
                let isAvailable: Bool?
            }
            let devices: [String: [Device]]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: json) else { return [] }
        return list.devices.flatMap { runtime, devices in
            devices.filter { UUID(uuidString: $0.udid) != nil }.map {
                Simulator(
                    id: $0.udid, name: $0.name, runtime: runtimeName(runtime),
                    isAvailable: $0.isAvailable ?? true, isBooted: $0.state != "Shutdown"
                )
            }
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
    
    /// Turns `com.apple.CoreSimulator.SimRuntime.iOS-26-1` into `iOS 26.1`.
    static func runtimeName(_ identifier: String) -> String {
        let parts = (identifier.split(separator: ".").last ?? "").split(separator: "-")
        guard let system = parts.first else { return identifier }
        return ([String(system)] + [parts.dropFirst().joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
    }
    
    private static func selectedXcodeExists() -> Bool {
        guard let data = run("/usr/bin/xcode-select", ["-p"]) else { return false }
        return String(decoding: data, as: UTF8.self).contains(".app/")
    }
    
    /// The tool's output, or nil if it failed.
    private static func run(_ tool: String, _ arguments: [String]) -> Data? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
