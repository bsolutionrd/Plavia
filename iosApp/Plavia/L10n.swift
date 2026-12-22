import Foundation

/// Cadenas de las funciones nuevas. El idioma de la app sigue `app_language`
/// y, si nadie lo eligió, el idioma de catálogo (`contentLanguage`).
/// Español es el texto de desarrollo; fa/sv salen de los `.lproj`.
enum L10n {
    static func text(_ key: String) -> String {
        let lang = UserDefaults.standard.string(forKey: "app_language")
            ?? UserDefaults.standard.string(forKey: "contentLanguage")
            ?? "es"
        switch lang {
        case "en":
            return english[key] ?? spanish[key] ?? key
        case "fa", "sv":
            if let path = Bundle.main.path(forResource: lang, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                let value = bundle.localizedString(forKey: key, value: "", table: nil)
                if !value.isEmpty, value != key { return value }
            }
            return spanish[key] ?? key
        default:
            return spanish[key] ?? key
        }
    }

    private static let spanish: [String: String] = [
        "speed_dial": "Marcación rápida",
        "speed_dial_subtitle": "Muestra «Volver a escuchar» de YouTube como una cuadrícula arriba del inicio",
        "customize_home": "Personalizar inicio",
        "customize_home_subtitle": "Mostrar, ocultar y reordenar secciones",
        "restore_default": "Restaurar predeterminado",
        "liquid_glass": "Liquid Glass",
        "liquid_glass_subtitle": "Material translúcido en la barra de navegación flotante. Apagado, la barra es sólida.",
        "player_theme": "Tema del reproductor",
        "player_theme_default": "Predeterminado",
        "player_theme_legacy": "Clásico",
        "player_theme_simple": "Simple",
        "player_theme_default_subtitle": "Los colores de la portada siguen debajo de ella",
        "player_theme_legacy_subtitle": "Las manchas de color detrás del reproductor, como en v1.5",
        "player_theme_simple_subtitle": "La portada desenfocada detrás de todo el reproductor",
        "haptic_feedback": "Respuesta háptica",
        "haptic_feedback_subtitle": "Vibra en los controles y al pausar, reanudar o cambiar de canción.",
        "resonance": "Resonance",
        "resonance_login_description": "Escribe el servidor, el usuario y la clave API de tu Resonance. No hay ningún servidor rellenado: la clave se crea en tu servidor.",
        "resonance_server": "Servidor",
        "resonance_username": "Usuario",
        "resonance_api_key": "Clave API",
        "resonance_threshold": "Umbral de scrobble",
        "resonance_primary_artist": "Solo el artista principal",
        "resonance_save": "Comprobar y guardar",
        "resonance_invalid": "El servidor, el usuario o la clave fueron rechazados.",
        "resonance_saved": "Resonance conectado.",
        "resonance_forget": "Olvidar Resonance",
        "resonance_enabled": "Enviar escuchas",
        "lyrics_searching": "Buscando la letra...",
        "lyrics_unavailable": "Letra no disponible",
        "lyrics_unavailable_detail": "Ninguna fuente tiene la letra de esta canción."
    ]

    private static let english: [String: String] = [
        "speed_dial": "Speed dial",
        "speed_dial_subtitle": "Show YouTube's Listen again as a grid at the top of Home",
        "customize_home": "Customize Home",
        "customize_home_subtitle": "Show, hide and reorder sections",
        "restore_default": "Restore default",
        "liquid_glass": "Liquid Glass",
        "liquid_glass_subtitle": "Translucent material on the floating nav bar. Off uses a solid bar.",
        "player_theme": "Player theme",
        "player_theme_default": "Default",
        "player_theme_legacy": "Legacy",
        "player_theme_simple": "Simple",
        "player_theme_default_subtitle": "The cover's own colours carry on below it",
        "player_theme_legacy_subtitle": "Brings back the drifting colour blobs behind the player from v1.5",
        "player_theme_simple_subtitle": "A soft blur of the cover behind the whole player",
        "haptic_feedback": "Haptic feedback",
        "haptic_feedback_subtitle": "Vibrates on controls and when playback pauses, resumes or changes track.",
        "resonance": "Resonance",
        "resonance_login_description": "Enter your Resonance server, username and API key. Nothing is filled in for you — create the API key on your server first.",
        "resonance_server": "Server",
        "resonance_username": "Username",
        "resonance_api_key": "API key",
        "resonance_threshold": "Scrobble threshold",
        "resonance_primary_artist": "Primary artist only",
        "resonance_save": "Check and save",
        "resonance_invalid": "That server, username or API key was rejected.",
        "resonance_saved": "Resonance connected.",
        "resonance_forget": "Forget Resonance",
        "resonance_enabled": "Send listens",
        "lyrics_searching": "Looking for lyrics...",
        "lyrics_unavailable": "Lyrics unavailable",
        "lyrics_unavailable_detail": "No source has lyrics for this song."
    ]
}
