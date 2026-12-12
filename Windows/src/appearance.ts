import definitions from "../../Sources/TokenBarCore/Themes/TokenBarSkins.json";

export const skinIDs = ["glass", "graphite", "midnight", "paper", "amber", "vfd", "swiss", "cyber", "celadon", "pop", "abyss"] as const;
export type SkinID = typeof skinIDs[number];
export type Skin = Omit<typeof definitions[number], "id"> & { id: SkinID };
export const skins = definitions as Skin[];

export interface Appearance {
  skin: SkinID;
  followsSystem: boolean;
  lightSkin: SkinID;
  darkSkin: SkinID;
  textureEnabled: boolean;
  compact: boolean;
}

export const defaultAppearance: Readonly<Appearance> = {
  skin: "graphite", followsSystem: false, lightSkin: "paper", darkSkin: "graphite", textureEnabled: true, compact: false,
};

export function readAppearance(value: unknown): Appearance {
  const saved = (value && typeof value === "object" ? value : {}) as Partial<Appearance>;
  const id = (candidate: SkinID | undefined, fallback: SkinID) =>
    candidate != null && skinIDs.includes(candidate) ? candidate : fallback;
  const flag = (candidate: boolean | undefined, fallback: boolean) => typeof candidate === "boolean" ? candidate : fallback;
  return {
    skin: id(saved.skin, defaultAppearance.skin),
    followsSystem: flag(saved.followsSystem, defaultAppearance.followsSystem),
    lightSkin: id(saved.lightSkin, defaultAppearance.lightSkin),
    darkSkin: id(saved.darkSkin, defaultAppearance.darkSkin),
    textureEnabled: flag(saved.textureEnabled, defaultAppearance.textureEnabled),
    compact: flag(saved.compact, defaultAppearance.compact),
  };
}

export function resolvedSkin(preferences: Readonly<Appearance>, dark: boolean) {
  const id = preferences.followsSystem ? (dark ? preferences.darkSkin : preferences.lightSkin) : preferences.skin;
  return skins.find(skin => skin.id === id) ?? skins[1];
}

export function selectSkin(preferences: Readonly<Appearance>, id: SkinID, dark: boolean): Appearance {
  const key = preferences.followsSystem ? (dark ? "darkSkin" : "lightSkin") : "skin";
  return { ...preferences, [key]: id };
}

export type LegacyTheme = "system" | "light" | "dark";

function luminance(color: string) {
  const weights = [.2126, .7152, .0722];
  return weights.reduce((total, weight, index) => {
    const channel = Number.parseInt(color.slice(index * 2 + 1, index * 2 + 3), 16) / 255;
    return total + weight * (channel <= .04045 ? channel / 12.92 : ((channel + .055) / 1.055) ** 2.4);
  }, 0);
}
export function contrastRatio(first: string, second: string) {
  const a = luminance(first), b = luminance(second);
  return (Math.max(a, b) + .05) / (Math.min(a, b) + .05);
}
function foreground(fill: string, primary: string, background: string) {
  return contrastRatio(fill, primary) > contrastRatio(fill, background) ? primary : background;
}

export function paintSkin(element: HTMLElement, skin: Skin, texture: boolean, legacyTheme: LegacyTheme, accent?: string) {
  const style = element.style;
  element.dataset.skin = skin.id;
  element.dataset.texture = texture ? skin.texture : "none";
  element.dataset.decoration = skin.decoration;
  element.dataset.sections = skin.sections;
  element.dataset.selection = skin.selection;
  element.dataset.chart = skin.chart;
  element.dataset.typeface = skin.typeface;
  element.dataset.theme = skin.dark === null ? legacyTheme : skin.dark ? "dark" : "light";
  const { colors, series } = skin;
  const tokens: Record<string, string> = {
    bg: colors.background, card: colors.surface, elevated: colors.elevated, text: colors.primary,
    muted: colors.secondary, accent: colors.accent, warning: colors.warning, danger: colors.danger,
    positive: colors.success, border: colors.border, divider: colors.divider, selected: colors.selected,
    hover: "color-mix(in srgb, var(--card) 91%, var(--text))",
    "on-selected": foreground(colors.selected, colors.primary, colors.background),
    "on-accent": foreground(colors.accent, colors.primary, colors.background),
    speed: colors.speed, line: colors.line, cost: colors.danger, tier: colors.badge,
    weekly: colors.line, "quota-session": colors.success, "radius-window": skin.windowRadius + "px",
    "radius-card": skin.cardRadius + "px", "radius-control": skin.controlRadius + "px",
    "radius-bar": skin.barRadius + "px", stroke: skin.stroke + "px", glow: skin.glow + "px",
    "texture-opacity": String(skin.textureOpacity),
  };
  series.forEach((color, index) => {
    tokens["series-" + index] = color;
    tokens["model-tone-" + index] = index === 0 ? colors.line : color;
  });
  for (const [key, value] of Object.entries(tokens)) {
    if (skin.id === "glass") style.removeProperty("--" + key);
    else style.setProperty("--" + key, value);
  }
  const speedSeries = [...new Set([colors.line, ...series])];
  for (let index = 0; index <= series.length; index++) {
    if (skin.id === "glass" || !speedSeries[index]) style.removeProperty("--speed-series-" + index);
    else style.setProperty("--speed-series-" + index, speedSeries[index]);
  }
  if (skin.id === "glass" && accent && /^#[0-9a-f]{6}$/i.test(accent)) style.setProperty("--accent", accent);
}
