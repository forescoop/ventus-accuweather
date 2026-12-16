import Foundation
import OSLog
import Ventus

public enum AccuWeatherError: Error, Equatable {
    case missingAPIKey
    case invalidRequest
    case unauthorized
    case forbidden
    case http(Int)
    case invalidResponse
    case locationNotFound
    case searchUnavailable
    case monthlyLimitReached
}

public struct AccuWeatherForecastService: ForecastProviding {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let logger = Logger(subsystem: "org.forescoop.ventus", category: "AccuWeather")

    private let apiKey: @Sendable () -> String?
    private let language: @Sendable () -> String
    private let cache: AccuWeatherCache
    private let usage: AccuWeatherUsage
    private let now: @Sendable () -> Date
    private let delays: [Duration]
    private let transport: Transport

    public init(
        apiKey: @escaping @Sendable () -> String?,
        language: @escaping @Sendable () -> String = { AccuWeatherModel.currentLanguage },
        cache: AccuWeatherCache = .shared,
        usage: AccuWeatherUsage = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        delays: [Duration] = [.seconds(1), .seconds(3)],
        transport: @escaping Transport = urlSessionTransport
    ) {
        self.apiKey = apiKey
        self.language = language
        self.cache = cache
        self.usage = usage
        self.now = now
        self.delays = delays
        self.transport = transport
    }

    public static let providerID = "accuweather"
    public static let attribution = "Data from AccuWeather"
    public static let attributionURL = URL(string: "https://www.accuweather.com")!
    public static let apiKeyURL = URL(string: "https://developer.accuweather.com")!

    public static let logo = ForecastProviderLogo(imageName: logoImageName, bundle: logoBundle, link: attributionURL, accessibilityLabel: "AccuWeather")

    public static let option = option(apiKey: { ForecastProviderKeys.apiKey(for: providerID) })

    public static func option(apiKey: @escaping @Sendable () -> String?) -> ForecastProviderOption {
        ForecastProviderOption(
            id: providerID,
            name: "AccuWeather",
            requiresAPIKey: true,
            isMixable: false,
            apiKeyURL: apiKeyURL,
            logo: logo
        ) { AccuWeatherForecastService(apiKey: apiKey) }
    }

    public var providerName: String { "AccuWeather" }
    public var providerShortName: String { "AW" }
    public var availableModels: [ForecastModelInfo] {
        AccuWeatherModel.catalog.map { ForecastModelInfo(id: $0.id, name: $0.name, provider: $0.provider, summary: $0.summary) }
    }
    public var defaultModelIDs: [String] { AccuWeatherModel.defaultModels }
    public var callsThisMonth: Int { usage.callsThisMonth }
    public var monthlyLimit: Int { usage.monthlyLimit }
    public var remainingFromServer: Int? { usage.remainingFromServer }

    public func forecast(at location: ForecastLocation, modelIDs: [String]) async throws -> SpotForecast? {
        guard let map = try await forecastMap(at: location) else { return nil }
        return try SpotForecast(map: map)
    }

    public func modelForecasts(at location: ForecastLocation, modelIDs: [String]) async throws -> [SpotForecast] {
        guard let map = try await forecastMap(at: location) else { return [] }
        return [try SpotForecast(map: map)].compactMap { $0 }
    }

    public func searchPlaces(_ query: String) async throws -> [ForecastLocation] {
        throw AccuWeatherError.searchUnavailable
    }

