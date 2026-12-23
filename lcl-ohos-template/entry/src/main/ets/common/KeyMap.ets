// OHOS KeyCode -> Linux evdev keycode.
// Source: BetterSH utils/KeyMap.ets (input-event-codes.h).
export const OH2EVDEV: Record<number, number> = {
  2000: 11, 2001: 2, 2002: 3, 2003: 4, 2004: 5,
  2005: 6, 2006: 7, 2007: 8, 2008: 9, 2009: 10,
  2012: 103, 2013: 108, 2014: 105, 2015: 106,
  2017: 30, 2018: 48, 2019: 46, 2020: 32, 2021: 18,
  2022: 33, 2023: 34, 2024: 35, 2025: 23, 2026: 36,
  2027: 37, 2028: 38, 2029: 50, 2030: 49, 2031: 24,
  2032: 25, 2033: 16, 2034: 19, 2035: 31, 2036: 20,
  2037: 22, 2038: 47, 2039: 17, 2040: 45, 2041: 21,
  2042: 44,
  2043: 51, 2044: 52, 2045: 56, 2046: 100, 2047: 42,
  2048: 54, 2049: 15, 2050: 57, 2054: 28, 2055: 14,
  2056: 41, 2057: 12, 2058: 13, 2059: 26, 2060: 27,
  2061: 43, 2062: 39, 2063: 40, 2064: 53,
  2068: 104, 2069: 109, 2070: 1, 2071: 111,
  2081: 102, 2082: 107, 2083: 110,
  2072: 29, 2073: 97, 2074: 58, 2076: 125, 2077: 126,
  2090: 59, 2091: 60, 2092: 61, 2093: 62,
  2094: 63, 2095: 64, 2096: 65, 2097: 66,
  2098: 67, 2099: 68, 2100: 87, 2101: 88,
  2102: 69,
};

export const MOD_SHIFT: number = 1 << 0;
export const MOD_CAPS: number = 1 << 1;
export const MOD_CTRL: number = 1 << 2;
export const MOD_ALT: number = 1 << 3;
export const MOD_NUM: number = 1 << 4;
export const MOD_SUPER: number = 1 << 6;

export const BTN_LEFT: number = 0x110;
export const BTN_RIGHT: number = 0x111;
export const BTN_MIDDLE: number = 0x112;

export function mapMouseButton(b: number): number {
  switch (b) {
    case 1: return BTN_LEFT;
    case 2: return BTN_RIGHT;
    case 4: return BTN_MIDDLE;
    default: return BTN_LEFT;
  }
}

// OHOS keycode -> Unicode character (US layout).  Used only to suppress the
// physical-key copy of a character that the IME already delivered through
// insertText.
export function ohosKeyToUnicode(kc: number, shift: boolean): number {
  if (kc === 2000) return shift ? ')'.charCodeAt(0) : '0'.charCodeAt(0);
  if (kc >= 2001 && kc <= 2009) {
    const base = String.fromCharCode('1'.charCodeAt(0) + (kc - 2001));
    if (!shift) return base.charCodeAt(0);
    const up = '!@#$%^&*(';
    return up.charCodeAt(kc - 2001);
  }
  if (kc === 2010) return '*'.charCodeAt(0);
  if (kc === 2011) return '#'.charCodeAt(0);
  if (kc >= 2017 && kc <= 2042) {
    const base = String.fromCharCode('a'.charCodeAt(0) + (kc - 2017));
    return shift ? base.toUpperCase().charCodeAt(0) : base.charCodeAt(0);
  }
  if (kc === 2043) return shift ? '<'.charCodeAt(0) : ','.charCodeAt(0);
  if (kc === 2044) return shift ? '>'.charCodeAt(0) : '.'.charCodeAt(0);
  if (kc === 2050) return ' '.charCodeAt(0);
  if (kc === 2056) return shift ? '~'.charCodeAt(0) : '`'.charCodeAt(0);
  if (kc === 2057) return shift ? '_'.charCodeAt(0) : '-'.charCodeAt(0);
  if (kc === 2058) return shift ? '+'.charCodeAt(0) : '='.charCodeAt(0);
  if (kc === 2059) return shift ? '{'.charCodeAt(0) : '['.charCodeAt(0);
  if (kc === 2060) return shift ? '}'.charCodeAt(0) : ']'.charCodeAt(0);
  if (kc === 2061) return shift ? '|'.charCodeAt(0) : '\\'.charCodeAt(0);
  if (kc === 2062) return shift ? ':'.charCodeAt(0) : ';'.charCodeAt(0);
  if (kc === 2063) return shift ? '"'.charCodeAt(0) : '\''.charCodeAt(0);
  if (kc === 2064) return shift ? '?'.charCodeAt(0) : '/'.charCodeAt(0);
  if (kc === 2065) return '@'.charCodeAt(0);
  if (kc === 2066) return '+'.charCodeAt(0);
  return 0;
}
