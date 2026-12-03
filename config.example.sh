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
