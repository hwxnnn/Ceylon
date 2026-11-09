import os

/// Unified logging for diagnosing user reports: `log show --predicate 'subsystem == "com.hwxnnn.ceylon"'`.
enum Log {
    static let app = Logger(subsystem: HelperIdentity.app, category: "app")
    static let power = Logger(subsystem: HelperIdentity.app, category: "power")
    static let helper = Logger(subsystem: HelperIdentity.app, category: "helper")
    static let automation = Logger(subsystem: HelperIdentity.app, category: "automation")
}
