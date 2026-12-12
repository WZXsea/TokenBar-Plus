import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { defineConfig, searchForWorkspaceRoot } from "vite";

export default defineConfig({
  server: {
    fs: {
      allow: [searchForWorkspaceRoot(process.cwd()), realpathSync(fileURLToPath(new URL("../Sources/TokenBarCore/Themes", import.meta.url)))],
    },
  },
});
