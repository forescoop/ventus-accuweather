import Foundation
import Ventus

public enum AccuWeatherForecastTranslator {
    public static let baseURL = "https://dataservice.accuweather.com"
    public static let hourlyLengths = [120, 72, 24, 12]
    public static let kilometersPerHourPerKnot = 1.852

    public struct Location: Sendable, Equatable {
        public let key: String
        public let name: String?
        public let country: String?
        public let region: String?
        public let timeZone: String?
        public let latitude: Double?
        public let longitude: Double?
        public let elevation: Double?
    }

    public static func geopositionURL(latitude: Double, longitude: Double, language: String) -> URL? {
        var components = URLComponents(string: "\(baseURL)/locations/v1/cities/geoposition/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: String(format: "%.4f,%.4f", latitude, longitude)),
            URLQueryItem(name: "language", value: language),
        ]
        return components?.url
    }

    public static func hourlyURL(locationKey: String, hours: Int, language: String) -> URL? {
        guard !locationKey.isEmpty,
              let key = locationKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        var components = URLComponents(string: "\(baseURL)/forecasts/v1/hourly/\(hours)hour/\(key)")
        components?.queryItems = [
            URLQueryItem(name: "metric", value: "true"),
            URLQueryItem(name: "details", value: "true"),
            URLQueryItem(name: "language", value: language),
        ]
        return components?.url
    }

    public static func location(_ object: [String: Any]) -> Location? {
        guard let key = object["Key"] as? String, !key.isEmpty else { return nil }
        let position = object["GeoPosition"] as? [String: Any]
        let elevation = ((position?["Elevation"] as? [String: Any])?["Metric"] as? [String: Any])?["Value"]
        return Location(
            key: key,
            name: object["LocalizedName"] as? String,
            country: (object["Country"] as? [String: Any])?["LocalizedName"] as? String,
            region: (object["AdministrativeArea"] as? [String: Any])?["LocalizedName"] as? String,
            timeZone: (object["TimeZone"] as? [String: Any])?["Name"] as? String,
            latitude: position?["Latitude"].flatMap(number),
            longitude: position?["Longitude"].flatMap(number),
            elevation: elevation.flatMap(number)
        )
    }

    public static func spotForecastMap(
        hourly: [[String: Any]],
        spotID: String = "0",
        name: String? = nil,
        country: String? = nil,
        coordinate: (latitude: Double, longitude: Double)? = nil,
        altitude: Double? = nil,
        timeZone identifier: String? = nil
    ) -> [String: Any]? {
        let steps = hourly.compactMap { item -> (Int, [String: Any])? in
            guard let time = timestamp(item) else { return nil }
            return (time, item)
        }
        guard let start = steps.first?.0, let model = AccuWeatherModel.catalog.first else { return nil }
        var fields = [String: [String: Any]]()
        func set(_ type: TypeOfWeather, _ hour: Int, _ value: Any) {
            fields[type.rawValue, default: [:]][String(hour)] = value
        }
        for (time, item) in steps {
            let hour = (time - start) / 3600
            guard hour >= 0 else { continue }
            let wind = item["Wind"] as? [String: Any]
            if let speed = value(wind?["Speed"]) { set(.WINDSPD, hour, NSNumber(value: knots(speed))) }
            if let gust = value((item["WindGust"] as? [String: Any])?["Speed"]) { set(.GUST, hour, NSNumber(value: knots(gust))) }
            if let degrees = (wind?["Direction"] as? [String: Any])?["Degrees"].flatMap(number) {
                set(.WINDDIR, hour, NSNumber(value: degrees))
                set(.WINDIRNAME, hour, directionName(degrees))
            }
            if let temperature = value(item["Temperature"]) {
                set(.TMP, hour, NSNumber(value: temperature))
                set(.TMPE, hour, NSNumber(value: temperature))
            }
            if let cloud = item["CloudCover"].flatMap(number) { set(.TCDC, hour, NSNumber(value: Int(cloud.rounded()))) }
            if let humidity = item["RelativeHumidity"].flatMap(number) { set(.RH, hour, NSNumber(value: Int(humidity.rounded()))) }
            if let liquid = value(item["TotalLiquid"]) { set(.APCP1, hour + 1, NSNumber(value: liquid)) }
        }
        guard let wind = fields[TypeOfWeather.WINDSPD.rawValue], !wind.isEmpty else { return nil }
        var info: [String: Any] = ["initstamp": start, "model_name": model.name]
        for (key, value) in fields { info[key] = value }
        let latitude = coordinate?.latitude ?? 0
        let longitude = coordinate?.longitude ?? 0
        let zone = identifier.flatMap(TimeZone.init(identifier:))
        let startDate = Date(timeIntervalSince1970: TimeInterval(start))
        let offsetSeconds = zone?.secondsFromGMT(for: startDate) ?? Int((longitude / 15).rounded()) * 3600
        var map: [String: Any] = [
            "id_spot": spotID,
            "spotname": name ?? "",
            "country": country ?? "",
            "lat": latitude,
            "lon": longitude,
            "alt": Int((altitude ?? 0).rounded()),
            "gmt_hour_offset": offsetSeconds / 3600,
            "models": [Int(model.id)].compactMap { $0 },
            "forecast": [model.id: info],
        ]
        if zone != nil, let identifier { map["tz"] = identifier }
        if let sunrise = sunTime(rising: true, on: startDate, latitude: latitude, longitude: longitude, offsetSeconds: offsetSeconds) { map["sunrise"] = sunrise }
        if let sunset = sunTime(rising: false, on: startDate, latitude: latitude, longitude: longitude, offsetSeconds: offsetSeconds) { map["sunset"] = sunset }
        return map
    }

