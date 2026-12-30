import math
import struct
import zlib

# --- Color Palette (GitHub Dark / Genesis Gold) ---
Color = tuple[int, int, int]

COLOR_BG: Color = (13, 17, 23)
COLOR_CARD: Color = (22, 27, 34)
COLOR_GRID: Color = (33, 38, 45)
COLOR_BORDER: Color = (48, 54, 61)
COLOR_GOLD: Color = (245, 184, 46)
COLOR_CYAN: Color = (56, 189, 248)
COLOR_EMERALD: Color = (52, 211, 153)
COLOR_RED: Color = (248, 113, 113)
COLOR_TEXT: Color = (230, 237, 243)
COLOR_MUTED: Color = (139, 148, 158)

# --- Built-In 5x7 Bitmap Font (Uppercase, Digits, Symbols) ---
_FONT_5X7: dict[str, tuple[str, ...]] = {
    " ": ("00000", "00000", "00000", "00000", "00000", "00000", "00000"),
    "A": ("01110", "10001", "10001", "11111", "10001", "10001", "10001"),
    "B": ("11110", "10001", "10001", "11110", "10001", "10001", "11110"),
    "C": ("01110", "10001", "10000", "10000", "10000", "10001", "01110"),
    "D": ("11110", "10001", "10001", "10001", "10001", "10001", "11110"),
    "E": ("11111", "10000", "10000", "11110", "10000", "10000", "11111"),
    "F": ("11111", "10000", "10000", "11110", "10000", "10000", "10000"),
    "G": ("01110", "10001", "10000", "10111", "10001", "10001", "01111"),
    "H": ("10001", "10001", "10001", "11111", "10001", "10001", "10001"),
    "I": ("01110", "00100", "00100", "00100", "00100", "00100", "01110"),
    "J": ("00111", "00010", "00010", "00010", "10010", "10010", "01100"),
    "K": ("10001", "10010", "10100", "11000", "10100", "10010", "10001"),
    "L": ("10000", "10000", "10000", "10000", "10000", "10000", "11111"),
    "M": ("10001", "11011", "10101", "10101", "10001", "10001", "10001"),
    "N": ("10001", "11001", "10101", "10011", "10001", "10001", "10001"),
    "O": ("01110", "10001", "10001", "10001", "10001", "10001", "01110"),
    "P": ("11110", "10001", "10001", "11110", "10000", "10000", "10000"),
    "Q": ("01110", "10001", "10001", "10001", "10101", "10010", "01101"),
    "R": ("11110", "10001", "10001", "11110", "10100", "10010", "10001"),
    "S": ("01111", "10000", "10000", "01110", "00001", "00001", "11110"),
    "T": ("11111", "00100", "00100", "00100", "00100", "00100", "00100"),
    "U": ("10001", "10001", "10001", "10001", "10001", "10001", "01110"),
    "V": ("10001", "10001", "10001", "10001", "10001", "01010", "00100"),
    "W": ("10001", "10001", "10001", "10101", "10101", "11011", "10001"),
    "X": ("10001", "10001", "01010", "00100", "01010", "10001", "10001"),
    "Y": ("10001", "10001", "01010", "00100", "00100", "00100", "00100"),
    "Z": ("11111", "00001", "00010", "00100", "01000", "10000", "11111"),
    "0": ("01110", "10001", "10011", "10101", "11001", "10001", "01110"),
    "1": ("00100", "01100", "00100", "00100", "00100", "00100", "01110"),
    "2": ("01110", "10001", "00001", "00110", "01000", "10000", "11111"),
    "3": ("11110", "00001", "00001", "01110", "00001", "00001", "11110"),
    "4": ("00010", "00110", "01010", "10010", "11111", "00010", "00010"),
    "5": ("11111", "10000", "11110", "00001", "00001", "10001", "01110"),
    "6": ("01110", "10000", "11110", "10001", "10001", "10001", "01110"),
    "7": ("11111", "00001", "00010", "00100", "01000", "01000", "01000"),
    "8": ("01110", "10001", "10001", "01110", "10001", "10001", "01110"),
    "9": ("01110", "10001", "10001", "01111", "00001", "00010", "01100"),
    ".": ("00000", "00000", "00000", "00000", "00000", "01100", "01100"),
    ",": ("00000", "00000", "00000", "00000", "00100", "00100", "01000"),
    ":": ("00000", "01100", "01100", "00000", "01100", "01100", "00000"),
    "-": ("00000", "00000", "00000", "11111", "00000", "00000", "00000"),
    "+": ("00000", "00100", "00100", "11111", "00100", "00100", "00000"),
    "/": ("00001", "00010", "00010", "00100", "01000", "01000", "10000"),
    "%": ("11001", "11010", "00010", "00100", "01000", "01011", "10011"),
    "(": ("00010", "00100", "01000", "01000", "01000", "00100", "00010"),
    ")": ("01000", "00100", "00010", "00010", "00010", "00100", "01000"),
    "|": ("00100", "00100", "00100", "00100", "00100", "00100", "00100"),
    "_": ("00000", "00000", "00000", "00000", "00000", "00000", "11111"),
    ">": ("10000", "01000", "00100", "00010", "00100", "01000", "10000"),
    "<": ("00001", "00010", "00100", "01000", "00100", "00010", "00001"),
    "=": ("00000", "00000", "11111", "00000", "11111", "00000", "00000"),
    "!": ("00100", "00100", "00100", "00100", "00100", "00000", "00100"),
    "?": ("01110", "10001", "00010", "00100", "00100", "00000", "00100"),
    "@": ("01110", "10001", "10111", "10101", "10110", "10000", "01110"),
    "#": ("01010", "11111", "01010", "01010", "11111", "01010", "00000"),
}

