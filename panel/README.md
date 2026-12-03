# ClipboardSpeech panel

Plugin de barra de Omarchy (`clipboardspeech.panel`) que pone un icono junto al
reloj y abre un panel con los ajustes de ClipboardSpeech: resumen, velocidad y
voz, más la cuota consumida.

El panel no habla con la API, no conoce el token y no escribe ficheros: cada
cambio se pide al script (`state`, `voices <locale>`, `set …`) y, después de
cada `set`, el panel relee `state` para mostrar lo que quedó guardado en
`settings.conf`.

## Ficheros

- `manifest.json` — manifiesto del plugin. El ajuste `scriptPath` vive en
  `barWidget.defaults` y `barWidget.schema`; se puede sobrescribir por widget en
  `~/.config/omarchy/shell.json`.
- `Panel.qml` — el icono de la barra y el panel (`KeyboardPanel`).

## Validar

```bash
omarchy plugin validate panel/
```

Comprueba el manifiesto (campos obligatorios, id, `entryPoints` que existan, sin
symlinks). No valida el QML: un error de QML aparece en el log de la shell al
cargar el plugin.

## Instalar y recargar

El plugin se enlaza desde `~/.config/omarchy/plugins/` y se registra en
`bar.layout` de `~/.config/omarchy/shell.json` (por ejemplo en `tray`). Guardar
cualquier fichero bajo `~/.config/omarchy/plugins/` recarga el código; si no
basta:

```bash
omarchy-shell shell rescanPlugins
```

## Recargar

Este plugin vive en el proyecto y se enlaza en `~/.config/omarchy/plugins/`, así que la
recarga en caliente no lo ve. Después de cualquier cambio:

```bash
omarchy restart shell
```
