# Tennis Duels para iOS

Primer flujo nativo en Swift y SwiftUI. Inicia sesión con una cuenta existente, consulta su perfil y cierra sesión. El token se mantiene en memoria durante esta primera etapa.

## Ejecutar

1. Abre `TennisDuels.xcodeproj` en Xcode y selecciona un simulador con iOS 16 o posterior.
2. Crea `Local.xcconfig` en la raíz del proyecto con la URL HTTPS del entorno de pruebas. La variable `SLASH` permite escribir `https://` dentro del formato xcconfig.

   ```xcconfig
   SLASH = /
   TENNIS_DUELS_API_URL = https:$(SLASH)$(SLASH)tu-api.example/api
   ```

3. Ejecuta el esquema `TennisDuels`. Para instalar en un iPhone, configura tu equipo de firma en Signing & Capabilities.

El backend debe exponer `POST /api/login`, `GET /api/profile` y `POST /api/logout`. Se usa `device_name` al ingresar y un token Sanctum como Bearer para perfil y cierre de sesión.