_SHORT_SUFFIXES = (
    "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc",
    "Ud", "Dd", "Td", "Qad", "Qid", "Sxd", "Spd", "Ocd", "Nod", "Vg",
)


# --- Pixel Canvas & PNG Encoder ---
class _Canvas:
    def __init__(self, width: int, height: int, bg: Color = COLOR_BG) -> None:
        self.width = int(width)
        self.height = int(height)
        self.buf = bytearray(bytes(bg) * (self.width * self.height))

    def set_px(self, x: int, y: int, color: Color) -> None:
        if 0 <= x < self.width and 0 <= y < self.height:
            idx = (y * self.width + x) * 3
            self.buf[idx] = color[0]
            self.buf[idx + 1] = color[1]
            self.buf[idx + 2] = color[2]

    def blend_px(self, x: int, y: int, color: Color, alpha: float) -> None:
        if 0 <= x < self.width and 0 <= y < self.height:
            a = max(0.0, min(1.0, alpha))
            inv = 1.0 - a
            idx = (y * self.width + x) * 3
            self.buf[idx] = int(self.buf[idx] * inv + color[0] * a)
            self.buf[idx + 1] = int(self.buf[idx + 1] * inv + color[1] * a)
            self.buf[idx + 2] = int(self.buf[idx + 2] * inv + color[2] * a)

    def fill_rect(self, x0: int, y0: int, w: int, h: int, color: Color) -> None:
        xs = max(0, x0)
        xe = min(self.width, x0 + w)
        ys = max(0, y0)
        ye = min(self.height, y0 + h)
        if xs >= xe or ys >= ye:
            return
        row_bytes = bytes(color) * (xe - xs)
        span = len(row_bytes)
        for y in range(ys, ye):
            start = (y * self.width + xs) * 3
            self.buf[start : start + span] = row_bytes

    def draw_rect_border(self, x0: int, y0: int, w: int, h: int, color: Color) -> None:
        self.fill_rect(x0, y0, w, 1, color)
        self.fill_rect(x0, y0 + h - 1, w, 1, color)
        self.fill_rect(x0, y0, 1, h, color)
        self.fill_rect(x0 + w - 1, y0, 1, h, color)

    def draw_hline_dashed(
        self,
        x0: int,
        x1: int,
        y: int,
        color: Color,
        dash: int = 6,
        gap: int = 4,
    ) -> None:
        if not (0 <= y < self.height):
            return
        x = x0
        step = max(1, dash + gap)
        while x <= x1:
            end = min(x1, x + dash - 1)
            for px in range(x, end + 1):
                self.set_px(px, y, color)
            x += step

    def draw_line(
        self,
        x0: float,
        y0: float,
        x1: float,
        y1: float,
        color: Color,
        thickness: int = 2,
    ) -> None:
        dx = x1 - x0
        dy = y1 - y0
        steps = max(1, int(max(abs(dx), abs(dy)) * 1.2))
        radius = max(0, thickness // 2)
        for i in range(steps + 1):
            t = i / steps
            cx = int(round(x0 + dx * t))
            cy = int(round(y0 + dy * t))
            if thickness <= 1:
                self.set_px(cx, cy, color)
            else:
                for ox in range(-radius, radius + 1):
                    for oy in range(-radius, radius + 1):
                        if ox * ox + oy * oy <= radius * radius + 1:
                            self.set_px(cx + ox, cy + oy, color)

    def draw_dot(self, cx: int, cy: int, radius: int, color: Color) -> None:
        r2 = radius * radius
        for oy in range(-radius, radius + 1):
            for ox in range(-radius, radius + 1):
                if ox * ox + oy * oy <= r2:
                    self.set_px(cx + ox, cy + oy, color)

    def draw_area_under_polyline(
        self,
        points: list[tuple[float, float]],
        baseline_y: int,
        color: Color,
        alpha: float = 0.14,
    ) -> None:
        if len(points) < 2:
            return
        for i in range(len(points) - 1):
            x0, y0 = points[i]
            x1, y1 = points[i + 1]
            ix0 = int(round(x0))
            ix1 = int(round(x1))
            if ix1 < ix0:
                ix0, ix1 = ix1, ix0
                y0, y1 = y1, y0
            span = max(1, ix1 - ix0)
            for x in range(ix0, ix1 + 1):
                t = (x - ix0) / span
                top_y = int(round(y0 + (y1 - y0) * t))
                for y in range(max(0, top_y), min(self.height, baseline_y)):
                    self.blend_px(x, y, color, alpha)

    def draw_text(
        self,
        x: int,
        y: int,
        text: str,
        color: Color = COLOR_TEXT,
        scale: int = 1,
    ) -> int:
        cx = x
        s = max(1, int(scale))
        for ch in str(text or "").upper():
            glyph = _FONT_5X7.get(ch) or _FONT_5X7["?"]
            for row_idx, row in enumerate(glyph):
                for col_idx, bit in enumerate(row):
                    if bit == "1":
                        if s == 1:
                            self.set_px(cx + col_idx, y + row_idx, color)
                        else:
                            self.fill_rect(cx + col_idx * s, y + row_idx * s, s, s, color)
            cx += 6 * s
        return cx

    def to_png_bytes(self) -> bytes:
        stride = self.width * 3
        raw = bytearray((stride + 1) * self.height)
        for y in range(self.height):
            dst = y * (stride + 1)
            src = y * stride
            raw[dst] = 0
            raw[dst + 1 : dst + 1 + stride] = self.buf[src : src + stride]

        compressed = zlib.compress(bytes(raw), level=6)

        def _chunk(chunk_type: bytes, data: bytes) -> bytes:
            crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
            return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)

        ihdr = struct.pack(">IIBBBBB", self.width, self.height, 8, 2, 0, 0, 0)
        return (
            b"\x89PNG\r\n\x1a\n"
            + _chunk(b"IHDR", ihdr)
            + _chunk(b"IDAT", compressed)
            + _chunk(b"IEND", b"")
        )


