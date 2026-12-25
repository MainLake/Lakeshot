# Lakeshot

![El menú de Lakeshot y su editor de anotaciones](docs/images/hero.png)

**Capturas y grabación de pantalla, gratis y de código abierto, para Mac con Apple Silicon.**

> [Read in English (README.md)](README.md)

Lakeshot vive en la barra de menús. Captura áreas, ventanas, páginas largas y pantallas completas, te deja anotarlas y graba la pantalla con el sonido de una sola app. En reposo usa unos 25 MB de memoria.

**Versión actual: [v0.5.0-beta](https://github.com/MainLake/Lakeshot/releases/tag/v0.5.0-beta)**. Es una beta, así que puede tener algún fallo. Consulta el [registro de cambios](CHANGELOG.md) (en inglés).

---

## Instalación

Necesitas un Mac con Apple Silicon (M1 o posterior) y macOS 14 Sonoma o posterior.

1. Descarga el DMG desde la [release v0.5.0-beta](https://github.com/MainLake/Lakeshot/releases/tag/v0.5.0-beta).
2. Ábrelo y arrastra Lakeshot a Aplicaciones.
3. Abre Lakeshot y acepta los permisos que te pida.

La app está firmada con Developer ID y notarizada por Apple, así que se abre sin tener que saltarse ningún aviso de seguridad.

| Permiso | Para qué sirve |
|---|---|
| Grabación de pantalla y audio del sistema | Capturas y grabaciones (obligatorio) |
| Micrófono | Grabar tu voz (opcional) |
| Accesibilidad | Mostrar en la grabación las teclas que pulsas (opcional) |

---

## Atajos

| Acción | Por defecto |
|---|---|
| Capturar pantalla completa | `⌃⇧3` |
| Capturar área | `⌃⇧4` |
| Capturar ventana | `⌃⇧5` |
| Captura con desplazamiento | `⌃⇧S` |
| Copiar texto de la pantalla | `⌃⇧T` |
| Iniciar o detener la grabación | `⌃⇧R` |
| Grabar área | `⌃⇧E` |

Puedes cambiarlos todos en **Settings → Shortcuts**.

---

## Funciones

### Capturas
- **Área**, con la pantalla congelada, lupa y dimensiones exactas.
- **Ventana**, aunque esté detrás de una app a pantalla completa, con o sin sombra.
- **Varias ventanas**, colocadas juntas en una sola imagen.
- **Captura con desplazamiento**, que une una página larga en una sola imagen.
- **Pantalla completa** o **todas las pantallas** en una imagen.
- **Copiar texto** lee el texto de cualquier área, en tu Mac y sin conexión.

### Después de capturar
- Una vista previa flotante para copiar, editar, fijar, guardar, enviar por AirDrop o arrastrar a otra app.
- Las **capturas fijadas** quedan por encima de las demás ventanas. Puedes moverlas, cambiar su tamaño y hacerlas transparentes.
- **Capturas recientes** en el menú: 20 capturas durante 7 días por defecto. Puedes cambiar los límites, borrarlas o desactivarlas.

### Editor de anotaciones

![El editor de anotaciones con un correo tapado, un precio resaltado y pasos numerados](docs/images/editor.png)

- Flechas, recuadros, círculos, marcador, pasos numerados, texto, emojis y recorte.
- Difuminar, pixelar y borrar.
- **Auto-Redact** busca correos, teléfonos, números de tarjeta, direcciones IP, contraseñas y claves de acceso, y los tapa con un recuadro opaco. Revisa el resultado antes de compartir: se le puede escapar algo.
- Marcos de fondo, y deshacer y rehacer para todos los cambios.

### Grabación de pantalla
- Pantalla completa, un área, una ventana, o varias ventanas en un solo vídeo, en archivos separados o ambas cosas.
- **Sonido de todo, de una sola app o de nada**, sin instalar controladores de audio.
- El micrófono que elijas, mezclado con el sonido del sistema o en su propia pista.
- HEVC o H.264 con codificación por hardware, hasta resolución nativa y 120 fps, en MOV o MP4.
- Cuenta atrás, puntero, clics resaltados y teclas en pantalla, todo opcional.
- **Recorte** sin pérdida de calidad y **exportación a GIF** al terminar.

### Límites conocidos
- Las grabaciones no se pueden pausar.
- Los clics resaltados y las teclas en pantalla funcionan al grabar la pantalla completa o un área, no al grabar ventanas.
- La interfaz de la app está en inglés.

---

## Privacidad

Las capturas, el reconocimiento de texto y Auto-Redact se quedan en tu Mac. Lakeshot no tiene cuentas ni analíticas y no hace conexiones de red propias.

---

## Compilar desde el código

Necesitas Xcode 16 o posterior (Swift 6). [XcodeGen](https://github.com/yonaskolb/XcodeGen) solo hace falta si cambias `project.yml` o generas el DMG.

```bash
# Regenerar el proyecto de Xcode (solo si cambió project.yml)
xcodegen generate

# Compilar la app
xcodebuild -project Lakeshot.xcodeproj -scheme Lakeshot -configuration Debug build

# Ejecutar las pruebas
swift test --package-path Packages/LakeshotKit
```

Para generar el DMG en `build/`:

```bash
./Scripts/build_and_notarize.sh
```

Sin más ajustes, el DMG no queda firmado con Developer ID. Para firmarlo y notarizarlo, define `DEVELOPER_ID_APP` y `NOTARY_KEYCHAIN_PROFILE` como se explica al principio del script.

El icono de la app y las imágenes de esta página están dibujados con código. Para volver a generarlos:

```bash
./Scripts/make_brand_assets.sh
```

---

## Arquitectura

El código es un paquete de Swift (`Packages/LakeshotKit`) con una app pequeña encima (`App/`), escrito en Swift 6 con concurrencia estricta.

| Módulo | Qué hace |
|---|---|
| `CoreDomain` | Modelos, casos de uso y protocolos, sin código de interfaz |
| `LakeshotDesignSystem` | Colores, tipografía y estilos compartidos |
| `CaptureEngine` | Capturas y captura con desplazamiento con ScreenCaptureKit |
| `MediaEncoding` | Grabación, audio, recorte y exportación a GIF |
| `AnnotationCanvas` | Editor de anotaciones y filtros de imagen |
| `MacSystemBridge` | Atajos, permisos, portapapeles, historial y reconocimiento de texto |
| `LakeshotUI` | Menú, paneles flotantes, ajustes y configuración inicial |

Más detalle en [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md).

---

## Hoja de ruta

- **v0.5.0-beta (actual):** captura con desplazamiento, recorte y exportación a GIF, atajos personalizables, capturas recientes, Auto-Redact, y DMG firmado y notarizado.
- **v1.0.0:** versión estable y Homebrew Cask.

---

## Licencia

Lakeshot es software libre bajo la **GNU General Public License v3.0**. Consulta [LICENSE](LICENSE).
