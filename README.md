# Tennis Duels para iOS

App nativa en Swift y SwiftUI con el diseño del frontend de Tennis Duels. Incluye acceso, registro, alta de jugador, Inicio, Ranking, ficha de rival y consulta de retos. La API comparte el perfil, ranking y actividad. El token se mantiene en memoria.

## Ejecutar

1. Abre `TennisDuels.xcodeproj` en Xcode y selecciona un simulador con iOS 16 o posterior.
2. Crea `Local.xcconfig` en la raíz del proyecto con la URL HTTPS del entorno de pruebas. La variable `SLASH` permite escribir `https://` dentro del formato xcconfig.

   ```xcconfig
   SLASH = /
   TENNIS_DUELS_API_URL = https:$(SLASH)$(SLASH)tu-api.example/api
   ```

3. Ejecuta el esquema `TennisDuels`. Para instalar en un iPhone, configura tu equipo de firma en Signing & Capabilities.

La app usa los endpoints de acceso, jugadores, ranking y consulta de retos de la API de Tennis Duels. Al ingresar envía `device_name`. Las rutas privadas usan un token Sanctum como Bearer.