# --- Numeric & Series Helpers ---
def _safe_float(val: object, default: float = 0.0) -> float:
    if val is None or isinstance(val, bool):
        return default
    try:
        num = float(val)  # type: ignore[arg-type]
        if math.isnan(num) or math.isinf(num):
            return default
        return num
    except (TypeError, ValueError):
        return default


def _format_compact(val: float) -> str:
    sign = "-" if val < 0 else ""
    abs_num = abs(val)
    if abs_num < 1000:
        if abs_num == int(abs_num):
            return f"{sign}{int(abs_num)}"
        return f"{sign}{abs_num:.1f}"
    idx = 0
    while abs_num >= 1000.0 and idx < len(_SHORT_SUFFIXES) - 1:
        abs_num /= 1000.0
        idx += 1
    suffix = _SHORT_SUFFIXES[idx].upper()
    if abs_num >= 100:
        return f"{sign}{abs_num:.0f}{suffix}"
    if abs_num >= 10:
        return f"{sign}{abs_num:.1f}{suffix}"
    return f"{sign}{abs_num:.2f}{suffix}"


def _series_stats(values: list[float]) -> tuple[float, float, float]:
    if not values:
        return 0.0, 0.0, 0.0
    return min(values), sum(values) / len(values), values[-1]


def _draw_collecting_card(title: str, subtitle: str, width: int = 720, height: int = 360) -> bytes:
    c = _Canvas(width, height, COLOR_BG)
    pad = 16
    c.fill_rect(pad, pad, width - pad * 2, height - pad * 2, COLOR_CARD)
    c.draw_rect_border(pad, pad, width - pad * 2, height - pad * 2, COLOR_BORDER)
    c.fill_rect(pad, pad, width - pad * 2, 4, COLOR_GOLD)
    c.draw_text(pad + 20, pad + 20, title[:38], COLOR_TEXT, scale=2)
    c.draw_hline_dashed(pad + 20, width - pad - 20, height // 2 - 22, COLOR_GRID)
    c.draw_text(width // 2 - 126, height // 2 - 4, "COLLECTING DATA", COLOR_GOLD, scale=3)
    c.draw_text(pad + 20, height // 2 + 44, subtitle[:52], COLOR_MUTED, scale=2)
    return c.to_png_bytes()


def _extract_entry_stat(entry: dict, stat: str) -> float | None:
    if not isinstance(entry, dict):
        return None
    stat_l = stat.lower()
    stat_u = stat.upper()
    candidates = (entry,)
    nested_stats = entry.get("stats")
    if isinstance(nested_stats, dict):
        candidates = (nested_stats, entry)
    for src in candidates:
        for key in (stat, stat_l, stat_u):
            if key in src and src[key] is not None and not isinstance(src[key], bool):
                try:
                    num = float(src[key])  # type: ignore[arg-type]
                except (TypeError, ValueError):
                    continue
                if math.isfinite(num):
                    return num
    return None


# --- Public Chart Renderers ---
def render_pc_telemetry_chart_png(
    ram_series: list[float] | list[int] | None,
    cpu_series: list[float] | list[int] | None,
    title: str = "PC TELEMETRY (LIVE)",
) -> bytes:
    ram = [max(0.0, min(100.0, _safe_float(v))) for v in (ram_series or [])]
    cpu = [max(0.0, min(100.0, _safe_float(v))) for v in (cpu_series or [])]
    n = max(len(ram), len(cpu))
    if n < 2:
        return _draw_collecting_card(title, "NEED AT LEAST 2 TELEMETRY SAMPLES")

    width, height = 760, 400
    pad = 16
    plot_x = 68
    plot_y = 78
    plot_w = width - plot_x - 36
    plot_h = height - plot_y - 94

    c = _Canvas(width, height, COLOR_BG)
    c.fill_rect(pad, pad, width - pad * 2, height - pad * 2, COLOR_CARD)
    c.draw_rect_border(pad, pad, width - pad * 2, height - pad * 2, COLOR_BORDER)
    c.fill_rect(pad, pad, width - pad * 2, 4, COLOR_CYAN)

    c.draw_text(34, 34, title[:40], COLOR_TEXT, scale=2)
    c.draw_text(width - 178, 36, f"SAMPLES: {n}", COLOR_MUTED, scale=1)

    for pct in (0, 20, 40, 60, 80, 100):
        gy = plot_y + int(round((1.0 - pct / 100.0) * plot_h))
        if pct == 80:
            c.draw_hline_dashed(plot_x, plot_x + plot_w, gy, COLOR_RED, dash=7, gap=5)
            c.draw_text(plot_x + plot_w - 58, gy - 10, "WARN 80%", COLOR_RED, scale=1)
        else:
            c.fill_rect(plot_x, gy, plot_w, 1, COLOR_GRID)
        c.draw_text(28, gy - 3, f"{pct:3d}%", COLOR_MUTED, scale=1)

    c.fill_rect(plot_x, plot_y, 1, plot_h, COLOR_BORDER)

    def _to_points(vals: list[float]) -> list[tuple[float, float]]:
        if not vals:
            return []
        if len(vals) == 1:
            py = plot_y + (1.0 - vals[0] / 100.0) * plot_h
            return [(float(plot_x), py), (float(plot_x + plot_w), py)]
        step_x = plot_w / (len(vals) - 1)
        return [
            (plot_x + idx * step_x, plot_y + (1.0 - v / 100.0) * plot_h)
            for idx, v in enumerate(vals)
        ]

    ram_pts = _to_points(ram)
    cpu_pts = _to_points(cpu)
    baseline_y = plot_y + plot_h

    if ram_pts:
        c.draw_area_under_polyline(ram_pts, baseline_y, COLOR_CYAN, alpha=0.14)
        for i in range(len(ram_pts) - 1):
            c.draw_line(ram_pts[i][0], ram_pts[i][1], ram_pts[i + 1][0], ram_pts[i + 1][1], COLOR_CYAN, thickness=2)
        c.draw_dot(int(round(ram_pts[-1][0])), int(round(ram_pts[-1][1])), 4, COLOR_CYAN)

    if cpu_pts:
        c.draw_area_under_polyline(cpu_pts, baseline_y, COLOR_GOLD, alpha=0.12)
        for i in range(len(cpu_pts) - 1):
            c.draw_line(cpu_pts[i][0], cpu_pts[i][1], cpu_pts[i + 1][0], cpu_pts[i + 1][1], COLOR_GOLD, thickness=2)
        c.draw_dot(int(round(cpu_pts[-1][0])), int(round(cpu_pts[-1][1])), 4, COLOR_GOLD)

    r_min, r_avg, r_now = _series_stats(ram)
    c_min, c_avg, c_now = _series_stats(cpu)

    leg_y = height - 66
    c.fill_rect(34, leg_y, width - 68, 42, COLOR_BG)
    c.draw_rect_border(34, leg_y, width - 68, 42, COLOR_BORDER)

    c.fill_rect(48, leg_y + 12, 12, 4, COLOR_CYAN)
    c.draw_text(68, leg_y + 10, f"RAM  MIN:{r_min:.0f}% AVG:{r_avg:.0f}% NOW:{r_now:.0f}%", COLOR_CYAN, scale=1)

    c.fill_rect(48, leg_y + 27, 12, 4, COLOR_GOLD)
    c.draw_text(68, leg_y + 25, f"CPU  MIN:{c_min:.0f}% AVG:{c_avg:.0f}% NOW:{c_now:.0f}%", COLOR_GOLD, scale=1)

    c.fill_rect(width - 210, leg_y + 19, 12, 2, COLOR_RED)
    c.draw_text(width - 190, leg_y + 16, "80% THRESHOLD", COLOR_RED, scale=1)

    return c.to_png_bytes()


VALID_GROWTH_STATS: tuple[str, ...] = ("tp", "fs", "bt", "pp", "tokens", "shards")


def resolve_spts_growth_stat(
    entries: list[dict] | None,
    requested: str = "auto",
    active_stat: str | None = None,
) -> str:
    req = str(requested or "auto").strip().lower()
    if req in VALID_GROWTH_STATS:
        return req

    act = str(active_stat or "").strip().lower()
    candidates: list[str] = []
    if act in VALID_GROWTH_STATS and act != "tp":
        candidates.append(act)
    for fallback in ("bt", "pp", "fs", "tokens", "shards", "tp"):
        if fallback not in candidates:
            candidates.append(fallback)

    clean_entries = [e for e in (entries or []) if isinstance(e, dict)]
    for cand in candidates:
        vals: list[float] = []
        for entry in clean_entries:
            v = _extract_entry_stat(entry, cand)
            if v is not None:
                vals.append(v)
        if len(vals) >= 2 and max(vals) > min(vals):
            return cand

    return act if act in VALID_GROWTH_STATS else "tp"


def render_spts_growth_chart_png(
    entries: list[dict] | None,
    stat: str = "tp",
    title: str = "SPTS GROWTH",
    active_stat: str | None = None,
) -> bytes:
    clean_entries = [e for e in (entries or []) if isinstance(e, dict)]
    raw_stat = str(stat or "tp").strip().lower()
    if raw_stat == "auto":
        stat_key = resolve_spts_growth_stat(clean_entries, "auto", active_stat)
    else:
        stat_key = raw_stat
    values: list[float] = []
    valid_entries: list[dict] = []
    for entry in clean_entries:
        val = _extract_entry_stat(entry, stat_key)
        if val is not None:
            values.append(val)
            valid_entries.append(entry)

    if len(values) < 2:
        return _draw_collecting_card(f"{title} ({stat_key.upper()})", "WAITING FOR 2+ GROWTH HISTORY ENTRIES")

    width, height = 760, 400
    pad = 16
    plot_x = 84
    plot_y = 78
    plot_w = width - plot_x - 36
    plot_h = height - plot_y - 102

    c = _Canvas(width, height, COLOR_BG)
    c.fill_rect(pad, pad, width - pad * 2, height - pad * 2, COLOR_CARD)
    c.draw_rect_border(pad, pad, width - pad * 2, height - pad * 2, COLOR_BORDER)
    c.fill_rect(pad, pad, width - pad * 2, 4, COLOR_GOLD)

    start_val = _safe_float(values[0], 0.0)
    latest_val = _safe_float(values[-1], 0.0)
    delta_abs = latest_val - start_val
    delta_pct = ((delta_abs / start_val) * 100.0) if start_val > 0 else 0.0
    if not math.isfinite(delta_pct):
        delta_pct = 0.0
    trend_color = COLOR_EMERALD if delta_abs >= 0 else COLOR_RED
    sign = "+" if delta_abs >= 0 else ""

    c.draw_text(34, 34, f"{title[:28]} ({stat_key.upper()})", COLOR_TEXT, scale=2)
    c.draw_text(width - 210, 36, f"DELTA: {sign}{delta_pct:.1f}%", trend_color, scale=2)

    v_min = _safe_float(min(values), 0.0)
    v_max = _safe_float(max(values), 0.0)
    v_span = v_max - v_min
    if not math.isfinite(v_span) or v_span <= 0:
        v_min = max(0.0, v_min * 0.9)
        v_max = v_max * 1.1 if v_max > 0 else 1.0
        v_span = max(1e-9, v_max - v_min)

    for idx in range(5):
        frac = idx / 4.0
        gy = plot_y + int(round((1.0 - frac) * plot_h))
        label_val = v_min + v_span * frac
        c.fill_rect(plot_x, gy, plot_w, 1, COLOR_GRID)
        c.draw_text(26, gy - 3, _format_compact(label_val)[:8], COLOR_MUTED, scale=1)

    c.fill_rect(plot_x, plot_y, 1, plot_h, COLOR_BORDER)

    step_x = plot_w / (len(values) - 1)
    pts = [
        (plot_x + i * step_x, plot_y + (1.0 - (v - v_min) / v_span) * plot_h)
        for i, v in enumerate(values)
    ]
    c.draw_area_under_polyline(pts, plot_y + plot_h, COLOR_EMERALD, alpha=0.16)
    for i in range(len(pts) - 1):
        c.draw_line(pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1], COLOR_GOLD, thickness=2)
    c.draw_dot(int(round(pts[0][0])), int(round(pts[0][1])), 4, COLOR_CYAN)
    c.draw_dot(int(round(pts[-1][0])), int(round(pts[-1][1])), 5, trend_color)

    shards_start = _extract_entry_stat(valid_entries[0], "shards")
    shards_end = _extract_entry_stat(valid_entries[-1], "shards")
    kill_series = [
        k for k in (_extract_entry_stat(e, "kills") for e in valid_entries) if k is not None
    ]

    shards_txt = "N/A"
    if shards_end is not None:
        sd = shards_end - (shards_start or 0.0)
        shards_txt = f"{_format_compact(shards_end)} ({'+' if sd >= 0 else ''}{_format_compact(sd)})"

    kills_txt = "N/A"
    if kill_series:
        kills_end = kill_series[-1]
        kd = 0.0
        for prev_k, curr_k in zip(kill_series, kill_series[1:]):
            if curr_k >= prev_k:
                kd += curr_k - prev_k
            else:
                kd += max(0.0, curr_k)
        kills_txt = f"{_format_compact(kills_end)} (+{_format_compact(kd)})"

    sum_y = height - 74
    c.fill_rect(34, sum_y, width - 68, 50, COLOR_BG)
    c.draw_rect_border(34, sum_y, width - 68, 50, COLOR_BORDER)

    c.draw_text(48, sum_y + 11, f"START: {_format_compact(start_val)}", COLOR_CYAN, scale=1)
    c.draw_text(210, sum_y + 11, f"LATEST: {_format_compact(latest_val)}", COLOR_GOLD, scale=1)
    c.draw_text(390, sum_y + 11, f"SAMPLES: {len(values)}", COLOR_MUTED, scale=1)
    c.draw_text(48, sum_y + 29, f"SHARDS: {shards_txt}", COLOR_EMERALD, scale=1)
    c.draw_text(340, sum_y + 29, f"KILLS: {kills_txt}", COLOR_TEXT, scale=1)

    return c.to_png_bytes()
