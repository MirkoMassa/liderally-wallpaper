import os

enum Log {
    static let general = Logger(subsystem: "it.mirkomassa.liderally", category: "General")
    static let video = Logger(subsystem: "it.mirkomassa.liderally", category: "Video")
    static let storage = Logger(subsystem: "it.mirkomassa.liderally", category: "Storage")
    static let login = Logger(subsystem: "it.mirkomassa.liderally", category: "LaunchAtLogin")
    static let update = Logger(subsystem: "it.mirkomassa.liderally", category: "Update")
}
