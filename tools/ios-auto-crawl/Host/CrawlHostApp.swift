import SwiftUI

/// Empty host app: Xcode needs one for a UI test bundle. The tests drive the
/// app under test by its bundle identifier, not this one.
@main
struct CrawlHostApp: App {
    var body: some Scene {
        WindowGroup { Text("Auto crawl host") }
    }
}
