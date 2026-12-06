import os

/// Shared loggers. View live with: log stream --level debug --predicate 'subsystem == "dev.pierce.FancyMacOSZones"'
/// (without --level only notices and errors show). Past entries: log show --info --last 10m --predicate ...
/// (debug messages are not stored).
enum Log {
    static let subsystem = "dev.pierce.FancyMacOSZones"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let ax = Logger(subsystem: subsystem, category: "ax")
    static let drag = Logger(subsystem: subsystem, category: "drag")
    static let editor = Logger(subsystem: subsystem, category: "editor")
    static let hotkeys = Logger(subsystem: subsystem, category: "hotkeys")
    static let model = Logger(subsystem: subsystem, category: "model")
    static let selfTest = Logger(subsystem: subsystem, category: "selftest")
}