    private func forecastMap(at location: ForecastLocation) async throws -> [String: Any]? {
        guard let key = apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            Self.logger.error("No API key")
            throw AccuWeatherError.missingAPIKey
        }
        let language = language()
        let place = try await self.place(latitude: location.latitude, longitude: location.longitude, language: language, key: key)
        let data = try await hourly(locationKey: place.key, language: language, key: key)
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            Self.logger.error("Hourly response is not a JSON array (\(data.count, privacy: .public) bytes): \(Self.preview(data), privacy: .private)")
            throw AccuWeatherError.invalidResponse
        }
        let map = AccuWeatherForecastTranslator.spotForecastMap(
            hourly: items,
            spotID: location.spotID ?? "0",
            name: location.name.isEmpty ? place.name : location.name,
            country: location.country ?? place.country,
            coordinate: (location.latitude, location.longitude),
            altitude: place.elevation,
            timeZone: location.timeZone ?? place.timeZone
        )
        if map == nil {
            Self.logger.error("No usable forecast hours (\(data.count, privacy: .public) bytes): \(Self.preview(data), privacy: .private)")
        }
        return map
    }

    func place(latitude: Double, longitude: Double, language: String, key: String) async throws -> AccuWeatherForecastTranslator.Location {
        let coordinate = AccuWeatherCache.coordinateKey(latitude: latitude, longitude: longitude)
        if let data = await cache.location(for: coordinate, now: now()), let place = try? Self.location(from: data) {
            return place
        }
        guard let url = AccuWeatherForecastTranslator.geopositionURL(latitude: latitude, longitude: longitude, language: language) else {
            Self.logger.error("No location request URL for \(latitude, privacy: .private), \(longitude, privacy: .private)")
            throw AccuWeatherError.invalidRequest
        }
        let (data, _) = try await fetch(url, key: key)
        let place = try Self.location(from: data)
        await cache.storeLocation(data, for: coordinate, now: now())
        return place
    }

    func hourly(locationKey: String, language: String, key: String) async throws -> Data {
        let lengths = AccuWeatherForecastTranslator.hourlyLengths
        let fingerprint = AccuWeatherUsage.fingerprint(key)
        let known = usage.planHours(fingerprint: fingerprint)
        let candidates = known.map { hours in lengths.filter { $0 <= hours } } ?? lengths
        for hours in candidates {
            guard let url = AccuWeatherForecastTranslator.hourlyURL(locationKey: locationKey, hours: hours, language: language) else {
                throw AccuWeatherError.invalidRequest
            }
            if let data = await cache.forecast(for: url, now: now()) { return data }
            do {
                let (data, response) = try await fetch(url, key: key)
                let expires = AccuWeatherCache.httpDate(response.value(forHTTPHeaderField: "Expires"))
                await cache.storeForecast(data, for: url, expires: expires, now: now())
                usage.storePlanHours(hours, fingerprint: fingerprint)
                return data
            } catch AccuWeatherError.forbidden {
                Self.logger.notice("The \(hours, privacy: .public)-hour forecast is not in this plan")
                continue
            }
        }
        throw AccuWeatherError.forbidden
    }

    func fetch(_ url: URL, key: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("gzip,deflate", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let fingerprint = AccuWeatherUsage.fingerprint(key)
        do {
            return try await Self.retrying(delays: delays) {
                do {
                    try usage.reserveCall(fingerprint: fingerprint)
                } catch {
                    Self.logger.error("Monthly AccuWeather call budget reached (\(usage.callsThisMonth, privacy: .public) of \(usage.monthlyLimit, privacy: .public))")
                    throw error
                }
                let (data, response) = try await transport(request)
                if let remaining = response.value(forHTTPHeaderField: "RateLimit-Remaining").flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
                    usage.recordRemaining(remaining, fingerprint: fingerprint)
                }
                guard (200..<300).contains(response.statusCode) else {
                    Self.logger.error("HTTP \(response.statusCode, privacy: .public): \(Self.preview(data), privacy: .private) for \(url.absoluteString, privacy: .private)")
                    throw Self.error(status: response.statusCode)
                }
                return (data, response)
            }
        } catch let error as AccuWeatherError {
            throw error
        } catch {
            Self.logger.error("Request failed: \(Self.describe(error), privacy: .public) for \(url.absoluteString, privacy: .private)")
            throw error
        }
    }

    static func error(status: Int) -> AccuWeatherError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        default: .http(status)
        }
    }

    static func location(from data: Data) throws -> AccuWeatherForecastTranslator.Location {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            logger.error("Location response is not JSON (\(data.count, privacy: .public) bytes): \(preview(data), privacy: .private)")
            throw AccuWeatherError.invalidResponse
        }
        guard let dictionary = object as? [String: Any], let place = AccuWeatherForecastTranslator.location(dictionary) else {
            logger.error("No AccuWeather location here")
            throw AccuWeatherError.locationNotFound
        }
        return place
    }

    static func preview(_ data: Data, limit: Int = 300) -> String {
        String(decoding: data.prefix(limit), as: UTF8.self)
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? AccuWeatherError { return "\(error)" }
        let nsError = error as NSError
        return "\(type(of: error)) \(nsError.domain) \(nsError.code)"
    }

    public static let urlSessionTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccuWeatherError.invalidResponse }
        return (data, http)
    }

    static func isRetryable(_ error: Error) -> Bool {
        if case AccuWeatherError.http(let code) = error { return code == 429 || (500..<600).contains(code) }
        return (error as? URLError)?.code == .timedOut
    }

    static func retrying<T>(delays: [Duration] = [.seconds(1), .seconds(3)], _ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                guard isRetryable(error), attempt < delays.count else { throw error }
                try await Task.sleep(for: delays[attempt])
                attempt += 1
            }
        }
    }
}
