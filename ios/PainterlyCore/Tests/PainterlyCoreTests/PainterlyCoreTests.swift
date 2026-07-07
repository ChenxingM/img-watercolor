import Testing
@testable import PainterlyCore

@Test func versionExists() {
    #expect(!PainterlyCore.version.isEmpty)
}
