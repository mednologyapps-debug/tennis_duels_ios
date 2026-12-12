# Rivalia para iOS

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

## Misiones, amigos, energía y actualizaciones en vivo

La app usa la energía del servidor y consulta la fecha del encuentro en la zona horaria del catálogo. La actualización en primer plano funciona por consulta periódica. Para activar también los eventos de Reverb, configura `TENNIS_DUELS_REVERB_URL` con el WebSocket seguro del entorno y la clave pública de la aplicación. En `Local.xcconfig`, usa `wss:$(SLASH)$(SLASH)host/app/clave-publica?protocol=7`.

Las misiones diarias, semanales e hitos se asignan y validan en el servidor. Los canjes actualizan el puntaje, nivel y bono de energía con la respuesta del backend. Amigos permite buscar jugadores, gestionar solicitudes y bloquear o desbloquear cuentas. Las apps recargan estos módulos al volver a primer plano y al recibir los eventos de Reverb, incluido el canal público de ranking.
