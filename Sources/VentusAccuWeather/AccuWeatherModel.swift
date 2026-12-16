import Foundation
import Ventus

public struct AccuWeatherModel: Sendable, Equatable {
    public let id: String
    public let name: String
    public let provider: String

    public var summary: String? { Self.summary(id: id) }

    public static var currentLanguage: String {
        String((AppLanguageStore.currentLocale.language.languageCode?.identifier ?? "en").prefix(2))
    }

    public static func summary(id: String, language: String = currentLanguage) -> String? {
        summaries[language]?[id] ?? summaries["en"]?[id]
    }

    public static let summaries: [String: [String: String]] = [
        "en": [
            "accuweather": "AccuWeather's hourly forecast, blended from many global and regional models. Up to 5 days, depending on your API plan.",
        ],
        "es": [
            "accuweather": "Pronóstico horario de AccuWeather, combinado a partir de muchos modelos globales y regionales. Hasta 5 días, según tu plan de la API.",
        ],
        "de": [
            "accuweather": "Stündliche Vorhersage von AccuWeather, kombiniert aus vielen globalen und regionalen Modellen. Bis zu 5 Tage, je nach API-Tarif.",
        ],
        "fr": [
            "accuweather": "Prévisions horaires d'AccuWeather, combinées à partir de nombreux modèles mondiaux et régionaux. Jusqu'à 5 jours, selon votre offre d'API.",
        ],
        "pt": [
            "accuweather": "Previsão horária da AccuWeather, combinada a partir de muitos modelos globais e regionais. Até 5 dias, conforme o seu plano da API.",
        ],
    ]

    public static let catalog: [AccuWeatherModel] = [
        AccuWeatherModel(id: "accuweather", name: "AccuWeather", provider: "AccuWeather"),
    ]

    public static let defaultModels = catalog.map(\.id)

    public static func model(id: String) -> AccuWeatherModel? {
        catalog.first { $0.id == id }
    }
}
