import Core
import Testing

@Suite struct ProductInfoTests {
    @Test func displayTitleJoinsNameAndVersion() {
        let info = ProductInfo(name: "App", version: "1.2.3")
        #expect(info.displayTitle == "App 1.2.3")
    }
}
