import os

nonisolated enum Log {
    static let walk = Logger(subsystem: "com.ethan.postureapp", category: "walk")
    static let camera = Logger(subsystem: "com.ethan.postureapp", category: "camera")
    static let store = Logger(subsystem: "com.ethan.postureapp", category: "store")
    static let cadence = Logger(subsystem: "com.ethan.postureapp", category: "cadence")
}
