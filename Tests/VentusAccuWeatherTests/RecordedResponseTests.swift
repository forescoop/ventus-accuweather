import XCTest
@testable import Ventus
@testable import VentusAccuWeather

final class RecordedResponseTests: XCTestCase {
    static let hourlyFixture = "accuweather-hourly-bariloche.json"
    static let geopositionFixture = "accuweather-geoposition-bariloche.json"

    static func fixtureData(_ name: String = hourlyFixture) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Fixtures/\(name)"))
    }

    private func hourly() throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Self.fixtureData()) as? [[String: Any]])
    }

    private func translate(timeZone: String? = "America/Argentina/Salta") throws -> [String: Any] {
        try XCTUnwrap(AccuWeatherForecastTranslator.spotForecastMap(
            hourly: try hourly(), coordinate: (-41.1281, -71.348), altitude: 795, timeZone: timeZone))
    }

    private func series(_ map: [String: Any], _ key: String) -> [String: Any] {
        (((map["forecast"] as? [String: Any])?["accuweather"] as? [String: Any])?[key] as? [String: Any]) ?? [:]
    }

    private func value(_ map: [String: Any], _ key: String, _ hour: Int) -> Double? {
        (series(map, key)[String(hour)] as? NSNumber)?.doubleValue
    }

    func testTimestampsBecomeHourOffsetsFromTheFirstHour() throws {
        let map = try translate()
        let info = try XCTUnwrap((map["forecast"] as? [String: Any])?["accuweather"] as? [String: Any])
        XCTAssertEqual(info["initstamp"] as? Int, 1_797_163_200)
        XCTAssertEqual(info["model_name"] as? String, "AccuWeather")
        XCTAssertEqual(Set(series(map, "WINDSPD").keys), Set((0..<24).filter { $0 != 7 }.map(String.init)))
        XCTAssertEqual(series(map, "TMP").count, 24)
        XCTAssertEqual(map["models"] as? [Int], [])
    }

    func testDateTimeIsUsedWithoutEpoch() throws {
        let items = try hourly().map { item in item.filter { $0.key != "EpochDateTime" } }
        let map = try XCTUnwrap(AccuWeatherForecastTranslator.spotForecastMap(hourly: items))
        let info = try XCTUnwrap((map["forecast"] as? [String: Any])?["accuweather"] as? [String: Any])
        XCTAssertEqual(info["initstamp"] as? Int, 1_797_163_200)
        XCTAssertEqual(value(map, "WINDSPD", 23), 22.6)
    }

    func testWindIsConvertedFromKilometersPerHourToKnots() throws {
        let map = try translate()
        XCTAssertEqual(value(map, "WINDSPD", 0), 9.7)
        XCTAssertEqual(value(map, "WINDSPD", 2), 19.4)
        XCTAssertEqual(value(map, "WINDSPD", 5), 0)
        XCTAssertEqual(value(map, "GUST", 0), 18.3)
        XCTAssertEqual(value(map, "GUST", 2), 33.7)
    }

    func testOtherUnitsPassThrough() throws {
        let map = try translate()
        XCTAssertEqual(value(map, "TMP", 0), 14.2)
        XCTAssertEqual(value(map, "TMPE", 23), 10.0)
        XCTAssertEqual(value(map, "WINDDIR", 2), 359)
        XCTAssertEqual(series(map, "WINDIRNAME")["2"] as? String, "N")
        XCTAssertEqual(series(map, "WINDIRNAME")["0"] as? String, "W")
        XCTAssertEqual(value(map, "TCDC", 1), 10)
        XCTAssertEqual(value(map, "TCDC", 10), 100)
        XCTAssertEqual(value(map, "RH", 0), 44)
    }

    func testMissingValuesStayMissing() throws {
        let map = try translate()
        XCTAssertNil(series(map, "WINDSPD")["7"])
        XCTAssertNotNil(series(map, "WINDDIR")["7"])
        XCTAssertNil(series(map, "GUST")["1"])
        XCTAssertNil(series(map, "TCDC")["2"])
        XCTAssertNil(series(map, "RH")["2"])
        XCTAssertNil(series(map, "APCP1")["4"])
        XCTAssertNil(series(map, "APCP1")["0"])
        XCTAssertTrue(series(map, "SLP").isEmpty)
        XCTAssertTrue(series(map, "LCDC").isEmpty)
    }

    func testPrecipitationCoversThePrecedingHour() throws {
        let map = try translate()
        XCTAssertEqual(value(map, "APCP1", 1), 0)
        XCTAssertEqual(value(map, "APCP1", 11), 0.4)
        XCTAssertEqual(value(map, "APCP1", 15), 3.0)
        XCTAssertEqual(value(map, "APCP1", 24), 0)
        XCTAssertEqual(series(map, "APCP1").count, 23)
    }

    func testLocationTimeZoneAndSun() throws {
        let map = try translate()
        XCTAssertEqual(map["tz"] as? String, "America/Argentina/Salta")
        XCTAssertEqual(map["gmt_hour_offset"] as? Int, -3)
        XCTAssertEqual(map["lat"] as? Double, -41.1281)
        XCTAssertEqual(map["lon"] as? Double, -71.348)
        XCTAssertEqual(map["alt"] as? Int, 795)
        XCTAssertEqual(map["sunrise"] as? String, "06:07")
        XCTAssertEqual(map["sunset"] as? String, "21:13")
    }

    func testUnknownTimeZoneFallsBackToLongitude() throws {
        let map = try translate(timeZone: nil)
        XCTAssertNil(map["tz"])
        XCTAssertEqual(map["gmt_hour_offset"] as? Int, -5)
    }

    func testTranslatesIntoASpotForecast() throws {
        let spot = try XCTUnwrap(try SpotForecast(map: try translate()))
        XCTAssertEqual(spot.forecast?.windSpeed(hh: "0"), 9.7)
        XCTAssertEqual(spot.forecast?.precipitation1(hh: "13"), 2.5)
    }

    func testEmptyOrBrokenResponses() {
        XCTAssertNil(AccuWeatherForecastTranslator.spotForecastMap(hourly: []))
        XCTAssertNil(AccuWeatherForecastTranslator.spotForecastMap(hourly: [["DateTime": "soon"]]))
        XCTAssertNil(AccuWeatherForecastTranslator.spotForecastMap(hourly: [["EpochDateTime": 1_797_163_200, "Temperature": ["Value": 3.0]]]))
    }

    func testGeoposition() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.fixtureData(Self.geopositionFixture)) as? [String: Any])
        let place = try XCTUnwrap(AccuWeatherForecastTranslator.location(object))
        XCTAssertEqual(place.key, "5857")
        XCTAssertEqual(place.name, "San Carlos de Bariloche")
        XCTAssertEqual(place.country, "Argentina")
        XCTAssertEqual(place.region, "Río Negro")
        XCTAssertEqual(place.timeZone, "America/Argentina/Salta")
        XCTAssertEqual(place.latitude, -41.1281)
        XCTAssertEqual(place.longitude, -71.348)
        XCTAssertEqual(place.elevation, 795)
        XCTAssertNil(AccuWeatherForecastTranslator.location(["Key": ""]))
        XCTAssertNil(AccuWeatherForecastTranslator.location([:]))
    }

    func testWeatherIcons() throws {
        let icons = try hourly().prefix(15).compactMap { $0["WeatherIcon"] as? Int }
        XCTAssertEqual(icons.map(AccuWeatherForecastTranslator.weatherCode), [0, 0, 1, 1, 2, 2, 2, 3, 3, 3, 81, 81, 63, 63, 95])
        XCTAssertEqual(AccuWeatherForecastTranslator.weatherCode(icon: 22), 73)
        XCTAssertEqual(AccuWeatherForecastTranslator.weatherCode(icon: 33), 0)
        XCTAssertNil(AccuWeatherForecastTranslator.weatherCode(icon: 32))
        XCTAssertNil(AccuWeatherForecastTranslator.weatherCode(icon: 99))
    }

    func testURLs() throws {
        let geoposition = try XCTUnwrap(AccuWeatherForecastTranslator.geopositionURL(latitude: -41.128_14, longitude: -71.348, language: "es"))
        XCTAssertEqual(geoposition.absoluteString, "https://dataservice.accuweather.com/locations/v1/cities/geoposition/search?q=-41.1281,-71.3480&language=es")
        let hourly = try XCTUnwrap(AccuWeatherForecastTranslator.hourlyURL(locationKey: "5857", hours: 120, language: "en"))
        XCTAssertEqual(hourly.absoluteString, "https://dataservice.accuweather.com/forecasts/v1/hourly/120hour/5857?metric=true&details=true&language=en")
        XCTAssertNil(AccuWeatherForecastTranslator.hourlyURL(locationKey: "", hours: 12, language: "en"))
    }
}
