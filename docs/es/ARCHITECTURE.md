# Arquitectura de Software e Ingeniería de Rendimiento de Lakeshot

## 1. Principios Arquitectónicos

Lakeshot está diseñado exclusivamente para **Apple Silicon (`arm64` — M1 en adelante)** sobre **macOS 14.0 (Sonoma)+**. Implementa **Clean Architecture Modular** con **Concurrencia Estricta de Swift 6** para garantizar:

1. **Menos de 25 MB de RAM en Reposo y 0.0% de CPU Inactiva:** Ninguna ventana ni árbol pesado de SwiftUI permanece vivo en memoria mientras la app espera en la barra de menú; los paneles flotantes (`NSPanel`) se crean bajo demanda y se destruyen por completo al cerrarse.
2. **Pipeline Zero-Copy en Memoria Unificada:** `ScreenCaptureKit` entrega buffers respaldados directamente en GPU (`IOSurface`), evitando copias innecesarias en CPU en pantallas Retina 4K/5K.
3. **Inversión Estricta de Dependencias:** `CoreDomain` no depende de `AppKit`, `SwiftUI`, `ScreenCaptureKit` ni `AVFoundation`. Todos los frameworks nativos viven encapsulados en adaptadores inyectados desde la raíz de composición (`LakeshotApp`).
4. **Cero Antipatrones ni Código Espagueti:**
   - Prohibidas las vistas gigantes con lógica de negocio mezclada.
   - Prohibidos los singletons globales mutables.
   - Toda captura, codificación y escritura en disco corre en `Actors` dedicados fuera del `@MainActor`.

---

## 2. Grafo de Módulos (`Packages/LakeshotKit`)

```text
LakeshotApp (Target Ejecutable — Raíz de Composición e Inyección de Dependencias)
 └── LakeshotUI (MenuBar, Quick Access NSPanel, Mira de Selección, Onboarding, Ajustes)
      ├── LakeshotDesignSystem (Tokens Visuales, Superficies Glass, Tipografía, Animaciones)
      ├── AnnotationCanvas (Capas Vectoriales, Blur/Pixelate en GPU con CoreImage/Metal)
      └── CoreDomain (Entidades, Casos de Uso y Protocolos)
           ▲
           ├── CaptureEngine (ScreenCaptureKit: Pantallas, Áreas, Ventanas y Multi-Ventana)
           ├── MediaEncoding (AVAssetWriter, VideoToolbox HEVC/H264, Audio por App y Micrófonos)
           └── MacSystemBridge (Atajos Globales Carbon, Permisos TCC, Drag&Drop, AirDrop, Vision OCR)
```

---

## 3. Estrategias de Rendimiento Extremo

### 3.1 Selección de Área con Congelamiento Instantáneo (Freeze-Frame)
Al presionar el atajo de captura por área, Lakeshot congela al instante la textura del monitor activo y pre-carga la geometría de las ventanas visibles (`CGWindowListCopyWindowInfo`) antes de mostrar el `NSPanel` sin bordes. La mira de precisión y la lupa a 120Hz leen directamente de la textura congelada sin latencia, permitiendo capturar incluso menús contextuales efímeros.

### 3.2 Video por Hardware y Audio Inteligente sin Desfase
- **VideoToolbox en Apple Silicon:** Compresión en los Media Engines dedicados (`HEVC` con bitrate adaptativo que ahorra espacio durante diapositivas estáticas en conferencias largas, o `H.264` universal).
- **Audio Interno por Aplicación:** `ScreenCaptureKit` filtra el audio de una aplicación específica (ej. Zoom, Google Meet, Safari) ignorando notificaciones externas sin necesidad de drivers virtuales.
- **Multi-Micrófono y Sincronización `CMTime`:** Detección en vivo de micrófonos con medidor de señal y alineación temporal exacta para evitar desfases en reuniones de varias horas.

### 3.3 Firma Oficial y Notarización con Apple Developer
Distribución directa firmada con **Developer ID Application + Hardened Runtime + Apple Notarization**, garantizando apertura sin advertencias de Gatekeeper y conservación de permisos TCC de pantalla y micrófono entre actualizaciones.
