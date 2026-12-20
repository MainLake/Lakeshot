# Lakeshot (Español)

**Suite nativa, ultra rápida y open source de capturas y grabación de pantalla para macOS en Apple Silicon.**

> [Read documentation in English (README.md)](README.md)

Lakeshot unifica en una sola aplicación nativa para macOS la velocidad extrema de captura y edición rápida con la grabación avanzada de pantalla, captura de audio interno por aplicación y flujo de trabajo integrado con el ecosistema Apple (`< 25 MB` de RAM en reposo y `0.0%` de CPU inactiva).

---

## Características Principales

- **100% Nativa para Apple Silicon (`arm64` / M1 en adelante):** Diseñada para macOS 14.0+ aprovechando la memoria unificada (`Zero-Copy IOSurface`), `ScreenCaptureKit`, `Metal` y `VideoToolbox`.
- **Capturas de Pantalla de Alta Precisión:**
  - **Captura por Área** con congelamiento instantáneo (*freeze-frame*), mira de precisión con lupa a 120Hz y dimensiones exactas en píxeles.
  - **Captura de Ventana Individual y Multi-Ventana** con control de sombras nativas y transparencia.
  - **Pantalla Completa y Espacios de Trabajo / Múltiples Monitores**.
  - **OCR Offline** instantáneo (`Vision`) y **Capturas Flotantes (Pin)** siempre visibles.
- **Annotation Studio (Editor Rápido):** Flechas, formas, pasos numerados, texto, emojis, iconos, recorte, difuminado (*blur*), pixelado y borrado inteligente.
- **Grabación de Pantalla, Multi-Ventana y Audio Inteligente:**
  - Compresión directa por hardware (`HEVC` / `H.264`) ideal para reuniones y conferencias largas sin calentar la Mac.
  - **Grabación Simultánea de 2+ Ventanas:** Graba múltiples ventanas acomodadas lado a lado en vivo (*Composed Studio Video*) o genera **archivos de video independientes por ventana (Separate ISO Files)** listos para edición profesional de video.
  - **Efectos en Vivo:** Control para incluir u omitir el cursor, animación visual de clics (*Click Ripples*) y barra inferior en vivo con lo que vas escribiendo y tus atajos de teclado (*Keystroke & Typing HUD*).
  - **Audio Interno Filtrado por Aplicación** (graba únicamente Zoom, Google Meet, Teams o Safari ignorando otras notificaciones) sin instalar drivers virtuales externos.
  - Selector de múltiples micrófonos con mezcla inteligente por defecto (*Smart Mix*).
- **Integración Profunda y Movilidad Total en macOS:** Miniatura flotante en la esquina inferior derecha (*Quick Access Preview*) 100% reposicionable con barra de arrastre dedicada + **Drag & Drop** del archivo hacia cualquier app, **Capturas Fijas (Pin)** totalmente movibles con retorno directo al menú o al editor, envío por **AirDrop** y selector visual de ventanas (*Window Studio Picker*) que detecta incluso ventanas ocultas detrás de apps maximizadas.

---

## Arquitectura Modular (Clean Architecture)

Construida bajo **Clean Architecture Modular** con concurrencia estricta en Swift 6 (`Actors`, inyección explícita de dependencias y cero singletons globales mutables):

- `CoreDomain` — Entidades puras, casos de uso y protocolos desacoplados.
- `LakeshotDesignSystem` — Tokens visuales propios, superficies translúcidas y animaciones fluidas.
- `CaptureEngine` — Motor `ScreenCaptureKit` zero-copy para pantallas, áreas y ventanas.
- `MediaEncoding` — Codificación por hardware con `AVAssetWriter` + `VideoToolbox` y enrutamiento de audio.
- `AnnotationCanvas` — Capas vectoriales y filtros acelerados en GPU (`CoreImage` / `Metal`).
- `MacSystemBridge` — Atajos globales Carbon, permisos TCC, Drag & Drop, AirDrop y OCR.
- `LakeshotUI` — Paneles flotantes `NSPanel` en AppKit (apertura instantánea y liberación agresiva de RAM) combinados con vistas modernas en SwiftUI.

Documentación técnica detallada:
- Español: [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md)
- English: [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md)

---

## Requisitos y Compilación

- **Hardware:** Mac con procesador Apple Silicon (M1, M2, M3, M4 o superior)
- **Sistema Operativo:** macOS 14.0 (Sonoma) o superior
- **Herramientas:** Xcode 16+ / Swift 6.0+ (y opcionalmente `xcodegen`)

```bash
# Regenerar proyecto Xcode si cambia project.yml
xcodegen generate

# Compilar aplicación
xcodebuild -project Lakeshot.xcodeproj -scheme Lakeshot -configuration Debug build

# Ejecutar pruebas unitarias de los módulos
swift test --package-path Packages/LakeshotKit
```

---

## Licencia

Lakeshot es software libre y de código abierto distribuido bajo la licencia **GNU General Public License v3.0 (GPL-3.0)**. Consulta el archivo [LICENSE](LICENSE) para más detalles.