    public static func weatherCode(icon: Int) -> Int? {
        switch icon {
        case 1, 30, 31, 33: 0
        case 2, 5, 34, 37: 1
        case 3, 4, 35, 36: 2
        case 6, 7, 8, 38: 3
        case 11: 45
        case 12: 81
        case 13, 14, 39, 40: 80
        case 15, 16, 17, 41, 42: 95
        case 18: 63
        case 19: 71
        case 20, 21, 23, 43: 85
        case 22: 73
        case 44: 86
        case 24, 26: 67
        case 25, 29: 69
        default: nil
        }
    }

    static func timestamp(_ item: [String: Any]) -> Int? {
        if let epoch = item["EpochDateTime"].flatMap(number) { return Int(epoch) }
        guard let text = item["DateTime"] as? String, let date = try? Date(text, strategy: .iso8601) else { return nil }
        return Int(date.timeIntervalSince1970)
    }

    static func value(_ measure: Any?) -> Double? {
        (measure as? [String: Any])?["Value"].flatMap(number)
    }

    static func knots(_ kilometersPerHour: Double) -> Double {
        (kilometersPerHour / kilometersPerHourPerKnot * 10).rounded() / 10
    }

    static func sunTime(rising: Bool, on date: Date, latitude: Double, longitude: Double, offsetSeconds: Int) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
        guard let day = calendar.ordinality(of: .day, in: .year, for: date) else { return nil }
        let radians = Double.pi / 180
        let longitudeHour = longitude / 15
        let t = Double(day) + ((rising ? 6 : 18) - longitudeHour) / 24
        let anomaly = 0.9856 * t - 3.289
        var trueLongitude = anomaly + 1.916 * sin(anomaly * radians) + 0.020 * sin(2 * anomaly * radians) + 282.634
        trueLongitude = (trueLongitude.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        var ascension = atan(0.91764 * tan(trueLongitude * radians)) / radians
        ascension = (ascension.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        ascension += (floor(trueLongitude / 90) - floor(ascension / 90)) * 90
        ascension /= 15
        let sinDeclination = 0.39782 * sin(trueLongitude * radians)
        let cosDeclination = cos(asin(sinDeclination))
        let cosHour = (cos(90.833 * radians) - sinDeclination * sin(latitude * radians)) / (cosDeclination * cos(latitude * radians))
        guard (-1...1).contains(cosHour) else { return nil }
        let hourAngle = (rising ? 360 - acos(cosHour) / radians : acos(cosHour) / radians) / 15
        let local = hourAngle + ascension - 0.06571 * t - 6.622
        let universal = local - longitudeHour
        let minutes = Int((universal * 60 + Double(offsetSeconds) / 60).rounded())
        let wrapped = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", wrapped / 60, wrapped % 60)
    }

    static func directionName(_ degrees: Double) -> String {
        let compass = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        let normalized = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return compass[Int((normalized / 22.5).rounded()) % compass.count]
    }

    static func number(_ value: Any) -> Double? {
        switch value {
        case let value as Double: value.isFinite ? value : nil
        case let value as Int: Double(value)
        case let value as NSNumber: value.doubleValue
        default: nil
        }
    }
}
