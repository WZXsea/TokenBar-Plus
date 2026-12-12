import { el, svg } from "./dom";
import { defaultAppearance, paintSkin, resolvedSkin, selectSkin, skins, type Appearance, type LegacyTheme, type SkinID } from "./appearance";

function sample() {
  const preview = el("span", "skin-preview skin-surface");
  preview.setAttribute("aria-hidden", "true");
  const row = el("span", "skin-preview-row");
  const tabs = el("span", "skin-preview-tabs");
  tabs.append(el("span", "", "Codex"), el("span", "", "全部"));
  row.append(tabs, el("span", "skin-preview-rate", "48.2"));
  const chart = svg("svg", { viewBox: "0 0 124 27", preserveAspectRatio: "none", class: "skin-preview-chart" });
  chart.append(svg("path", { d: "M0 26H124 M0 12H124", class: "skin-preview-grid" }),
    svg("path", { d: "M0 21L18 22L28 13L45 17L62 9L75 13L91 4L105 7L124 1", class: "speed-line" }),
    svg("path", { d: "M0 21H18V22H28V13H45V17H62V9H75V13H91V4H105V7H124V1", class: "speed-line speed-steps" }),
    svg("circle", { cx: 117, cy: 5, r: 2, fill: "var(--line, var(--accent))" }));
  const progress = el("span", "skin-preview-progress");
  progress.append(el("span"), el("span"), el("span"));
  preview.append(row, chart, progress);
  return preview;
}

export function appearanceSettings(
  get: () => Readonly<Appearance>,
  apply: (value: Appearance) => void,
  dark: () => boolean,
  classicStyle: () => { theme: LegacyTheme; accent?: string },
) {
  const content = el("div", "appearance-settings");
  const gallery = el("div", "skin-gallery");
  gallery.setAttribute("role", "group");
  gallery.setAttribute("aria-label", "面板皮肤");
  const cards = skins.map(skin => {
    const option = el("button", "skin-option");
    option.type = "button";
    option.dataset.chooseSkin = skin.id;
    option.title = skin.summary;
    const preview = sample();
    const colors = el("span", "skin-preview-swatches");
    colors.setAttribute("aria-hidden", "true");
    for (const value of [skin.colors.accent, skin.colors.line, skin.colors.warning, skin.colors.primary]) {
      const chip = el("i");
      chip.style.backgroundColor = value;
      colors.append(chip);
    }
    option.append(preview, el("span", "skin-name", skin.name), el("span", "skin-subtitle", skin.englishName), colors);
    option.addEventListener("click", () => apply(selectSkin(get(), skin.id, dark())));
    gallery.append(option);
    return { skin, option, preview };
  });
  function checkbox(label: string, key: "followsSystem" | "textureEnabled" | "compact") {
    const row = el("label", "field check-field");
    const control = el("input");
    control.type = "checkbox";
    control.name = key;
    control.addEventListener("change", () => apply({ ...get(), [key]: control.checked }));
    row.append(el("span", "", label), control);
    return { row, control };
  }
  function select(label: string, key: "lightSkin" | "darkSkin") {
    const row = el("label", "field");
    const control = el("select");
    control.name = key;
    for (const skin of skins) {
      const option = el("option", "", skin.name);
      option.value = skin.id;
      control.append(option);
    }
    control.addEventListener("change", () => apply({ ...get(), [key]: control.value as SkinID }));
    row.append(el("span", "", label), control);
    return { row, control };
  }
  const followsSystem = checkbox("跟随系统明暗", "followsSystem");
  const texture = checkbox("显示背景纹理", "textureEnabled");
  const compact = checkbox("紧凑外观", "compact");
  const light = select("浅色模式的皮肤", "lightSkin");
  const night = select("深色模式的皮肤", "darkSkin");
  const pair = el("div", "skin-mode-pair");
  pair.append(light.row, night.row);
  const reset = el("button", "small skin-reset", "恢复默认外观");
  reset.dataset.resetAppearance = "";
  reset.type = "button";
  reset.addEventListener("click", () => apply({ ...defaultAppearance }));
  const status = el("span", "sr-only");
  status.setAttribute("role", "status");
  content.append(gallery, followsSystem.row, pair, texture.row, compact.row, reset, status);
  let paintedPreviews = "";
  function update() {
    const current = get();
    const active = resolvedSkin(current, dark());
    const classic = classicStyle();
    const nextPreviews = JSON.stringify([current.textureEnabled, classic]);
    for (const { skin, option, preview } of cards) {
      option.setAttribute("aria-pressed", String(skin.id === active.id));
      if (paintedPreviews !== nextPreviews) paintSkin(preview, skin, current.textureEnabled, classic.theme, classic.accent);
    }
    paintedPreviews = nextPreviews;
    const label = "当前皮肤：" + active.name;
    if (status.textContent !== label) status.textContent = label;
    followsSystem.control.checked = current.followsSystem;
    texture.control.checked = current.textureEnabled;
    compact.control.checked = current.compact;
    pair.hidden = !current.followsSystem;
    light.control.value = current.lightSkin;
    night.control.value = current.darkSkin;
  }
  update();
  return { content, update };
}
