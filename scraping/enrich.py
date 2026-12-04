# scraping/enrich.py
"""
Enriquecimiento de un item de noticia a partir de su URL.

El feed RSS trae un copete corto (~200 chars). Para que la IA (Groq) pueda
escribir una nota con contexto, y para tener imagen de portada, conviene
entrar a la nota original y extraer:

  - imagen de portada (og:image / twitter:image / primer <img>)
  - los primeros párrafos del cuerpo

Se aplica SOLO al item que se va a publicar (1 request por publicación),
no a los 30 del feed.
"""
import html as html_lib
import re
from typing import Any, Dict

import requests

# El import tiene que ser sin try/except: si `dom` falla adentro (por ejemplo
# porque falta scrapling o cambió de versión), un except ImportError lo tapaba y
# el log quedaba con "No module named 'dom'", que no dice nada del problema real.
if __package__:  # importado como paquete (cron_base / bot_telegram)
    from . import dom
else:  # pragma: no cover - corrida como script suelto
    import dom  # type: ignore

HEADERS = {
    "User-Agent": ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                   "AppleWebKit/537.36 (KHTML, like Gecko) "
                   "Chrome/124.0 Safari/537.36"),
    "Accept-Language": "es-AR,es;q=0.9",
}

_JUNK = re.compile(
    r"(cookies?|newsletter|suscrib|compartí|compartir|©|todos los derechos|"
    r"leer también|te interesa|seguir leyendo|fotograf[ií]as ilustrativas|"
    r"pexels|pixabay|licencia cc|contacto|aviso legal)",
    re.I,
)

# Ticker del sitio (clima, dólar, subte) — no es parte de la nota.
_TICKER = re.compile(
    r"(d[óo]lar oficial|estado del subte|blue a\s*\$|cotiza|"
    r"parcialmente nublado|despejado|d[óo]lar blue)",
    re.I,
)


def _clean(s: str) -> str:
    s = html_lib.unescape(s or "")
    s = re.sub(r"<[^>]+>", " ", s)
    return " ".join(s.split()).strip()


def _meta(page, *keys: str) -> str:
    for key in keys:
        tag = dom.primero(page, 'meta[property="%s"], meta[name="%s"]' % (key, key), adaptativo=False)
        if tag is not None:
            valor = dom.attr(tag, "content")
            if valor:
                return valor.strip()
    return ""


def _paragraphs(page) -> list:
    out = []
    for p in dom.css(page, "p", adaptativo=False):
        t = _clean(dom.texto(p))
        if len(t) < 90:
            continue
        if _JUNK.search(t) or _TICKER.search(t):
            continue
        if t.count("·") >= 2:
            continue
        out.append(t)
    return out


def _abs_img(url: str) -> str:
    """Ignora src relativos (no se pueden descargar)."""
    url = (url or "").strip()
    if url.startswith("//"):
        return "https:" + url
    if url.startswith("http://") or url.startswith("https://"):
        return url
    return ""


def _image(page) -> str:
    url = _meta(page, "og:image", "twitter:image", "twitter:image:src")
    if url:
        return _abs_img(url)
    img = dom.primero(page, "img", adaptativo=False)
    if img is not None:
        return _abs_img(dom.attr(img, "src") or dom.attr(img, "data-src"))
    return ""


def enrich_item(item: Dict[str, Any], timeout: int = 20) -> Dict[str, Any]:
    """
    Devuelve una copia del item con "imagen_url" y "descripcion" mejorados.
    Si algo falla, devuelve el item original (nunca rompe el pipeline).
    """
    url = (item.get("url") or "").strip()
    # Imagen del post (LinkedIn) como fallback si el artículo no da og:image
    fallback_img = (item.get("imagen_post") or "").strip()

    def _with_fallback(src: Dict[str, Any]) -> Dict[str, Any]:
        if fallback_img and not (src.get("imagen_url") or "").strip():
            out = dict(src)
            out["imagen_url"] = fallback_img
            return out
        return src

    if not url.startswith("http"):
        return _with_fallback(item)

    try:
        r = requests.get(url, headers=HEADERS, timeout=timeout)
        if r.status_code != 200:
            return _with_fallback(item)
        # requests decodifica como ISO-8859-1 cuando el servidor no declara
        # charset, y los sitios porteños mandan UTF-8 → texto con "Ã¡".
        if not r.encoding or r.encoding.lower() in ("iso-8859-1", "latin-1"):
            r.encoding = r.apparent_encoding or "utf-8"

        soup = dom.parsear(r.text, "enrich", url=url)

        enriched = dict(item)

        img = _image(soup) or fallback_img
        if img and not (item.get("imagen_url") or "").strip():
            enriched["imagen_url"] = img

        desc_actual = (item.get("descripcion") or "").strip()
        body = " ".join(_paragraphs(soup)[:3])
        if len(body) > len(desc_actual):
            enriched["descripcion"] = body[:1500]

        return enriched
    except Exception:
        return _with_fallback(item)
