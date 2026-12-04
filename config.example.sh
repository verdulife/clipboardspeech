# Plantilla de ajustes. Copia a config.sh y rellena el token.
# Permisos recomendados: chmod 600 config.sh

SPEECHIFY_TOKEN=
VOICE_ID="${VOICE_ID:-vega}"
MODEL="${MODEL:-simba-3.0}"
LANGUAGE="${LANGUAGE:-}"
SUMMARY="${SUMMARY:-off}"
MIN_CHARS_SUMMARY="${MIN_CHARS_SUMMARY:-400}"
TEXT_NORMALIZATION="${TEXT_NORMALIZATION:-true}"
OPENCODE_MODEL="${OPENCODE_MODEL:-opencode/deepseek-v4.1-flash-free}"

# Caracteres que incluye tu plan al mes, solo para dibujar la barra de la notificación.
# Vacío = automático (500.000 con simba-3.0/3.2, 333.000 con simba-3.5). 0 = ocultar la barra.
FREE_QUOTA_CHARS="${FREE_QUOTA_CHARS:-}"

# --- Opcionales: normalmente no hace falta tocarlas ---
NORMALIZE="${NORMALIZE:-on}"                        # on|off: colapsa espacios y marcas invisibles
SUMMARY_TIMEOUT="${SUMMARY_TIMEOUT:-25}"             # segundos antes de leer el texto tal cual
FALLBACK_CHARS="${FALLBACK_CHARS:-2500}"             # cuánto del original se lee si el resumen falla
MAX_CHARS="${MAX_CHARS:-19000}"                      # límite por petición del flujo de audio
MPV_CACHE="${MPV_CACHE:---cache=no}"                 # --cache=yes si oyes cortes
APP_NAME="${APP_NAME:-Clipboard Speech}"            # nombre en las notificaciones
NOTIFY_ICON="${NOTIFY_ICON:-audio-volume-high}"      # icono de las notificaciones

# Encargo que recibe el agente que resume. Por defecto pide el 20-40% del original.
SUMMARY_PROMPT="${SUMMARY_PROMPT:-Resume el siguiente texto en el MISMO idioma, conservando cifras, nombres, fechas y conclusiones. Sin markdown ni vinetas. Longitud: 20-40% del original. Devuelve solo el resumen.}"
MPV_SPEED="${MPV_SPEED:-1}"                            # 0.5-2.0, lo aplica el reproductor

# --- Solo si lo necesitas (descomenta y ajusta) ---
# BINDINGS_FILE="$HOME/.config/hypr/bindings.lua"      # dónde viven los atajos
# API_URL="https://api.speechify.ai/v1/audio/stream"   # endpoint de síntesis
# API_BASE="https://api.speechify.ai"                  # base para `usage` y `voices`
# MAX_INPUT=120000                                     # caracteres máximos leídos del portapapeles
# NOTIFY_TIMEOUT=4000                                  # ms que el aviso sigue en pantalla
# NOTIFY_ID=4711                                       # id fijo: cada aviso sustituye al anterior
# BAR_CELLS=8                                          # celdas de la barra de cuota
# BAR_FILLED="●"                                       # celda llena de la barra
# BAR_EMPTY="○"                                        # celda vacía de la barra
# BAR_GAP=1                                            # espacios entre celdas
# NATIVE_PROGRESS=0                                    # 1 = manda también int:value:$NOTIFY_PROGRESS (no estándar)
