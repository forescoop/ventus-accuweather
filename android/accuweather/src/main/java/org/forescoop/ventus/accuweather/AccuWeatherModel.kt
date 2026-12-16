package org.forescoop.ventus.accuweather

import java.util.Locale

data class AccuWeatherModel(val id: String, val name: String, val provider: String) {
    val summary: String? get() = summary(id)

    companion object {
        val catalog = listOf(
            AccuWeatherModel("accuweather", "AccuWeather", "AccuWeather"),
        )

        val defaultModels = catalog.map { it.id }

        val summaries: Map<String, Map<String, String>> = mapOf(
            "en" to mapOf(
                "accuweather" to "AccuWeather's hourly forecast, blended from many global and regional models. Up to 5 days, depending on your API plan.",
            ),
            "es" to mapOf(
                "accuweather" to "Pronóstico horario de AccuWeather, combinado a partir de muchos modelos globales y regionales. Hasta 5 días, según tu plan de la API.",
            ),
            "de" to mapOf(
                "accuweather" to "Stündliche Vorhersage von AccuWeather, kombiniert aus vielen globalen und regionalen Modellen. Bis zu 5 Tage, je nach API-Tarif.",
            ),
            "fr" to mapOf(
                "accuweather" to "Prévisions horaires d'AccuWeather, combinées à partir de nombreux modèles mondiaux et régionaux. Jusqu'à 5 jours, selon votre offre d'API.",
            ),
            "pt" to mapOf(
                "accuweather" to "Previsão horária da AccuWeather, combinada a partir de muitos modelos globais e regionais. Até 5 dias, conforme o seu plano da API.",
            ),
        )

        fun summary(id: String, language: String = Locale.getDefault().language): String? =
            summaries[language]?.get(id) ?: summaries["en"]?.get(id)

        fun model(id: String): AccuWeatherModel? = catalog.firstOrNull { it.id == id }
    }
}
