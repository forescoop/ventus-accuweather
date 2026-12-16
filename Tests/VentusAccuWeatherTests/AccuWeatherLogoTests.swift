import XCTest
@testable import VentusAccuWeather
#if canImport(AppKit)
import AppKit
#endif

final class AccuWeatherLogoTests: XCTestCase {
    func testLogosAreInTheBundle() {
        XCTAssertEqual(AccuWeatherForecastService.logoImageName, "AccuWeatherLogo")
        XCTAssertEqual(AccuWeatherForecastService.stackedLogoImageName, "AccuWeatherLogoStacked")
#if canImport(AppKit)
        for name in [AccuWeatherForecastService.logoImageName, AccuWeatherForecastService.stackedLogoImageName] {
            XCTAssertNotNil(AccuWeatherForecastService.logoBundle.image(forResource: name), name)
        }
#endif
    }
}
