import Foundation

public actor AccuWeatherCache {
    public struct Entry: Sendable, Equatable {
        public let data: Data
        public let expires: Date
    }

    public static let shared = AccuWeatherCache()
    public static let minimumForecastLifetime: TimeInterval = 30 * 60
    public static let maximumForecastLifetime: TimeInterval = 14 * 24 * 3600
    public static let locationLifetime: TimeInterval = 90 * 24 * 3600

    private var forecasts = [URL: Entry]()
    private var locations = [String: Entry]()
    private var planHours = [String: Int]()

    public init() {}

    public func forecast(for url: URL, now: Date) -> Data? {
        guard let entry = forecasts[url] else { return nil }
        guard entry.expires > now else {
            forecasts[url] = nil
            return nil
        }
        return entry.data
    }

    public func storeForecast(_ data: Data, for url: URL, expires: Date?, now: Date) {
        forecasts = forecasts.filter { $0.value.expires > now }
        forecasts[url] = Entry(data: data, expires: Self.forecastExpiry(expires, now: now))
    }

    public func location(for coordinate: String, now: Date) -> Data? {
        guard let entry = locations[coordinate], entry.expires > now else { return nil }
        return entry.data
    }

    public func storeLocation(_ data: Data, for coordinate: String, now: Date) {
        locations[coordinate] = Entry(data: data, expires: now.addingTimeInterval(Self.locationLifetime))
    }

    public func hours(for apiKey: String) -> Int? {
        planHours[apiKey]
    }

    public func storeHours(_ hours: Int, for apiKey: String) {
        planHours[apiKey] = hours
    }

    public func removeAll() {
        forecasts.removeAll()
        locations.removeAll()
        planHours.removeAll()
    }

    static func forecastExpiry(_ expires: Date?, now: Date) -> Date {
        let lifetime = (expires ?? now).timeIntervalSince(now)
        return now.addingTimeInterval(min(max(lifetime, minimumForecastLifetime), maximumForecastLifetime))
    }

    static func coordinateKey(latitude: Double, longitude: Double) -> String {
        String(format: "%.4f,%.4f", latitude, longitude)
    }

    static func httpDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}
