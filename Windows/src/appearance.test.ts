import { describe, expect, it } from "vitest";
import { contrastRatio, defaultAppearance, readAppearance, resolvedSkin, selectSkin, skinIDs, skins } from "./appearance";

describe("appearance", () => {
  it("imports every shared skin with a valid palette and accessible body colors", () => {
    expect(skins.map(skin => skin.id)).toEqual(skinIDs);
    for (const skin of skins) {
      expect(skin.version).toBe(1);
      expect(skin.series).toHaveLength(8);
      for (const value of [...Object.values(skin.colors), ...skin.series]) expect(value).toMatch(/^#[0-9a-f]{6}$/i);
      for (const color of ["primary", "secondary"] as const) {
        expect(contrastRatio(skin.colors[color], skin.colors.background), skin.id).toBeGreaterThanOrEqual(4.5);
      }
    }
  });

  it("resolves the active mode without overriding the saved manual preference", () => {
    const followed = { ...defaultAppearance, followsSystem: true };
    const selected = selectSkin(followed, "cyber", true);
    expect(resolvedSkin(selected, true).id).toBe("cyber");
    expect(resolvedSkin(selected, false).id).toBe("paper");
    expect(resolvedSkin({ ...selected, followsSystem: false }, true).id).toBe("graphite");
    expect(selectSkin(defaultAppearance, "glass", false).skin).toBe("glass");
  });

  it("recovers usable values from invalid or older appearance preferences", () => {
    expect(readAppearance(undefined)).toEqual(defaultAppearance);
    expect(readAppearance({ skin: "glass", lightSkin: "removed", darkSkin: "abyss", compact: "true", textureEnabled: false }))
      .toEqual({ ...defaultAppearance, skin: "glass", darkSkin: "abyss", textureEnabled: false });
  });
});
