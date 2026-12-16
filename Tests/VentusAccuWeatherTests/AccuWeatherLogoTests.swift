import XCTest
@testable import VentusAccuWeather

final class AccuWeatherLogoTests: XCTestCase {
    func testLogosAreInTheBundle() throws {
        XCTAssertEqual(AccuWeatherForecastService.logoImageName, "AccuWeatherLogo")
        XCTAssertEqual(AccuWeatherForecastService.stackedLogoImageName, "AccuWeatherLogoStacked")
        let bundle = AccuWeatherForecastService.logoBundle
        if bundle.url(forResource: "Assets", withExtension: "car") != nil { return }
        let catalog = try XCTUnwrap(bundle.url(forResource: "Logos", withExtension: "xcassets"))
        for name in [AccuWeatherForecastService.logoImageName, AccuWeatherForecastService.stackedLogoImageName] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: catalog.appendingPathComponent("\(name).imageset/Contents.json").path), name)
        }
    }
}
